import Foundation

/// 安装包自动安装结果模型。
public struct AppInstallResult: Equatable, Sendable {
    public let sourceURL: URL
    public let installedAppURLs: [URL]
    public let installedAppNames: [String]
    public let ejectedMountPoints: [URL]
    public let succeeded: Bool
    public let summaryMessage: String
    public let errorMessage: String?

    public init(
        sourceURL: URL,
        installedAppURLs: [URL],
        installedAppNames: [String],
        ejectedMountPoints: [URL],
        succeeded: Bool,
        summaryMessage: String,
        errorMessage: String? = nil
    ) {
        self.sourceURL = sourceURL
        self.installedAppURLs = installedAppURLs
        self.installedAppNames = installedAppNames
        self.ejectedMountPoints = ejectedMountPoints
        self.succeeded = succeeded
        self.summaryMessage = summaryMessage
        self.errorMessage = errorMessage
    }
}

/// 安装过程中的错误类型。
public enum AppInstallerError: LocalizedError, Equatable, Sendable {
    case commandFailed(command: String, status: Int32, detail: String)
    case invalidMountPlist(String)
    case unsafeArchive(String)
    case fileSystemError(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let command, let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "\(command) 执行失败（退出码 \(status)）"
            }
            return "\(command) 执行失败：\(trimmed)"
        case .invalidMountPlist(let detail):
            return detail
        case .unsafeArchive(let detail):
            return detail
        case .fileSystemError(let detail):
            return detail
        }
    }
}

/// 可注入的安装底层后端协议，用于将磁盘挂载、解压、复制和废纸篓操作与服务编排解耦，便于单元测试隔离宿主环境。
public protocol AppInstallerBackend: Sendable {
    /// 只读挂载 `.dmg` 镜像并返回挂载点列表。
    func attachDiskImage(at dmgURL: URL) async throws -> [URL]
    /// 推出指定挂载点的磁盘镜像。
    func detachDiskImage(at mountPoint: URL) async throws
    /// 将 `.zip` 压缩包解压至临时目录。
    func extractZipArchive(at zipURL: URL, to destinationDirectory: URL) async throws
    /// 复制 `.app` 应用包至目标路径（需保留代码签名与资源分叉）。
    func copyAppBundle(from sourceAppURL: URL, to destinationAppURL: URL) async throws
    /// 将旧版 `.app` 移入废纸篓。
    func moveItemToTrash(at url: URL) throws
}

/// 基于 macOS 系统工具（`hdiutil` / `ditto` / `FileManager`）的生产环境实现。
public struct SystemAppInstallerBackend: AppInstallerBackend, Sendable {
    public init() {}

    public func attachDiskImage(at dmgURL: URL) async throws -> [URL] {
        let output = await Self.runProcess(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path],
            standardInputData: Data("Y\n".utf8)
        )
        guard output.status == 0 else {
            let detail = String(decoding: output.stderr, as: UTF8.self)
            throw AppInstallerError.commandFailed(command: "hdiutil attach", status: output.status, detail: detail)
        }
        let mountPoints = AppInstallerService.parseAttachMountPoints(from: output.stdout)
        guard !mountPoints.isEmpty else {
            throw AppInstallerError.invalidMountPlist("无法从 hdiutil 输出中解析有效挂载点")
        }
        return mountPoints
    }

    public func detachDiskImage(at mountPoint: URL) async throws {
        let first = await Self.runProcess(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["detach", mountPoint.path]
        )
        if first.status == 0 {
            return
        }

        // Spotlight 或 Finder 偶发短时占用刚挂载的卷，短暂等待后重试一次（不使用 -force 避免强行中断占用进程）
        try? await Task.sleep(nanoseconds: 250_000_000)
        let retry = await Self.runProcess(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["detach", mountPoint.path]
        )
        guard retry.status == 0 else {
            let detail = String(decoding: retry.stderr, as: UTF8.self)
            throw AppInstallerError.commandFailed(command: "hdiutil detach", status: retry.status, detail: detail)
        }
    }

    public func extractZipArchive(at zipURL: URL, to destinationDirectory: URL) async throws {
        let validationResult = await Task.detached(priority: .userInitiated) {
            ArchiveBrowseService.validateSafeExtraction(of: zipURL, to: destinationDirectory)
        }.value
        if case .failure(let err) = validationResult {
            throw AppInstallerError.unsafeArchive(err.message)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "创建解压目录「\(destinationDirectory.lastPathComponent)」")
            throw AppInstallerError.fileSystemError(mapped.message)
        }

        let stagingDir: URL
        do {
            stagingDir = try ArchiveBrowseService.makeStagingDirectory(appropriateFor: destinationDirectory)
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "创建临时暂存目录")
            throw AppInstallerError.fileSystemError(mapped.message)
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let output = await Self.runProcess(
            executablePath: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, stagingDir.path]
        )
        guard output.status == 0 else {
            let detail = String(decoding: output.stderr, as: UTF8.self)
            throw AppInstallerError.commandFailed(command: "ditto", status: output.status, detail: detail)
        }

        let containmentResult = await Task.detached(priority: .userInitiated) {
            ArchiveBrowseService.verifyExtractedContainment(in: stagingDir)
        }.value
        if case .failure(let err) = containmentResult {
            throw AppInstallerError.unsafeArchive(err.message)
        }

        let quarantineResult = await Task.detached(priority: .userInitiated) {
            FileQuarantine.propagate(from: zipURL, to: stagingDir)
        }.value
        if case .failure(let err) = quarantineResult {
            throw AppInstallerError.fileSystemError(err.message)
        }

        do {
            try ArchiveBrowseService.moveVerifiedContents(from: stagingDir, to: destinationDirectory)
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "移动已解压文件")
            throw AppInstallerError.fileSystemError(mapped.message)
        }
    }

    public func copyAppBundle(from sourceAppURL: URL, to destinationAppURL: URL) async throws {
        let parentDir = destinationAppURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "创建目标目录「\(parentDir.lastPathComponent)」")
            throw AppInstallerError.fileSystemError(mapped.message)
        }

        let output = await Self.runProcess(
            executablePath: "/usr/bin/ditto",
            arguments: [sourceAppURL.path, destinationAppURL.path]
        )
        guard output.status == 0 else {
            let detail = String(decoding: output.stderr, as: UTF8.self)
            throw AppInstallerError.commandFailed(command: "ditto", status: output.status, detail: detail)
        }
    }

    public func moveItemToTrash(at url: URL) throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            let mapped = UserFacingErrorMapper.map(error, action: "将旧版应用移入废纸篓")
            throw AppInstallerError.fileSystemError(mapped.message)
        }
    }

    // MARK: - Subprocess Helper

    private struct ProcessOutput: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        standardInputData: Data? = nil
    ) async -> ProcessOutput {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let output = runProcessSync(
                    executablePath: executablePath,
                    arguments: arguments,
                    standardInputData: standardInputData
                )
                continuation.resume(returning: output)
            }
        }
    }

    private static func runProcessSync(
        executablePath: String,
        arguments: [String],
        standardInputData: Data?
    ) -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let inPipe: Pipe?
        if standardInputData != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
            inPipe = nil
        }

        let outBox = LockedDataBuffer()
        let errBox = LockedDataBuffer()
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let drainGroup = DispatchGroup()

        drainGroup.enter()
        outHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if outBox.finishOnce() {
                    drainGroup.leave()
                }
            } else {
                outBox.append(chunk)
            }
        }

        drainGroup.enter()
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if errBox.finishOnce() {
                    drainGroup.leave()
                }
            } else {
                errBox.append(chunk)
            }
        }

        do {
            try process.run()
            if let inPipe, let standardInputData {
                try? inPipe.fileHandleForWriting.write(contentsOf: standardInputData)
                try? inPipe.fileHandleForWriting.close()
            }
            process.waitUntilExit()
            _ = drainGroup.wait(timeout: .now() + 2.0)
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            if outBox.finishOnce() { drainGroup.leave() }
            if errBox.finishOnce() { drainGroup.leave() }
            return ProcessOutput(
                status: process.terminationStatus,
                stdout: outBox.snapshot(),
                stderr: errBox.snapshot()
            )
        } catch {
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            if outBox.finishOnce() { drainGroup.leave() }
            if errBox.finishOnce() { drainGroup.leave() }
            return ProcessOutput(
                status: -1,
                stdout: Data(),
                stderr: Data(error.localizedDescription.utf8)
            )
        }
    }
}

/// 「安装包自动打开复制到应用程序」服务。
/// 支持 `.dmg` 磁盘镜像、含 `.app` 的 `.zip` 压缩包、直接 `.app` 应用包或已挂载/本地安装包目录。
@MainActor
public final class AppInstallerService {
    public nonisolated static let defaultApplicationsDirectory = URL(fileURLWithPath: "/Applications", isDirectory: true)

    public static let shared = AppInstallerService()

    private let backend: any AppInstallerBackend
    private var activeSourcePaths: Set<String> = []

    public init(backend: any AppInstallerBackend = SystemAppInstallerBackend()) {
        self.backend = backend
    }

    public var isInstalling: Bool {
        !activeSourcePaths.isEmpty
    }

    /// 快速判定路径是否为可安装的应用包 / 安装镜像 / 归档（`.dmg`、`.app`、`.zip`）。
    public nonisolated static func isInstallablePackage(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        return ext == "dmg" || ext == "app" || ext == "zip"
    }

    /// 实例便捷转发方法，与静态方法语义一致。
    public nonisolated func isInstallablePackage(_ url: URL) -> Bool {
        Self.isInstallablePackage(url)
    }

    /// 判定是否为 `.dmg` 磁盘镜像文件。
    public nonisolated static func isInstallableDiskImage(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "dmg"
    }

    /// 判定是否为 `.app` 扩展名路径。
    public nonisolated static func isAppBundleURL(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "app"
    }

    /// 判定 `url` 是否位于 `directory` 内部（或与 `directory` 相同）。
    public nonisolated static func isURL(_ url: URL, insideDirectory directory: URL) -> Bool {
        let targetPath = canonicalPath(for: url)
        let dirPath = canonicalPath(for: directory)
        if targetPath == dirPath {
            return true
        }
        let prefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        return targetPath.hasPrefix(prefix)
    }

    /// 解析 `hdiutil attach -nobrowse -readonly -plist` 返回的 XML plist，提取所有有效挂载点。
    public nonisolated static func parseAttachMountPoints(from plistData: Data) -> [URL] {
        guard let sanitizedData = extractXMLPlistPayload(from: plistData) else {
            return []
        }
        guard
            let rawObject = try? PropertyListSerialization.propertyList(
                from: sanitizedData,
                options: [],
                format: nil
            ) as? [String: Any]
        else {
            return []
        }
        guard let entities = rawObject["system-entities"] as? [[String: Any]] else {
            return []
        }

        var seen = Set<String>()
        var mountPoints: [URL] = []
        for entity in entities {
            guard let rawPath = entity["mount-point"] as? String else { continue }
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "/" else { continue }
            let url = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
            if seen.insert(url.path).inserted {
                mountPoints.append(url)
            }
        }
        return mountPoints
    }

    /// 在指定目录中发现可安装的 `.app` 应用包。
    /// - 优先查找顶层非隐藏、非符号链接/替身的 `.app` 目录（自动跳过 `/Applications` 替身及 `.DS_Store` 等隐藏项）。
    /// - 永不递归进入 `.app` 内部（避免误安装内嵌 Helper App）。
    /// - 若顶层未找到 `.app` 且 `allowNestedFallback == true`，允许向下搜索最多 `maxFallbackDepth` 层普通子目录（跳过 `__MACOSX`、隐藏目录、符号链接）。
    public nonisolated static func discoverAppBundles(
        in directory: URL,
        allowNestedFallback: Bool = true,
        maxFallbackDepth: Int = 2
    ) -> [URL] {
        let fm = FileManager.default
        let topLevelApps = directAppBundles(in: directory, fileManager: fm)
        if !topLevelApps.isEmpty || !allowNestedFallback || maxFallbackDepth <= 0 {
            return topLevelApps
        }

        var found: [URL] = []
        var seen = Set<String>()

        func scanSubdirectories(of currentDir: URL, remainingDepth: Int) {
            guard remainingDepth > 0 else { return }
            guard
                let items = try? fm.contentsOfDirectory(
                    at: currentDir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                return
            }

            let sortedItems = items.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }

            var nextDirs: [URL] = []
            for item in sortedItems {
                let name = item.lastPathComponent
                if name.hasPrefix(".") || name == "__MACOSX" { continue }
                guard let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey]) else {
                    continue
                }
                if rv.isHidden == true || rv.isSymbolicLink == true || rv.isAliasFile == true {
                    continue
                }
                guard rv.isDirectory == true else { continue }

                if item.pathExtension.lowercased() == "app" {
                    let stdPath = canonicalPath(for: item)
                    if seen.insert(stdPath).inserted {
                        found.append(item.standardizedFileURL)
                    }
                } else {
                    nextDirs.append(item)
                }
            }

            if found.isEmpty {
                for subDir in nextDirs {
                    scanSubdirectories(of: subDir, remainingDepth: remainingDepth - 1)
                }
            }
        }

        scanSubdirectories(of: directory, remainingDepth: maxFallbackDepth)
        return found.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// 自动打开安装包并将发现的 `.app` 复制到目标目录（默认 `/Applications`）。
    public func installPackage(
        at url: URL,
        destinationDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        autoEjectDiskImage: Bool = true
    ) async -> AppInstallResult {
        let sourceURL = url.standardizedFileURL
        let destDir = destinationDirectory.standardizedFileURL

        guard sourceURL.isFileURL else {
            return failureResult(
                sourceURL: sourceURL,
                errorMessage: "仅支持安装本地文件安装包"
            )
        }

        let fm = FileManager.default
        var isDirObj: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirObj) else {
            return failureResult(
                sourceURL: sourceURL,
                errorMessage: "找不到安装包：\(sourceURL.lastPathComponent)"
            )
        }

        let sourceKey = Self.canonicalPath(for: sourceURL)
        guard activeSourcePaths.insert(sourceKey).inserted else {
            return failureResult(
                sourceURL: sourceURL,
                errorMessage: "「\(sourceURL.lastPathComponent)」正在安装中，请稍候"
            )
        }
        defer { activeSourcePaths.remove(sourceKey) }

        let ext = sourceURL.pathExtension.lowercased()

        if ext == "dmg" && !isDirObj.boolValue {
            return await installFromDiskImage(
                dmgURL: sourceURL,
                destinationDirectory: destDir,
                autoEjectDiskImage: autoEjectDiskImage
            )
        }

        if ext == "zip" && !isDirObj.boolValue {
            return await installFromZipArchive(
                zipURL: sourceURL,
                destinationDirectory: destDir
            )
        }

        if ext == "app" && isDirObj.boolValue {
            return await installDirectAppBundle(
                appURL: sourceURL,
                destinationDirectory: destDir
            )
        }

        if isDirObj.boolValue {
            return await installFromDirectory(
                folderURL: sourceURL,
                destinationDirectory: destDir
            )
        }

        return failureResult(
            sourceURL: sourceURL,
            errorMessage: "不支持的安装包格式：\(sourceURL.lastPathComponent)"
        )
    }

    // MARK: - Install Flows

    private func installFromDiskImage(
        dmgURL: URL,
        destinationDirectory: URL,
        autoEjectDiskImage: Bool
    ) async -> AppInstallResult {
        let mountPoints: [URL]
        do {
            mountPoints = try await backend.attachDiskImage(at: dmgURL)
        } catch {
            return failureResult(
                sourceURL: dmgURL,
                errorMessage: Self.formatInstallError(error, action: "挂载磁盘镜像「\(dmgURL.lastPathComponent)」")
            )
        }

        guard !mountPoints.isEmpty else {
            return failureResult(
                sourceURL: dmgURL,
                errorMessage: "挂载「\(dmgURL.lastPathComponent)」后未找到可用卷"
            )
        }

        var discoveredApps: [URL] = []
        var seenPaths = Set<String>()
        for mountPoint in mountPoints {
            let apps = Self.discoverAppBundles(in: mountPoint, allowNestedFallback: true, maxFallbackDepth: 1)
            for app in apps {
                let key = Self.canonicalPath(for: app)
                if seenPaths.insert(key).inserted {
                    discoveredApps.append(app)
                }
            }
        }

        guard !discoveredApps.isEmpty else {
            let (ejected, _) = autoEjectDiskImage ? await detachMountPoints(mountPoints) : ([], [])
            return AppInstallResult(
                sourceURL: dmgURL,
                installedAppURLs: [],
                installedAppNames: [],
                ejectedMountPoints: ejected,
                succeeded: false,
                summaryMessage: "磁盘镜像「\(dmgURL.lastPathComponent)」中未找到可安装的应用程序 (.app)",
                errorMessage: "磁盘镜像「\(dmgURL.lastPathComponent)」中未找到可安装的应用程序 (.app)"
            )
        }

        let copyOutcome = await installDiscoveredApps(discoveredApps, into: destinationDirectory)

        let ejected: [URL]
        let detachFailures: [String]
        if autoEjectDiskImage {
            (ejected, detachFailures) = await detachMountPoints(mountPoints)
        } else {
            ejected = []
            detachFailures = []
        }

        if let firstError = copyOutcome.errorMessage {
            let summary =
                copyOutcome.installedURLs.isEmpty
                ? "安装「\(dmgURL.lastPathComponent)」失败：\(firstError)"
                : "部分安装失败：已安装 \(copyOutcome.installedNames.joined(separator: "、"))，但遇到错误：\(firstError)"
            return AppInstallResult(
                sourceURL: dmgURL,
                installedAppURLs: copyOutcome.installedURLs,
                installedAppNames: copyOutcome.installedNames,
                ejectedMountPoints: ejected,
                succeeded: false,
                summaryMessage: summary,
                errorMessage: firstError
            )
        }

        let summary = Self.buildSuccessSummary(
            installedNames: copyOutcome.installedNames,
            destinationDirectory: destinationDirectory,
            ejectedCount: ejected.count,
            autoEjectAttempted: autoEjectDiskImage,
            detachFailed: !detachFailures.isEmpty
        )
        return AppInstallResult(
            sourceURL: dmgURL,
            installedAppURLs: copyOutcome.installedURLs,
            installedAppNames: copyOutcome.installedNames,
            ejectedMountPoints: ejected,
            succeeded: true,
            summaryMessage: summary,
            errorMessage: nil
        )
    }

    private func installFromZipArchive(
        zipURL: URL,
        destinationDirectory: URL
    ) async -> AppInstallResult {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("gotoo-app-install-\(UUID().uuidString)", isDirectory: true)

        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return failureResult(
                sourceURL: zipURL,
                errorMessage: Self.formatInstallError(error, action: "创建临时解压目录")
            )
        }
        defer { try? fm.removeItem(at: tempDir) }

        do {
            try await backend.extractZipArchive(at: zipURL, to: tempDir)
        } catch {
            return failureResult(
                sourceURL: zipURL,
                errorMessage: Self.formatInstallError(error, action: "解压「\(zipURL.lastPathComponent)」")
            )
        }

        let discoveredApps = Self.discoverAppBundles(in: tempDir, allowNestedFallback: true, maxFallbackDepth: 2)
        guard !discoveredApps.isEmpty else {
            return failureResult(
                sourceURL: zipURL,
                errorMessage: "压缩包「\(zipURL.lastPathComponent)」中未找到可安装的应用程序 (.app)"
            )
        }

        let copyOutcome = await installDiscoveredApps(discoveredApps, into: destinationDirectory)
        if let firstError = copyOutcome.errorMessage {
            let summary =
                copyOutcome.installedURLs.isEmpty
                ? "安装「\(zipURL.lastPathComponent)」失败：\(firstError)"
                : "部分安装失败：已安装 \(copyOutcome.installedNames.joined(separator: "、"))，但遇到错误：\(firstError)"
            return AppInstallResult(
                sourceURL: zipURL,
                installedAppURLs: copyOutcome.installedURLs,
                installedAppNames: copyOutcome.installedNames,
                ejectedMountPoints: [],
                succeeded: false,
                summaryMessage: summary,
                errorMessage: firstError
            )
        }

        let summary = Self.buildSuccessSummary(
            installedNames: copyOutcome.installedNames,
            destinationDirectory: destinationDirectory,
            ejectedCount: 0,
            autoEjectAttempted: false,
            detachFailed: false
        )
        return AppInstallResult(
            sourceURL: zipURL,
            installedAppURLs: copyOutcome.installedURLs,
            installedAppNames: copyOutcome.installedNames,
            ejectedMountPoints: [],
            succeeded: true,
            summaryMessage: summary,
            errorMessage: nil
        )
    }

    private func installDirectAppBundle(
        appURL: URL,
        destinationDirectory: URL
    ) async -> AppInstallResult {
        let rv = try? appURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey])
        if rv?.isSymbolicLink == true || rv?.isAliasFile == true {
            return failureResult(
                sourceURL: appURL,
                errorMessage: "不支持直接安装符号链接或替身：\(appURL.lastPathComponent)"
            )
        }

        if Self.isURL(appURL, insideDirectory: destinationDirectory) {
            let appName = Self.displayNameForApp(at: appURL)
            let destLabel = Self.destinationLabel(for: destinationDirectory)
            return AppInstallResult(
                sourceURL: appURL,
                installedAppURLs: [],
                installedAppNames: [],
                ejectedMountPoints: [],
                succeeded: true,
                summaryMessage: "「\(appName)」已在\(destLabel)中，无需重复安装",
                errorMessage: nil
            )
        }

        let copyOutcome = await installDiscoveredApps([appURL], into: destinationDirectory)
        if let firstError = copyOutcome.errorMessage {
            return failureResult(
                sourceURL: appURL,
                errorMessage: firstError
            )
        }

        let summary = Self.buildSuccessSummary(
            installedNames: copyOutcome.installedNames,
            destinationDirectory: destinationDirectory,
            ejectedCount: 0,
            autoEjectAttempted: false,
            detachFailed: false
        )
        return AppInstallResult(
            sourceURL: appURL,
            installedAppURLs: copyOutcome.installedURLs,
            installedAppNames: copyOutcome.installedNames,
            ejectedMountPoints: [],
            succeeded: true,
            summaryMessage: summary,
            errorMessage: nil
        )
    }

    private func installFromDirectory(
        folderURL: URL,
        destinationDirectory: URL
    ) async -> AppInstallResult {
        if Self.isURL(folderURL, insideDirectory: destinationDirectory) {
            let destLabel = Self.destinationLabel(for: destinationDirectory)
            return AppInstallResult(
                sourceURL: folderURL,
                installedAppURLs: [],
                installedAppNames: [],
                ejectedMountPoints: [],
                succeeded: true,
                summaryMessage: "「\(folderURL.lastPathComponent)」已在\(destLabel)中，无需重复安装",
                errorMessage: nil
            )
        }

        let discoveredApps = Self.discoverAppBundles(in: folderURL, allowNestedFallback: true, maxFallbackDepth: 1)
            .filter { !Self.isURL($0, insideDirectory: destinationDirectory) }

        guard !discoveredApps.isEmpty else {
            return failureResult(
                sourceURL: folderURL,
                errorMessage: "文件夹「\(folderURL.lastPathComponent)」中未找到可安装的应用程序 (.app)"
            )
        }

        let copyOutcome = await installDiscoveredApps(discoveredApps, into: destinationDirectory)
        if let firstError = copyOutcome.errorMessage {
            let summary =
                copyOutcome.installedURLs.isEmpty
                ? "安装「\(folderURL.lastPathComponent)」失败：\(firstError)"
                : "部分安装失败：已安装 \(copyOutcome.installedNames.joined(separator: "、"))，但遇到错误：\(firstError)"
            return AppInstallResult(
                sourceURL: folderURL,
                installedAppURLs: copyOutcome.installedURLs,
                installedAppNames: copyOutcome.installedNames,
                ejectedMountPoints: [],
                succeeded: false,
                summaryMessage: summary,
                errorMessage: firstError
            )
        }

        let summary = Self.buildSuccessSummary(
            installedNames: copyOutcome.installedNames,
            destinationDirectory: destinationDirectory,
            ejectedCount: 0,
            autoEjectAttempted: false,
            detachFailed: false
        )
        return AppInstallResult(
            sourceURL: folderURL,
            installedAppURLs: copyOutcome.installedURLs,
            installedAppNames: copyOutcome.installedNames,
            ejectedMountPoints: [],
            succeeded: true,
            summaryMessage: summary,
            errorMessage: nil
        )
    }

    // MARK: - Atomic Backup-Swap Copy

    private struct BatchCopyOutcome {
        var installedURLs: [URL] = []
        var installedNames: [String] = []
        var errorMessage: String?
    }

    private func installDiscoveredApps(
        _ appURLs: [URL],
        into destinationDirectory: URL
    ) async -> BatchCopyOutcome {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } catch {
            return BatchCopyOutcome(
                errorMessage: Self.formatInstallError(error, action: "访问目标目录「\(destinationDirectory.lastPathComponent)」")
            )
        }

        var outcome = BatchCopyOutcome()
        for sourceAppURL in appURLs {
            if Self.isURL(sourceAppURL, insideDirectory: destinationDirectory) {
                continue
            }

            let destinationAppURL =
                destinationDirectory
                .appendingPathComponent(sourceAppURL.lastPathComponent, isDirectory: true)
                .standardizedFileURL

            do {
                try await copyAppAtomicallyWithRollback(from: sourceAppURL, to: destinationAppURL)
                outcome.installedURLs.append(destinationAppURL)
                let resolvedName = Self.displayNameForApp(at: destinationAppURL)
                outcome.installedNames.append(resolvedName)
            } catch {
                outcome.errorMessage = Self.formatInstallError(error, action: "复制「\(sourceAppURL.lastPathComponent)」")
                return outcome
            }
        }
        return outcome
    }

    /// 若目标位置已存在同名 `.app`，先原子移入同目录隐藏备份文件夹；
    /// 复制成功后将旧版本移入废纸篓并清理空备份目录；
    /// 若复制失败则自动清理半成品并回滚恢复旧版本。
    private func copyAppAtomicallyWithRollback(
        from sourceAppURL: URL,
        to destinationAppURL: URL
    ) async throws {
        let fm = FileManager.default
        let destDir = destinationAppURL.deletingLastPathComponent()

        var backupDir: URL?
        var backupAppURL: URL?

        if fm.fileExists(atPath: destinationAppURL.path) {
            let stagingBackupDir = destDir.appendingPathComponent(
                ".gotoo-app-backup-\(UUID().uuidString)",
                isDirectory: true
            )
            let stagedOldApp = stagingBackupDir.appendingPathComponent(
                destinationAppURL.lastPathComponent,
                isDirectory: true
            )
            do {
                try fm.createDirectory(at: stagingBackupDir, withIntermediateDirectories: true)
                try fm.moveItem(at: destinationAppURL, to: stagedOldApp)
                backupDir = stagingBackupDir
                backupAppURL = stagedOldApp
            } catch {
                try? fm.removeItem(at: stagingBackupDir)
                throw AppInstallerError.fileSystemError(
                    Self.formatInstallError(error, action: "备份现有应用「\(destinationAppURL.lastPathComponent)」")
                )
            }
        }

        do {
            try await backend.copyAppBundle(from: sourceAppURL, to: destinationAppURL)
        } catch {
            // 清理失败残留并原子回滚旧版应用
            if fm.fileExists(atPath: destinationAppURL.path) {
                try? fm.removeItem(at: destinationAppURL)
            }
            if let backupAppURL, fm.fileExists(atPath: backupAppURL.path) {
                try? fm.moveItem(at: backupAppURL, to: destinationAppURL)
            }
            if let backupDir {
                try? fm.removeItem(at: backupDir)
            }
            throw error
        }

        // 复制成功：将旧版本移入废纸篓（若卷不支持废纸篓则兜底删除备份，避免遗留隐藏目录）
        if let backupAppURL, fm.fileExists(atPath: backupAppURL.path) {
            do {
                try backend.moveItemToTrash(at: backupAppURL)
            } catch {
                try? fm.removeItem(at: backupAppURL)
            }
        }
        if let backupDir {
            try? fm.removeItem(at: backupDir)
        }
    }

    private func detachMountPoints(_ mountPoints: [URL]) async -> (ejected: [URL], failures: [String]) {
        var ejected: [URL] = []
        var failures: [String] = []
        for mountPoint in mountPoints {
            do {
                try await backend.detachDiskImage(at: mountPoint)
                ejected.append(mountPoint)
            } catch {
                failures.append(Self.formatInstallError(error, action: "推出「\(mountPoint.lastPathComponent)」"))
            }
        }
        return (ejected, failures)
    }

    // MARK: - Pure Helpers

    private nonisolated static func formatInstallError(_ error: Error, action: String) -> String {
        let mapped = UserFacingErrorMapper.map(error, action: action)
        if case AppInstallerError.commandFailed(_, _, let detail) = error {
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return "\(mapped.message)（\(trimmed)）"
            }
        }
        return mapped.message
    }

    private nonisolated static func directAppBundles(in directory: URL, fileManager: FileManager) -> [URL] {
        guard
            let items = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        var apps: [URL] = []
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            guard item.pathExtension.lowercased() == "app" else { continue }
            guard let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey]) else {
                continue
            }
            if rv.isHidden == true || rv.isSymbolicLink == true || rv.isAliasFile == true {
                continue
            }
            guard rv.isDirectory == true else { continue }
            apps.append(item.standardizedFileURL)
        }
        return apps.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    private nonisolated static func extractXMLPlistPayload(from data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let xmlHeader = Data("<?xml".utf8)
        let plistStart = Data("<plist".utf8)
        let plistEnd = Data("</plist>".utf8)

        let startIndex: Data.Index
        if let xmlRange = data.range(of: xmlHeader) {
            startIndex = xmlRange.lowerBound
        } else if let plistRange = data.range(of: plistStart) {
            startIndex = plistRange.lowerBound
        } else {
            return nil
        }

        if let endRange = data.range(of: plistEnd, in: startIndex..<data.endIndex) {
            return data.subdata(in: startIndex..<endRange.upperBound)
        }
        return data.subdata(in: startIndex..<data.endIndex)
    }

    private nonisolated static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private nonisolated static func displayNameForApp(at url: URL) -> String {
        if let bundle = Bundle(url: url) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return displayName
            }
            if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return bundleName
            }
        }
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }

    private nonisolated static func destinationLabel(for directory: URL) -> String {
        if canonicalPath(for: directory) == "/Applications" {
            return "「应用程序」"
        }
        return "「\(directory.lastPathComponent)」"
    }

    private nonisolated static func buildSuccessSummary(
        installedNames: [String],
        destinationDirectory: URL,
        ejectedCount: Int,
        autoEjectAttempted: Bool,
        detachFailed: Bool
    ) -> String {
        let destLabel = destinationLabel(for: destinationDirectory)
        let base: String
        if installedNames.count == 1, let first = installedNames.first {
            base = "已安装「\(first)」到\(destLabel)"
        } else {
            base = "已安装 \(installedNames.count) 个应用到\(destLabel)：\(installedNames.joined(separator: "、"))"
        }

        if autoEjectAttempted {
            if detachFailed && ejectedCount == 0 {
                return "\(base)（自动推出磁盘镜像失败）"
            }
            if detachFailed && ejectedCount > 0 {
                return "\(base)（已推出部分磁盘镜像）"
            }
            if ejectedCount > 0 {
                return "\(base)，并已推出磁盘镜像"
            }
        }
        return base
    }

    private func failureResult(sourceURL: URL, errorMessage: String) -> AppInstallResult {
        AppInstallResult(
            sourceURL: sourceURL,
            installedAppURLs: [],
            installedAppNames: [],
            ejectedMountPoints: [],
            succeeded: false,
            summaryMessage: errorMessage,
            errorMessage: errorMessage
        )
    }
}
