import Foundation

/// 归档条目的链接类型元数据。
public enum ArchiveEntryLinkKind: String, Hashable, Sendable {
    case none
    case symlink
    case hardlink
}

/// 归档条目的只读虚拟目录项模型。
public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let name: String
    public let parentPath: String
    public let isDirectory: Bool
    public let uncompressedSize: Int64
    public let modifiedText: String
    public let linkKind: ArchiveEntryLinkKind
    public let linkTarget: String?

    public var isLink: Bool { linkKind != .none }

    public init(
        path: String,
        isDirectory: Bool,
        uncompressedSize: Int64,
        modifiedText: String,
        linkKind: ArchiveEntryLinkKind = .none,
        linkTarget: String? = nil
    ) {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.id = trimmed
        self.path = trimmed
        let ns = trimmed as NSString
        self.name = ns.lastPathComponent
        let parent = ns.deletingLastPathComponent
        self.parentPath = parent == "." ? "" : parent
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.modifiedText = modifiedText
        self.linkKind = linkKind
        self.linkTarget = linkTarget
    }
}

/// 免全盘解压直接浏览 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ / 7Z / RAR 内容与流式预览引擎。
public enum ArchiveRarTool: Equatable, Sendable {
    case unar(lsarPath: String, unarPath: String)
    case sevenZZ(path: String)
}

public enum ArchiveBrowseService {

    public static let missingRarToolMessage =
        "浏览或解压 .rar 归档需要安装 unar 或 7zz（例如运行 brew install unar 或 brew install 7zip），也可使用系统归档工具或第三方解压软件解包。"

    public static func isRarArchive(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".rar")
    }

    public static func is7zArchive(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".7z")
    }

    public static func isSupportedArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") || lower.hasSuffix(".tar") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tbz2")
            || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".txz") || lower.hasSuffix(".tar.xz")
            || lower.hasSuffix(".7z") || lower.hasSuffix(".rar")
        {
            return true
        }
        return false
    }

    /// 查找本机可用的 `.rar` 工具链（优先 `lsar` + `unar`，其次 `7zz`）。
    public static func availableRarTool(
        searchPaths: [String]? = nil,
        fileManager: FileManager = .default
    ) -> ArchiveRarTool? {
        let dirs: [String]
        if let searchPaths {
            dirs = searchPaths
        } else {
            let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
                .split(separator: ":")
                .map(String.init)
            dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"] + envPaths
        }

        func findExecutable(_ name: String) -> String? {
            var seen = Set<String>()
            for dir in dirs {
                let cleanDir = dir.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanDir.isEmpty, seen.insert(cleanDir).inserted else { continue }
                let candidate = (cleanDir as NSString).appendingPathComponent(name)
                if fileManager.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
            return nil
        }

        if let lsar = findExecutable("lsar"), let unar = findExecutable("unar") {
            return .unar(lsarPath: lsar, unarPath: unar)
        }
        if let sevenZZ = findExecutable("7zz") {
            return .sevenZZ(path: sevenZZ)
        }
        return nil
    }

    /// 规范化归档相对路径并防 Zip-Slip (`../` 逃逸与绝对路径)。
    public static func sanitizeRelativePath(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("~") || cleaned.contains("\0") || cleaned.contains("\\") {
            return nil
        }
        while cleaned.hasPrefix("./") {
            cleaned.removeFirst(2)
        }
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return nil }
        let components = cleaned.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }
        if components.contains("..") || components.contains(".") {
            return nil
        }
        return components.joined(separator: "/")
    }

    private struct ParsedTarEntry {
        let mode: String
        let rawEntry: String
        let memberComponents: [String]
        let symlinkTarget: String?
    }

    private static func normalizedRelativeComponents(from rawMember: String) -> [String]? {
        var s = rawMember.trimmingCharacters(in: .newlines)
        if s.isEmpty { return [] }
        if s.hasPrefix("/") || s.hasPrefix("~") { return nil }
        while s.hasPrefix("./") { s.removeFirst(2) }
        while s.hasSuffix("/") { s.removeLast() }
        if s.isEmpty || s == "." { return [] }
        if s == ".." { return nil }
        let comps = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if comps.contains("..") || comps.contains("") || comps.contains(".") {
            return nil
        }
        return comps
    }

    private static func normalizedFilesystemComponent(_ component: String) -> String {
        component
            .decomposedStringWithCanonicalMapping
            .folding(options: .caseInsensitive, locale: nil)
            .decomposedStringWithCanonicalMapping
    }

    private static func normalizedFilesystemPathKey(_ components: [String]) -> String {
        components.map(normalizedFilesystemComponent).joined(separator: "/")
    }

    /// 按 POSIX 路径语义在虚拟目录根内逐段解析相对路径并展开多跳符号链接。
    /// 若越界至目标根目录之外、指向绝对路径或触发符号链接循环，则返回 nil。
    private static func resolveVirtualComponents(
        base: [String],
        relative: [String],
        symlinkMap: [String: String],
        followFinalSymlink: Bool,
        maxHops: Int = 40
    ) -> [String]? {
        var resolved = base
        var pending = Array(relative.reversed())
        var hops = 0

        while let comp = pending.popLast() {
            if comp.isEmpty || comp == "." {
                continue
            }
            if comp == ".." {
                if resolved.isEmpty {
                    return nil
                }
                resolved.removeLast()
                continue
            }
            resolved.append(comp)
            let isFinal = pending.isEmpty
            if !isFinal || followFinalSymlink {
                let key = normalizedFilesystemPathKey(resolved)
                if let target = symlinkMap[key] {
                    hops += 1
                    if hops > maxHops {
                        return nil
                    }
                    if target.isEmpty || target.hasPrefix("/") || target.hasPrefix("~") {
                        return nil
                    }
                    resolved.removeLast()
                    let targetComps =
                        target
                        .split(separator: "/", omittingEmptySubsequences: false)
                        .map(String.init)
                    for tc in targetComps.reversed() {
                        pending.append(tc)
                    }
                }
            }
        }
        return resolved
    }

    private static func validateParsedArchiveEntries(
        _ parsedEntries: [ParsedTarEntry],
        destination: URL,
        archiveLabel: String
    ) -> Result<Void, FileOpError> {
        let destStd = destination.resolvingSymlinksInPath().standardizedFileURL
        let destPath = destStd.path
        let destPrefix = destPath.hasSuffix("/") ? destPath : destPath + "/"

        func isContainedLexically(_ components: [String]) -> Bool {
            if components.isEmpty { return true }
            let candidate = destStd.appendingPathComponent(components.joined(separator: "/")).standardizedFileURL.path
            return candidate == destPath || candidate.hasPrefix(destPrefix)
        }

        var symlinkMap: [String: String] = [:]
        var seenNormalizedPaths: [String: (entryIndex: Int, isSymlink: Bool)] = [:]

        for (entryIndex, entry) in parsedEntries.enumerated() {
            guard !entry.memberComponents.isEmpty else { continue }
            let normalizedKey = normalizedFilesystemPathKey(entry.memberComponents)
            let isSymlink = entry.symlinkTarget != nil
            if let existing = seenNormalizedPaths[normalizedKey] {
                if existing.isSymlink || isSymlink {
                    return .failure(
                        FileOpError(message: "拒绝解压：\(archiveLabel)归档包含大小写或 Unicode 规范化冲突的符号链接条目「\(entry.rawEntry)」")
                    )
                }
            } else {
                seenNormalizedPaths[normalizedKey] = (entryIndex: entryIndex, isSymlink: isSymlink)
            }
            if let linkTarget = entry.symlinkTarget {
                symlinkMap[normalizedKey] = linkTarget
            }
        }

        // 第二遍：将通过符号链接父路径落盘的符号链接规范化加入 symlinkMap，并检测规范化路径冲突
        let maxCanonicalPasses = max(1, parsedEntries.count + 1)
        for _ in 0..<maxCanonicalPasses {
            var addedCanonicalSymlink = false
            for (entryIndex, entry) in parsedEntries.enumerated() {
                guard let linkTarget = entry.symlinkTarget,
                    let leafName = entry.memberComponents.last
                else { continue }
                let parentComps = Array(entry.memberComponents.dropLast())
                guard
                    let resolvedParent = resolveVirtualComponents(
                        base: [],
                        relative: parentComps,
                        symlinkMap: symlinkMap,
                        followFinalSymlink: true
                    ), isContainedLexically(resolvedParent)
                else {
                    return .failure(FileOpError(message: "拒绝解压：\(archiveLabel)归档条目父路径通过符号链接逃逸「\(entry.rawEntry)」"))
                }

                let originalKey = normalizedFilesystemPathKey(entry.memberComponents)
                let canonicalKey = normalizedFilesystemPathKey(resolvedParent + [leafName])
                if canonicalKey != originalKey {
                    if let existing = seenNormalizedPaths[canonicalKey] {
                        if existing.entryIndex != entryIndex {
                            return .failure(
                                FileOpError(message: "拒绝解压：\(archiveLabel)归档包含规范化路径冲突的符号链接条目「\(entry.rawEntry)」")
                            )
                        }
                    } else {
                        seenNormalizedPaths[canonicalKey] = (entryIndex: entryIndex, isSymlink: true)
                        symlinkMap[canonicalKey] = linkTarget
                        addedCanonicalSymlink = true
                    }
                }
            }
            if !addedCanonicalSymlink {
                break
            }
        }

        // 第三遍：结合完整规范化虚拟符号链接映射校验所有父目录、多跳目标路径与非链接条目
        for entry in parsedEntries {
            guard !entry.memberComponents.isEmpty else { continue }
            let parentComps = Array(entry.memberComponents.dropLast())
            guard
                let resolvedParent = resolveVirtualComponents(
                    base: [],
                    relative: parentComps,
                    symlinkMap: symlinkMap,
                    followFinalSymlink: true
                ), isContainedLexically(resolvedParent)
            else {
                return .failure(FileOpError(message: "拒绝解压：\(archiveLabel)归档条目父路径通过符号链接逃逸「\(entry.rawEntry)」"))
            }

            if let linkTarget = entry.symlinkTarget {
                let targetComps =
                    linkTarget
                    .split(separator: "/", omittingEmptySubsequences: false)
                    .map(String.init)
                guard
                    let resolvedTarget = resolveVirtualComponents(
                        base: resolvedParent,
                        relative: targetComps,
                        symlinkMap: symlinkMap,
                        followFinalSymlink: true
                    ), isContainedLexically(resolvedTarget)
                else {
                    return .failure(FileOpError(message: "拒绝解压：\(archiveLabel)符号链接目标逃逸出解压目录「\(entry.rawEntry)」"))
                }
            } else {
                guard
                    let resolvedFull = resolveVirtualComponents(
                        base: [],
                        relative: entry.memberComponents,
                        symlinkMap: symlinkMap,
                        followFinalSymlink: true
                    ), isContainedLexically(resolvedFull)
                else {
                    return .failure(FileOpError(message: "拒绝解压：\(archiveLabel)归档条目通过符号链接逃逸出解压目录「\(entry.rawEntry)」"))
                }
            }
        }

        return .success(())
    }

    /// 解压前严格（fail-closed）校验归档全部条目，拦截绝对路径、`..` 越界（Zip-Slip）、全部硬链接以及单跳/多跳逃逸符号链接。
    public static func validateSafeExtraction(of archiveURL: URL, to destination: URL) -> Result<Void, FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        if isRarArchive(archiveURL) {
            return validateSafeRarExtraction(of: archiveURL, to: destination)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", archiveURL.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process)
        guard res.status == 0 else {
            let errDetail = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = errDetail.isEmpty ? "拒绝解压：无法校验归档内容（tar 退出码 \(res.status)）" : "拒绝解压：归档校验失败（\(errDetail)）"
            return .failure(FileOpError(message: msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
        return parseAndValidateTarListing(text, destination: destination)
    }

    private static func validateSafeExtractionAsync(of archiveURL: URL, to destination: URL) async -> Result<Void, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        if isRarArchive(archiveURL) {
            return await validateSafeRarExtractionAsync(of: archiveURL, to: destination)
        }

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tvf", archiveURL.path],
            environment: env
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard res.launchError == nil, res.terminationStatus == 0 else {
            let errDetail = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackDetail = res.launchError?.localizedDescription ?? ""
            let detail = errDetail.isEmpty ? fallbackDetail : errDetail
            let msg = detail.isEmpty ? "拒绝解压：无法校验归档内容（tar 退出码 \(res.terminationStatus)）" : "拒绝解压：归档校验失败（\(detail)）"
            return .failure(FileOpError(message: msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
        return parseAndValidateTarListing(text, destination: destination)
    }

    private static func parseAndValidateTarListing(_ text: String, destination: URL) -> Result<Void, FileOpError> {
        guard let regex = tarListRegex else {
            return .failure(FileOpError(message: "拒绝解压：内部归档解析器初始化失败"))
        }

        let destStd = destination.resolvingSymlinksInPath().standardizedFileURL
        let destPath = destStd.path
        let destPrefix = destPath.hasSuffix("/") ? destPath : destPath + "/"

        func isContainedLexically(_ components: [String]) -> Bool {
            if components.isEmpty { return true }
            let candidate = destStd.appendingPathComponent(components.joined(separator: "/")).standardizedFileURL.path
            return candidate == destPath || candidate.hasPrefix(destPrefix)
        }

        var parsedEntries: [ParsedTarEntry] = []

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let lineStr = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if lineStr.isEmpty { continue }

            let range = NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)
            guard let match = regex.firstMatch(in: lineStr, range: range),
                let modeR = Range(match.range(at: 1), in: lineStr),
                let pathR = Range(match.range(at: 4), in: lineStr)
            else {
                return .failure(FileOpError(message: "拒绝解压：无法解析归档条目「\(lineStr)」"))
            }

            let mode = String(lineStr[modeR])
            let rawEntry = String(lineStr[pathR])

            if mode.hasPrefix("h") {
                return .failure(FileOpError(message: "拒绝解压：归档包含不安全的硬链接「\(rawEntry)」"))
            }

            if mode.hasPrefix("l") {
                guard let arrow = rawEntry.range(of: " -> ") else {
                    return .failure(FileOpError(message: "拒绝解压：无法解析符号链接条目「\(rawEntry)」"))
                }
                let member = String(rawEntry[..<arrow.lowerBound])
                let linkTarget = String(rawEntry[arrow.upperBound...])
                guard !linkTarget.isEmpty,
                    !linkTarget.hasPrefix("/"),
                    !linkTarget.hasPrefix("~"),
                    let memberComps = normalizedRelativeComponents(from: member),
                    !memberComps.isEmpty,
                    isContainedLexically(memberComps)
                else {
                    return .failure(FileOpError(message: "拒绝解压：归档包含越界符号链接「\(rawEntry)」"))
                }
                parsedEntries.append(
                    ParsedTarEntry(
                        mode: mode,
                        rawEntry: rawEntry,
                        memberComponents: memberComps,
                        symlinkTarget: linkTarget
                    ))
            } else {
                guard let memberComps = normalizedRelativeComponents(from: rawEntry),
                    isContainedLexically(memberComps)
                else {
                    return .failure(FileOpError(message: "拒绝解压：归档包含越界路径「\(rawEntry)」"))
                }
                parsedEntries.append(
                    ParsedTarEntry(
                        mode: mode,
                        rawEntry: rawEntry,
                        memberComponents: memberComps,
                        symlinkTarget: nil
                    ))
            }
        }

        return validateParsedArchiveEntries(parsedEntries, destination: destination, archiveLabel: "")
    }

    /// 在目标所在卷上创建全新的临时暂存目录，供先解压、后校验再移动至最终目标。
    public static func makeStagingDirectory(appropriateFor destination: URL) throws -> URL {
        let fm = FileManager.default
        if let replacementDir = try? fm.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination,
            create: true
        ) {
            return replacementDir
        }
        let fallback = fm.temporaryDirectory
            .appendingPathComponent("gotoo-extract-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    /// 解压后遍历暂存目录内的全部项目，校验所有符号链接及真实路径均严格位于规范化的根目录之内。
    public static func verifyExtractedContainment(in rootDirectory: URL) -> Result<Void, FileOpError> {
        let fm = FileManager.default
        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        func isContained(_ path: String) -> Bool {
            path == rootPath || path.hasPrefix(rootPrefix)
        }

        var enumerationError: Error?
        guard
            let enumerator = fm.enumerator(
                at: canonicalRoot,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                options: [],
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                }
            )
        else {
            return .failure(FileOpError(message: "拒绝解压：无法遍历暂存目录以验证路径安全"))
        }

        while let item = enumerator.nextObject() as? URL {
            let lexicalPath = item.standardizedFileURL.path
            guard isContained(lexicalPath) else {
                return .failure(FileOpError(message: "拒绝解压：检测到越界路径「\(item.lastPathComponent)」"))
            }

            let resolvedPath = item.resolvingSymlinksInPath().standardizedFileURL.path
            guard isContained(resolvedPath) else {
                return .failure(FileOpError(message: "拒绝解压：解压产物真实路径逃逸出目标目录「\(item.lastPathComponent)」"))
            }

            do {
                let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values.isSymbolicLink == true {
                    let linkDest = try fm.destinationOfSymbolicLink(atPath: item.path)
                    if linkDest.isEmpty || linkDest.hasPrefix("/") || linkDest.hasPrefix("~") {
                        return .failure(FileOpError(message: "拒绝解压：检测到绝对或空符号链接目标「\(item.lastPathComponent)」"))
                    }
                    let parentCanonical = item.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                    let lexicalTarget = parentCanonical.appendingPathComponent(linkDest).standardizedFileURL.path
                    let canonicalTarget = parentCanonical.appendingPathComponent(linkDest).resolvingSymlinksInPath().standardizedFileURL.path
                    guard isContained(lexicalTarget) && isContained(canonicalTarget) else {
                        return .failure(FileOpError(message: "拒绝解压：符号链接逃逸出解压目录「\(item.lastPathComponent) -> \(linkDest)」"))
                    }
                }
            } catch {
                return .failure(FileOpError.from(error, action: "校验已解压条目「\(item.lastPathComponent)」"))
            }
        }

        if let enumerationError {
            return .failure(FileOpError.from(enumerationError, action: "校验已解压目录"))
        }

        return .success(())
    }

    /// 将已通过校验的暂存目录内容安全移入最终目标目录（支持目录合并且不跟随目标目录中的符号链接）。
    public static func moveVerifiedContents(from stagingDir: URL, to destination: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )

        for srcURL in items {
            let dstURL = destination.appendingPathComponent(srcURL.lastPathComponent)
            let srcValues = try srcURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let srcIsRealDir = (srcValues.isDirectory == true) && (srcValues.isSymbolicLink != true)

            if let dstValues = try? dstURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                let dstIsRealDir = (dstValues.isDirectory == true) && (dstValues.isSymbolicLink != true)
                if srcIsRealDir && dstIsRealDir {
                    try moveVerifiedContents(from: srcURL, to: dstURL)
                    try fm.removeItem(at: srcURL)
                    continue
                }
                try fm.removeItem(at: dstURL)
            }

            try fm.moveItem(at: srcURL, to: dstURL)
        }
    }

    public static func listEntries(in archiveURL: URL) -> Result<[ArchiveEntry], FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".rar") {
            return listRarEntries(in: archiveURL)
        }
        if lower.hasSuffix(".zip") {
            return listZipEntries(in: archiveURL)
        }
        return listTarEntries(in: archiveURL)
    }

    public static func listEntriesAsync(in archiveURL: URL) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".rar") {
            return await listRarEntriesAsync(in: archiveURL)
        }
        if lower.hasSuffix(".zip") {
            return await listZipEntriesAsync(in: archiveURL)
        }
        return await listTarEntriesAsync(in: archiveURL)
    }

    public static func children(of directoryPath: String, in allEntries: [ArchiveEntry]) -> [ArchiveEntry] {
        let normDir = directoryPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return
            allEntries
            .filter { $0.parentPath == normDir }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    public static func extractSelected(
        _ paths: [String],
        from archiveURL: URL,
        to destination: URL
    ) -> Result<Int, FileOpError> {
        let safePaths = paths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效归档条目"))
        }

        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
        }
        if lower.hasSuffix(".rar") && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
        }

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination) {
            return .failure(safetyErr)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error))
        }

        let stagingDir: URL
        do {
            stagingDir = try makeStagingDirectory(appropriateFor: destination)
        } catch {
            return .failure(FileOpError.from(error, action: "创建临时暂存目录"))
        }
        defer { try? fm.removeItem(at: stagingDir) }

        guard
            case .success(let command) = buildExtractCommand(
                safePaths: safePaths,
                archiveURL: archiveURL,
                stagingDir: stagingDir
            )
        else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }

        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.environment = command.environment

        let res = runAndCapture(process)
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }

        if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
            return .failure(containmentErr)
        }

        if case .failure(let quarantineErr) = FileQuarantine.propagate(from: archiveURL, to: stagingDir) {
            return .failure(quarantineErr)
        }

        do {
            try moveVerifiedContents(from: stagingDir, to: destination)
        } catch {
            return .failure(FileOpError.from(error, action: "移动已解压文件"))
        }

        return .success(safePaths.count)
    }

    public static func extractSelectedAsync(
        _ paths: [String],
        from archiveURL: URL,
        to destination: URL
    ) async -> Result<Int, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let safePaths = paths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效归档条目"))
        }

        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
        }
        if lower.hasSuffix(".rar") && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
        }

        if case .failure(let safetyErr) = await validateSafeExtractionAsync(of: archiveURL, to: destination) {
            return .failure(safetyErr)
        }
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }

        let stagingResult: Result<URL, FileOpError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } catch {
                return .failure(FileOpError.from(error))
            }
            do {
                return .success(try makeStagingDirectory(appropriateFor: destination))
            } catch {
                return .failure(FileOpError.from(error, action: "创建临时暂存目录"))
            }
        }
        guard case .success(let stagingDir) = stagingResult else {
            if case .failure(let err) = stagingResult {
                return .failure(err)
            }
            return .failure(FileOpError(message: "创建临时暂存目录失败"))
        }
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        guard
            case .success(let command) = buildExtractCommand(
                safePaths: safePaths,
                archiveURL: archiveURL,
                stagingDir: stagingDir
            )
        else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }

        let res = await AsyncProcessRunner.run(
            executableURL: command.executableURL,
            arguments: command.arguments,
            environment: command.environment
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = res.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }
        if res.terminationStatus != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }

        let finalizeResult: Result<Int, FileOpError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
                return .failure(containmentErr)
            }
            if case .failure(let quarantineErr) = FileQuarantine.propagate(from: archiveURL, to: stagingDir) {
                return .failure(quarantineErr)
            }
            do {
                try moveVerifiedContents(from: stagingDir, to: destination)
            } catch {
                return .failure(FileOpError.from(error, action: "移动已解压文件"))
            }
            return .success(safePaths.count)
        }
        return finalizeResult
    }

    private struct ExtractCommandSpec: Sendable {
        let executableURL: URL
        let arguments: [String]
        let environment: [String: String]
    }

    private static func buildExtractCommand(
        safePaths: [String],
        archiveURL: URL,
        stagingDir: URL
    ) -> Result<ExtractCommandSpec, FileOpError> {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let lower = archiveURL.lastPathComponent.lowercased()
        let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
        if lower.hasSuffix(".rar") {
            guard let rarTool = availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path, "--"] + safePaths,
                        environment: env
                    )
                )
            case .unar(_, let unarPath):
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: ["-f", "-D", "-o", stagingDir.path, archiveURL.standardizedFileURL.path] + safePaths,
                        environment: env
                    )
                )
            }
        } else if lower.hasSuffix(".zip") {
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                    arguments: ["-o", "-q", "-d", stagingDir.path, archiveURL.path] + escapedPaths,
                    environment: env
                )
            )
        } else {
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path, "--"] + escapedPaths,
                    environment: env
                )
            )
        }
    }

    /// 安全提取单个归档成员并精确落盘至 `destinationURL`（用于 `NSFilePromiseProvider` 拖拽解压）。
    public static func extractMember(
        _ entryPath: String,
        from archiveURL: URL,
        toExactURL destinationURL: URL
    ) -> Result<URL, FileOpError> {
        guard let safePath = sanitizeRelativePath(entryPath) else {
            return .failure(FileOpError(message: "拒绝提取：无效的归档条目路径"))
        }
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        let tempRoot: URL
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            tempRoot = try makeStagingDirectory(appropriateFor: parentDir)
        } catch {
            return .failure(UserFacingErrorMapper.fileOpError(from: error, action: "创建临时解压目录"))
        }
        defer { try? fm.removeItem(at: tempRoot) }

        if case .failure(let err) = extractSelected([safePath], from: archiveURL, to: tempRoot) {
            return .failure(err)
        }

        let extractedItem = tempRoot.appendingPathComponent(safePath)
        guard fm.fileExists(atPath: extractedItem.path) else {
            return .failure(FileOpError(message: "归档中未找到提取产物：\(safePath)"))
        }
        do {
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: extractedItem, to: destinationURL)
            return .success(destinationURL)
        } catch {
            return .failure(UserFacingErrorMapper.fileOpError(from: error, action: "写入拖拽解压目标"))
        }
    }

    /// 将归档条目的修改时间文本解析为 `Date`（支持 `yyyy-MM-dd HH:mm`、`yyyy-MM-dd HH:mm:ss` 及 `bsdtar` 月日格式）。
    public static func parseModifiedDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "—" else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "MMM d yyyy", "MMM d HH:mm"] {
            df.dateFormat = fmt
            if let date = df.date(from: trimmed) {
                if fmt == "MMM d HH:mm" {
                    let cal = Calendar(identifier: .gregorian)
                    let now = Date()
                    var comps = cal.dateComponents([.month, .day, .hour, .minute], from: date)
                    comps.year = cal.component(.year, from: now)
                    if let adjusted = cal.date(from: comps) {
                        if adjusted > now.addingTimeInterval(86400 * 30),
                            let prevYear = cal.date(byAdding: .year, value: -1, to: adjusted)
                        {
                            return prevYear
                        }
                        return adjusted
                    }
                }
                return date
            }
        }
        return nil
    }

    public static func previewData(for entryPath: String, in archiveURL: URL, maxBytes: Int = 256 * 1024) -> Data? {
        guard let safe = sanitizeRelativePath(entryPath), maxBytes > 0 else { return nil }
        let lower = archiveURL.lastPathComponent.lowercased()
        let process = Process()
        if lower.hasSuffix(".zip") {
            guard !safe.hasPrefix("-") else { return nil }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", archiveURL.path, escapeArchiveMemberPattern(safe)]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xOf", archiveURL.path, "--", escapeArchiveMemberPattern(safe)]
        }

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        var processStarted = false
        do {
            try process.run()
            processStarted = true
            var collected = Data()
            let handle = outPipe.fileHandleForReading
            while collected.count < maxBytes {
                let remaining = maxBytes - collected.count
                guard let chunk = try handle.read(upToCount: min(32 * 1024, remaining)), !chunk.isEmpty else {
                    break
                }
                collected.append(chunk)
            }
            let truncatedByLimit = collected.count >= maxBytes
            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()
            if process.terminationStatus != 0 && (collected.isEmpty || !truncatedByLimit) {
                return nil
            }
            return collected
        } catch {
            if processStarted {
                if process.isRunning {
                    process.terminate()
                }
                process.waitUntilExit()
            }
            return nil
        }
    }

    public static func previewDataAsync(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024
    ) async -> Data? {
        if Task.isCancelled {
            return nil
        }
        guard let safe = sanitizeRelativePath(entryPath), maxBytes > 0 else { return nil }
        let lower = archiveURL.lastPathComponent.lowercased()
        let executableURL: URL
        let arguments: [String]
        if lower.hasSuffix(".zip") {
            guard !safe.hasPrefix("-") else { return nil }
            executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            arguments = ["-p", archiveURL.path, escapeArchiveMemberPattern(safe)]
        } else {
            executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            arguments = ["-xOf", archiveURL.path, "--", escapeArchiveMemberPattern(safe)]
        }

        let result = await AsyncProcessRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            captureStdout: true,
            captureStderr: false,
            maxStdoutBytes: maxBytes
        )
        if result.cancelled || result.launchError != nil {
            return nil
        }
        if result.terminationStatus != 0 && (result.stdout.isEmpty || !result.truncatedStdout) {
            return nil
        }
        return result.stdout
    }

    // MARK: - 解析器

    private static let zipListRegex = try? NSRegularExpression(
        pattern: #"^([d\-l][rwxstST\-]{9})\s+\S+\s+\S+\s+(\d+)\s+\S+\s+\d+\s+\S+\s+(\d{8}\.\d{6})\s+(.+)$"#
    )

    private static let tarListRegex = try? NSRegularExpression(
        pattern: #"^([d\-lh][rwxstST\-]{9})\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3}\s+\d+\s+[\d:]+)\s+(.+)$"#
    )

    private static func escapeArchiveMemberPattern(_ path: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(path.count)
        for ch in path {
            switch ch {
            case "\\", "[", "]", "*", "?":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    private static func listZipEntries(in url: URL) -> Result<[ArchiveEntry], FileOpError> {
        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs without zipinfo's `?` replacement.
        if case .success(let entries) = listTarEntries(in: url, ignoreMacOSJunk: true) {
            return .success(entries)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-l", "-T", url.path]
        let res = runAndCapture(process)
        if res.status != 0 && res.status != 1 {  // zipinfo returns 1 on empty/warnings
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 ZIP 目录失败" : msg))
        }

        return .success(parseZipInfoOutput(String(decoding: res.stdout, as: UTF8.self)))
    }

    private static func listZipEntriesAsync(in url: URL) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs without zipinfo's `?` replacement.
        if case .success(let entries) = await listTarEntriesAsync(in: url, ignoreMacOSJunk: true) {
            return .success(entries)
        }
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }

        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/zipinfo"),
            arguments: ["-l", "-T", url.path]
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = res.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 ZIP 目录失败" : msg))
        }
        if res.terminationStatus != 0 && res.terminationStatus != 1 {  // zipinfo returns 1 on empty/warnings
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 ZIP 目录失败" : msg))
        }

        return .success(parseZipInfoOutput(String(decoding: res.stdout, as: UTF8.self)))
    }

    private static func parseZipInfoOutput(_ text: String) -> [ArchiveEntry] {
        var rawEntries: [ArchiveEntry] = []
        let regex = zipListRegex

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let lineStr = String(line)
            guard let regex else { continue }
            let range = NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)
            guard let match = regex.firstMatch(in: lineStr, range: range),
                let modeR = Range(match.range(at: 1), in: lineStr),
                let sizeR = Range(match.range(at: 2), in: lineStr),
                let dateR = Range(match.range(at: 3), in: lineStr),
                let pathR = Range(match.range(at: 4), in: lineStr)
            else {
                continue
            }
            let mode = String(lineStr[modeR])
            let rawPath = String(lineStr[pathR])
            // zipinfo -l -T 不输出符号链接目标，无法校验其安全性，因此排除符号链接条目
            if mode.hasPrefix("l") { continue }
            let isDir = mode.hasPrefix("d") || rawPath.hasSuffix("/")
            guard let safe = sanitizeRelativePath(rawPath) else { continue }
            if safe.hasPrefix("__MACOSX") || safe.hasSuffix("/.DS_Store") || safe == ".DS_Store" { continue }
            let size = Int64(lineStr[sizeR]) ?? 0
            let modText = formatCompactTimestamp(String(lineStr[dateR]))
            rawEntries.append(ArchiveEntry(path: safe, isDirectory: isDir, uncompressedSize: size, modifiedText: modText))
        }
        return synthesizeAncestors(rawEntries)
    }

    private static func listTarEntries(
        in url: URL,
        ignoreMacOSJunk: Bool = false
    ) -> Result<[ArchiveEntry], FileOpError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", url.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process)
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }

        return .success(parseTarOutput(String(decoding: res.stdout, as: UTF8.self), ignoreMacOSJunk: ignoreMacOSJunk))
    }

    private static func listTarEntriesAsync(
        in url: URL,
        ignoreMacOSJunk: Bool = false
    ) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tvf", url.path],
            environment: env
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = res.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }
        if res.terminationStatus != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }

        return .success(parseTarOutput(String(decoding: res.stdout, as: UTF8.self), ignoreMacOSJunk: ignoreMacOSJunk))
    }

    private static func parseTarOutput(_ text: String, ignoreMacOSJunk: Bool) -> [ArchiveEntry] {
        var rawEntries: [ArchiveEntry] = []
        // LC_ALL=en_US.UTF-8 bsdtar -tvf:
        // -rw-r--r--  0 user  group  1234 Dec  5 12:25 path/to/file
        let regex = tarListRegex

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let lineStr = String(line)
            guard let regex else { continue }
            let range = NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)
            guard let match = regex.firstMatch(in: lineStr, range: range),
                let modeR = Range(match.range(at: 1), in: lineStr),
                let sizeR = Range(match.range(at: 2), in: lineStr),
                let dateR = Range(match.range(at: 3), in: lineStr),
                let pathR = Range(match.range(at: 4), in: lineStr)
            else {
                continue
            }
            let mode = String(lineStr[modeR])
            var rawPath = String(lineStr[pathR])
            var linkKind: ArchiveEntryLinkKind = .none
            var linkTarget: String? = nil

            if mode.hasPrefix("h") {
                guard let linkRange = rawPath.range(of: " link to ") else { continue }
                let target = String(rawPath[linkRange.upperBound...])
                guard normalizedRelativeComponents(from: target) != nil else { continue }
                rawPath = String(rawPath[..<linkRange.lowerBound])
                linkKind = .hardlink
                linkTarget = target
            } else if mode.hasPrefix("l") {
                guard let arrowRange = rawPath.range(of: " -> ") else { continue }
                let target = String(rawPath[arrowRange.upperBound...])
                let member = String(rawPath[..<arrowRange.lowerBound])
                guard !target.isEmpty,
                    !target.hasPrefix("/"),
                    !target.hasPrefix("~"),
                    let memberComps = normalizedRelativeComponents(from: member),
                    !memberComps.isEmpty
                else { continue }
                let targetComps = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard
                    resolveVirtualComponents(
                        base: Array(memberComps.dropLast()),
                        relative: targetComps,
                        symlinkMap: [:],
                        followFinalSymlink: false
                    ) != nil
                else { continue }
                rawPath = member
                linkKind = .symlink
                linkTarget = target
            }

            rawPath = rawPath.replacingOccurrences(of: "\\\\", with: "\\")
            let isDir = mode.hasPrefix("d") || rawPath.hasSuffix("/")
            guard let safe = sanitizeRelativePath(rawPath) else { continue }
            if ignoreMacOSJunk && (safe.hasPrefix("__MACOSX") || safe.hasSuffix("/.DS_Store") || safe == ".DS_Store") {
                continue
            }
            let size = Int64(lineStr[sizeR]) ?? 0
            let modText = String(lineStr[dateR]).replacingOccurrences(of: "  ", with: " ")
            rawEntries.append(
                ArchiveEntry(
                    path: safe,
                    isDirectory: isDir,
                    uncompressedSize: size,
                    modifiedText: modText,
                    linkKind: linkKind,
                    linkTarget: linkTarget
                ))
        }
        return synthesizeAncestors(rawEntries)
    }

    // MARK: - RAR 解析与安全校验（unar/lsar 或 7zz）

    private struct RawRarEntry: Sendable {
        let rawPath: String
        let isDirectory: Bool
        let size: Int64
        let modifiedText: String
        let isSymlink: Bool
        let isHardlink: Bool
        let linkTarget: String?
    }

    private static func listRawRarEntries(in url: URL) -> Result<[RawRarEntry], FileOpError> {
        guard let rarTool = availableRarTool() else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }
        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        switch rarTool {
        case .unar(let lsarPath, _):
            process.executableURL = URL(fileURLWithPath: lsarPath)
            process.arguments = ["-j", url.standardizedFileURL.path]
            let res = runAndCapture(process)
            guard res.status == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(FileOpError(message: msg.isEmpty ? "读取 RAR 归档失败" : msg))
            }
            return parseLsarJSON(res.stdout)

        case .sevenZZ(let path):
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["l", "-slt", "-ba", url.path]
            let res = runAndCapture(process)
            guard res.status == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(FileOpError(message: msg.isEmpty ? "读取 RAR 归档失败" : msg))
            }
            let text = String(decoding: res.stdout, as: UTF8.self)
            return .success(parseSevenZZListing(text))
        }
    }

    private static func listRawRarEntriesAsync(in url: URL) async -> Result<[RawRarEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard let rarTool = availableRarTool() else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        switch rarTool {
        case .unar(let lsarPath, _):
            let res = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: lsarPath),
                arguments: ["-j", url.standardizedFileURL.path],
                environment: env
            )
            if res.cancelled || Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            guard res.launchError == nil, res.terminationStatus == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = res.launchError?.localizedDescription ?? ""
                let detail = msg.isEmpty ? fallback : msg
                return .failure(FileOpError(message: detail.isEmpty ? "读取 RAR 归档失败" : detail))
            }
            return parseLsarJSON(res.stdout)

        case .sevenZZ(let path):
            let res = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: path),
                arguments: ["l", "-slt", "-ba", url.path],
                environment: env
            )
            if res.cancelled || Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            guard res.launchError == nil, res.terminationStatus == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = res.launchError?.localizedDescription ?? ""
                let detail = msg.isEmpty ? fallback : msg
                return .failure(FileOpError(message: detail.isEmpty ? "读取 RAR 归档失败" : detail))
            }
            let text = String(decoding: res.stdout, as: UTF8.self)
            return .success(parseSevenZZListing(text))
        }
    }

    private static func parseLsarJSON(_ data: Data) -> Result<[RawRarEntry], FileOpError> {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let contents = obj["lsarContents"] as? [[String: Any]]
        else {
            return .failure(FileOpError(message: "无法解析 lsar 输出的 RAR 目录结构"))
        }
        var result: [RawRarEntry] = []
        for item in contents {
            guard let rawPath = item["XADFileName"] as? String, !rawPath.isEmpty else { continue }
            let isDir = (item["XADIsDirectory"] as? Bool) ?? rawPath.hasSuffix("/")
            let size = (item["XADFileSize"] as? NSNumber)?.int64Value ?? 0
            let modRaw = (item["XADLastModificationDate"] as? String) ?? "—"
            let modText = modRaw.count >= 16 ? String(modRaw.prefix(16)) : modRaw
            let isLink = (item["XADIsLink"] as? Bool) ?? false
            let isHardlink = (item["XADIsHardLink"] as? Bool) ?? false
            let linkTarget = item["XADLinkDestination"] as? String
            result.append(
                RawRarEntry(
                    rawPath: rawPath,
                    isDirectory: isDir,
                    size: size,
                    modifiedText: modText,
                    isSymlink: isLink && !isHardlink,
                    isHardlink: isHardlink,
                    linkTarget: linkTarget
                ))
        }
        return .success(result)
    }

    private static func parseSevenZZListing(_ text: String) -> [RawRarEntry] {
        var result: [RawRarEntry] = []
        var curPath: String?
        var curSize: Int64 = 0
        var curMod: String = "—"
        var curFolder = false
        var curSymlink = false
        var curHardlink = false
        var curLinkTarget: String?

        func flush() {
            if let path = curPath, !path.isEmpty {
                result.append(
                    RawRarEntry(
                        rawPath: path,
                        isDirectory: curFolder || path.hasSuffix("/"),
                        size: curSize,
                        modifiedText: curMod,
                        isSymlink: curSymlink,
                        isHardlink: curHardlink,
                        linkTarget: curLinkTarget
                    ))
            }
            curPath = nil
            curSize = 0
            curMod = "—"
            curFolder = false
            curSymlink = false
            curHardlink = false
            curLinkTarget = nil
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty {
                flush()
                continue
            }
            guard let eq = line.range(of: " = ") else { continue }
            let key = String(line[..<eq.lowerBound])
            let val = String(line[eq.upperBound...])
            switch key {
            case "Path":
                if curPath != nil { flush() }
                curPath = val
            case "Size":
                curSize = Int64(val) ?? 0
            case "Modified":
                curMod = val.count >= 16 ? String(val.prefix(16)) : val
            case "Folder":
                curFolder = (val == "+")
            case "Symbolic Link":
                if !val.isEmpty {
                    curSymlink = true
                    curLinkTarget = val
                }
            case "Hard Link":
                if !val.isEmpty {
                    curHardlink = true
                    curLinkTarget = val
                }
            case "Attributes":
                if val.contains("l") && curLinkTarget != nil {
                    curSymlink = true
                }
            default:
                break
            }
        }
        flush()
        return result
    }

    private static func validateSafeRarExtraction(of archiveURL: URL, to destination: URL) -> Result<Void, FileOpError> {
        let rawResult = listRawRarEntries(in: archiveURL)
        guard case .success(let rawEntries) = rawResult else {
            if case .failure(let err) = rawResult {
                return .failure(err)
            }
            return .failure(FileOpError(message: "拒绝解压：无法校验 RAR 归档内容"))
        }
        return validateRawRarEntries(rawEntries, destination: destination)
    }

    private static func validateSafeRarExtractionAsync(of archiveURL: URL, to destination: URL) async -> Result<Void, FileOpError> {
        let rawResult = await listRawRarEntriesAsync(in: archiveURL)
        guard case .success(let rawEntries) = rawResult else {
            if case .failure(let err) = rawResult {
                return .failure(err)
            }
            return .failure(FileOpError(message: "拒绝解压：无法校验 RAR 归档内容"))
        }
        return validateRawRarEntries(rawEntries, destination: destination)
    }

    private static func validateRawRarEntries(_ rawEntries: [RawRarEntry], destination: URL) -> Result<Void, FileOpError> {

        let destStd = destination.resolvingSymlinksInPath().standardizedFileURL
        let destPath = destStd.path
        let destPrefix = destPath.hasSuffix("/") ? destPath : destPath + "/"

        func isContainedLexically(_ components: [String]) -> Bool {
            if components.isEmpty { return true }
            let candidate = destStd.appendingPathComponent(components.joined(separator: "/")).standardizedFileURL.path
            return candidate == destPath || candidate.hasPrefix(destPrefix)
        }

        var parsedEntries: [ParsedTarEntry] = []

        for item in rawEntries {
            if item.isHardlink {
                return .failure(FileOpError(message: "拒绝解压：RAR 归档包含不安全的硬链接「\(item.rawPath)」"))
            }
            guard let memberComps = normalizedRelativeComponents(from: item.rawPath),
                isContainedLexically(memberComps)
            else {
                return .failure(FileOpError(message: "拒绝解压：RAR 归档包含越界路径「\(item.rawPath)」"))
            }
            if item.isSymlink {
                guard let target = item.linkTarget,
                    !target.isEmpty,
                    !target.hasPrefix("/"),
                    !target.hasPrefix("~"),
                    !memberComps.isEmpty
                else {
                    return .failure(FileOpError(message: "拒绝解压：RAR 归档包含越界符号链接「\(item.rawPath)」"))
                }
                parsedEntries.append(
                    ParsedTarEntry(mode: "l", rawEntry: item.rawPath, memberComponents: memberComps, symlinkTarget: target))
            } else {
                parsedEntries.append(
                    ParsedTarEntry(mode: item.isDirectory ? "d" : "-", rawEntry: item.rawPath, memberComponents: memberComps, symlinkTarget: nil))
            }
        }

        return validateParsedArchiveEntries(parsedEntries, destination: destination, archiveLabel: "RAR ")
    }

    private static func listRarEntries(in url: URL) -> Result<[ArchiveEntry], FileOpError> {
        switch listRawRarEntries(in: url) {
        case .failure(let err):
            return .failure(err)
        case .success(let rawItems):
            return .success(convertRawRarEntries(rawItems))
        }
    }

    private static func listRarEntriesAsync(in url: URL) async -> Result<[ArchiveEntry], FileOpError> {
        switch await listRawRarEntriesAsync(in: url) {
        case .failure(let err):
            return .failure(err)
        case .success(let rawItems):
            return .success(convertRawRarEntries(rawItems))
        }
    }

    private static func convertRawRarEntries(_ rawItems: [RawRarEntry]) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        for item in rawItems {
            if item.isHardlink { continue }
            guard let safe = sanitizeRelativePath(item.rawPath) else { continue }
            if safe.hasPrefix("__MACOSX") || safe.hasSuffix("/.DS_Store") || safe == ".DS_Store" { continue }
            var linkKind: ArchiveEntryLinkKind = .none
            var linkTarget: String? = nil
            if item.isSymlink {
                guard let target = item.linkTarget,
                    !target.isEmpty,
                    !target.hasPrefix("/"),
                    !target.hasPrefix("~"),
                    let memberComps = normalizedRelativeComponents(from: safe),
                    !memberComps.isEmpty
                else { continue }
                let targetComps = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard
                    resolveVirtualComponents(
                        base: Array(memberComps.dropLast()),
                        relative: targetComps,
                        symlinkMap: [:],
                        followFinalSymlink: false
                    ) != nil
                else { continue }
                linkKind = .symlink
                linkTarget = target
            }
            entries.append(
                ArchiveEntry(
                    path: safe,
                    isDirectory: item.isDirectory,
                    uncompressedSize: item.size,
                    modifiedText: item.modifiedText,
                    linkKind: linkKind,
                    linkTarget: linkTarget
                ))
        }
        return synthesizeAncestors(entries)
    }

    private static func synthesizeAncestors(_ entries: [ArchiveEntry]) -> [ArchiveEntry] {
        var byPath: [String: ArchiveEntry] = [:]
        for entry in entries {
            byPath[entry.path] = entry
            var parent = entry.parentPath
            while !parent.isEmpty {
                if byPath[parent] == nil {
                    byPath[parent] = ArchiveEntry(path: parent, isDirectory: true, uncompressedSize: 0, modifiedText: "—")
                }
                let nextParent = (parent as NSString).deletingLastPathComponent
                parent = (nextParent == "." || nextParent == parent) ? "" : nextParent
            }
        }
        return Array(byPath.values)
    }

    private static func formatCompactTimestamp(_ raw: String) -> String {
        guard raw.count == 15, raw.contains(".") else { return raw }
        let yyyy = raw.prefix(4)
        let mm = raw.dropFirst(4).prefix(2)
        let dd = raw.dropFirst(6).prefix(2)
        let hh = raw.dropFirst(9).prefix(2)
        let mi = raw.dropFirst(11).prefix(2)
        return "\(yyyy)-\(mm)-\(dd) \(hh):\(mi)"
    }

    private static func runAndCapture(_ process: Process) -> (status: Int32, stdout: Data, stderr: Data) {
        do {
            let result = try SubprocessRunner.run(process)
            return (result.terminationStatus, result.stdout, result.stderr)
        } catch {
            return (-1, Data(), Data(error.localizedDescription.utf8))
        }
    }
}

/// 会话级临时归档解压缓存：供 Quick Look 与双击打开归档成员按需解压，带容量上限、LRU 淘汰及会话/退出清理。
public final class ArchivePreviewCache: @unchecked Sendable {
    public static let shared = ArchivePreviewCache()

    private struct CacheKey: Hashable {
        let archivePath: String
        let archiveMTime: Int64
        let archiveSize: Int64
        let internalPath: String
    }

    private struct CacheRecord {
        let fileURL: URL
        let sessionID: UUID
        let byteSize: Int64
        var lastAccess: Date
    }

    private let lock = NSLock()
    public let rootDirectory: URL
    public let maxCacheBytes: Int64
    private var records: [CacheKey: CacheRecord] = [:]

    public init(
        rootDirectory: URL? = nil,
        maxCacheBytes: Int64 = 256 * 1024 * 1024
    ) {
        self.rootDirectory =
            rootDirectory
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-archive-cache-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        self.maxCacheBytes = max(1024 * 1024, maxCacheBytes)
    }

    public var currentTotalBytes: Int64 {
        lock.withLock {
            records.values.reduce(0) { $0 + $1.byteSize }
        }
    }

    private static func archiveFingerprint(for archiveURL: URL) -> (path: String, mtime: Int64, size: Int64) {
        let std = archiveURL.standardizedFileURL
        let vals = try? std.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = Int64((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let size = Int64(vals?.fileSize ?? 0)
        return (std.path, mtime, size)
    }

    public func cachedFileURL(entryPath: String, in archiveURL: URL) -> URL? {
        guard let safe = ArchiveBrowseService.sanitizeRelativePath(entryPath) else { return nil }
        let fp = Self.archiveFingerprint(for: archiveURL)
        let key = CacheKey(archivePath: fp.path, archiveMTime: fp.mtime, archiveSize: fp.size, internalPath: safe)
        return lock.withLock {
            guard var rec = records[key] else { return nil }
            if FileManager.default.fileExists(atPath: rec.fileURL.path) {
                rec.lastAccess = Date()
                records[key] = rec
                return rec.fileURL
            }
            records.removeValue(forKey: key)
            return nil
        }
    }

    public func materializeAsync(
        entryPath: String,
        in archiveURL: URL,
        sessionID: UUID
    ) async -> Result<URL, FileOpError> {
        guard let safe = ArchiveBrowseService.sanitizeRelativePath(entryPath) else {
            return .failure(FileOpError(message: "拒绝提取：无效的归档条目路径"))
        }
        if let existing = cachedFileURL(entryPath: safe, in: archiveURL) {
            if FileQuarantine.hasQuarantineAttribute(at: archiveURL) {
                if case .failure(let quarantineErr) = FileQuarantine.propagate(from: archiveURL, to: existing) {
                    return .failure(quarantineErr)
                }
                guard FileQuarantine.hasQuarantineAttribute(at: existing) else {
                    return .failure(FileOpError(message: "未能验证缓存归档文件的安全隔离属性"))
                }
            }
            return .success(existing)
        }
        let fp = Self.archiveFingerprint(for: archiveURL)
        let key = CacheKey(archivePath: fp.path, archiveMTime: fp.mtime, archiveSize: fp.size, internalPath: safe)
        let sessionDir =
            rootDirectory
            .appendingPathComponent(sessionID.uuidString, isDirectory: true)
            .appendingPathComponent("\(abs(fp.path.hashValue))-\(fp.mtime)", isDirectory: true)

        let extractRes = await ArchiveBrowseService.extractSelectedAsync([safe], from: archiveURL, to: sessionDir)
        switch extractRes {
        case .failure(let err):
            return .failure(err)
        case .success:
            let fileURL = sessionDir.appendingPathComponent(safe)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return .failure(FileOpError(message: "解压后未找到目标文件：\(safe)"))
            }
            let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let evictedURLs: [URL] = lock.withLock {
                records[key] = CacheRecord(
                    fileURL: fileURL,
                    sessionID: sessionID,
                    byteSize: max(0, size),
                    lastAccess: Date()
                )
                return enforceCapLocked(preserving: key)
            }
            for oldURL in evictedURLs {
                try? FileManager.default.removeItem(at: oldURL)
            }
            return .success(fileURL)
        }
    }

    public func evictSession(_ sessionID: UUID) {
        let sessionDir = rootDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        lock.withLock {
            records = records.filter { $0.value.sessionID != sessionID }
        }
        try? FileManager.default.removeItem(at: sessionDir)
    }

    public func clearAll() {
        lock.withLock {
            records.removeAll()
        }
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    private func enforceCapLocked(preserving keepKey: CacheKey) -> [URL] {
        var total = records.values.reduce(Int64(0)) { $0 + $1.byteSize }
        guard total > maxCacheBytes else { return [] }
        let sortedKeys =
            records
            .filter { $0.key != keepKey }
            .sorted { $0.value.lastAccess < $1.value.lastAccess }
            .map(\.key)
        var evicted: [URL] = []
        for k in sortedKeys {
            guard total > maxCacheBytes else { break }
            if let removed = records.removeValue(forKey: k) {
                total -= removed.byteSize
                evicted.append(removed.fileURL)
            }
        }
        return evicted
    }
}
