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

/// 免全盘解压直接浏览 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ 内容与流式预览引擎。
public enum ArchiveBrowseService {

    public static func isSupportedArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") || lower.hasSuffix(".tar") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tbz2")
            || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".txz") || lower.hasSuffix(".tar.xz")
        {
            return true
        }
        return false
    }

    /// 规范化归档相对路径并防 Zip-Slip (`../` 逃逸与绝对路径)。
    public static func sanitizeRelativePath(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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
                let key = resolved.joined(separator: "/")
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

    /// 解压前严格（fail-closed）校验归档全部条目，拦截绝对路径、`..` 越界（Zip-Slip）、全部硬链接以及单跳/多跳逃逸符号链接。
    public static func validateSafeExtraction(of archiveURL: URL, to destination: URL) -> Result<Void, FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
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
        var parsedEntries: [ParsedTarEntry] = []
        var symlinkMap: [String: String] = [:]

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
                let key = memberComps.joined(separator: "/")
                symlinkMap[key] = linkTarget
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

        // 第二遍：结合完整虚拟符号链接映射校验所有父目录与多跳目标路径
        for entry in parsedEntries {
            guard let leafName = entry.memberComponents.last else { continue }
            let parentComps = Array(entry.memberComponents.dropLast())
            guard
                let resolvedParent = resolveVirtualComponents(
                    base: [],
                    relative: parentComps,
                    symlinkMap: symlinkMap,
                    followFinalSymlink: true
                ), isContainedLexically(resolvedParent)
            else {
                return .failure(FileOpError(message: "拒绝解压：归档条目父路径通过符号链接逃逸「\(entry.rawEntry)」"))
            }

            if let linkTarget = entry.symlinkTarget {
                let canonicalKey = (resolvedParent + [leafName]).joined(separator: "/")
                if symlinkMap[canonicalKey] == nil {
                    symlinkMap[canonicalKey] = linkTarget
                }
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
                    return .failure(FileOpError(message: "拒绝解压：符号链接目标逃逸出解压目录「\(entry.rawEntry)」"))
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
                    return .failure(FileOpError(message: "拒绝解压：归档条目通过符号链接逃逸出解压目录「\(entry.rawEntry)」"))
                }
            }
        }

        return .success(())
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
                return .failure(FileOpError(message: "拒绝解压：无法验证已解压条目「\(item.lastPathComponent)」：\(error.localizedDescription)"))
            }
        }

        if let enumerationError {
            return .failure(FileOpError(message: "拒绝解压：校验已解压目录时发生错误：\(enumerationError.localizedDescription)"))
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
        listEntries(in: archiveURL, processBox: nil)
    }

    public static func listEntriesAsync(in archiveURL: URL) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let processBox = ArchiveLockedProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                listEntries(in: archiveURL, processBox: processBox)
            }.value
        } onCancel: {
            processBox.cancel()
        }
    }

    private static func listEntries(
        in archiveURL: URL,
        processBox: ArchiveLockedProcessBox?
    ) -> Result<[ArchiveEntry], FileOpError> {
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") {
            return listZipEntries(in: archiveURL, processBox: processBox)
        }
        return listTarEntries(in: archiveURL, processBox: processBox)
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
        extractSelected(paths, from: archiveURL, to: destination, processBox: nil)
    }

    public static func extractSelectedAsync(
        _ paths: [String],
        from archiveURL: URL,
        to destination: URL
    ) async -> Result<Int, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let processBox = ArchiveLockedProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                extractSelected(paths, from: archiveURL, to: destination, processBox: processBox)
            }.value
        } onCancel: {
            processBox.cancel()
        }
    }

    private static func extractSelected(
        _ paths: [String],
        from archiveURL: URL,
        to destination: URL,
        processBox: ArchiveLockedProcessBox?
    ) -> Result<Int, FileOpError> {
        if processBox?.isCancelled == true {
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

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination) {
            return .failure(safetyErr)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }

        let stagingDir: URL
        do {
            stagingDir = try makeStagingDirectory(appropriateFor: destination)
        } catch {
            return .failure(FileOpError(message: "无法创建临时暂存目录：\(error.localizedDescription)"))
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
        if lower.hasSuffix(".zip") {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-o", "-q", "-d", stagingDir.path, archiveURL.path] + escapedPaths
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xf", archiveURL.path, "-C", stagingDir.path, "--"] + escapedPaths
        }
        let res = runAndCapture(process, processBox: processBox)
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }

        if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
            return .failure(containmentErr)
        }

        do {
            try moveVerifiedContents(from: stagingDir, to: destination)
        } catch {
            return .failure(FileOpError(message: "移动已校验的解压文件失败：\(error.localizedDescription)"))
        }

        return .success(safePaths.count)
    }

    public static func previewData(for entryPath: String, in archiveURL: URL, maxBytes: Int = 256 * 1024) -> Data? {
        previewData(for: entryPath, in: archiveURL, maxBytes: maxBytes, processBox: nil)
    }

    public static func previewDataAsync(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024
    ) async -> Data? {
        if Task.isCancelled {
            return nil
        }
        let processBox = ArchiveLockedProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                previewData(for: entryPath, in: archiveURL, maxBytes: maxBytes, processBox: processBox)
            }.value
        } onCancel: {
            processBox.cancel()
        }
    }

    private static func previewData(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int,
        processBox: ArchiveLockedProcessBox?
    ) -> Data? {
        if processBox?.isCancelled == true { return nil }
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
        do {
            if processBox?.isCancelled == true { return nil }
            try process.run()
            processBox?.attach(process)
            var collected = Data()
            let handle = outPipe.fileHandleForReading
            while collected.count < maxBytes {
                if processBox?.isCancelled == true { break }
                let remaining = maxBytes - collected.count
                let chunk = handle.readData(ofLength: min(32 * 1024, remaining))
                if chunk.isEmpty { break }
                collected.append(chunk)
            }
            let cancelled = processBox?.isCancelled == true
            let truncatedByLimit = collected.count >= maxBytes
            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()
            processBox?.clear()
            if cancelled {
                return nil
            }
            if process.terminationStatus != 0 && (collected.isEmpty || !truncatedByLimit) {
                return nil
            }
            return collected
        } catch {
            processBox?.clear()
            return nil
        }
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

    private static func listZipEntries(
        in url: URL,
        processBox: ArchiveLockedProcessBox? = nil
    ) -> Result<[ArchiveEntry], FileOpError> {
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs without zipinfo's `?` replacement.
        if case .success(let entries) = listTarEntries(in: url, ignoreMacOSJunk: true, processBox: processBox) {
            return .success(entries)
        }
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-l", "-T", url.path]
        let res = runAndCapture(process, processBox: processBox)
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if res.status != 0 && res.status != 1 {  // zipinfo returns 1 on empty/warnings
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 ZIP 目录失败" : msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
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
        return .success(synthesizeAncestors(rawEntries))
    }

    private static func listTarEntries(
        in url: URL,
        ignoreMacOSJunk: Bool = false,
        processBox: ArchiveLockedProcessBox? = nil
    ) -> Result<[ArchiveEntry], FileOpError> {
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", url.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, processBox: processBox)
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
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
        return .success(synthesizeAncestors(rawEntries))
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

    private static func runAndCapture(
        _ process: Process,
        processBox: ArchiveLockedProcessBox? = nil
    ) -> (status: Int32, stdout: Data, stderr: Data) {
        if processBox?.isCancelled == true {
            return (-1, Data(), Data("任务已取消".utf8))
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = ArchiveLockedDataBox()
        let errBox = ArchiveLockedDataBox()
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
            if processBox?.isCancelled == true {
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                if outBox.finishOnce() { drainGroup.leave() }
                if errBox.finishOnce() { drainGroup.leave() }
                return (-1, Data(), Data("任务已取消".utf8))
            }
            try process.run()
            processBox?.attach(process)
            process.waitUntilExit()
            processBox?.clear()
            if processBox?.isCancelled == true {
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                if outBox.finishOnce() { drainGroup.leave() }
                if errBox.finishOnce() { drainGroup.leave() }
                return (-1, Data(), Data("任务已取消".utf8))
            }
            _ = drainGroup.wait(timeout: .now() + 2.0)
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            if outBox.finishOnce() { drainGroup.leave() }
            if errBox.finishOnce() { drainGroup.leave() }
            return (process.terminationStatus, outBox.snapshot(), errBox.snapshot())
        } catch {
            processBox?.clear()
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            if outBox.finishOnce() { drainGroup.leave() }
            if errBox.finishOnce() { drainGroup.leave() }
            return (-1, Data(), Data(error.localizedDescription.utf8))
        }
    }
}

private final class ArchiveLockedProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func attach(_ process: Process) {
        let shouldTerminate: Bool = lock.withLock {
            self.process = process
            return cancelled
        }
        if shouldTerminate, process.isRunning {
            process.terminate()
        }
    }

    func clear() {
        lock.withLock {
            self.process = nil
        }
    }

    func cancel() {
        let current: Process? = lock.withLock {
            cancelled = true
            let proc = process
            process = nil
            return proc
        }
        if let current, current.isRunning {
            current.terminate()
        }
    }
}

private final class ArchiveLockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }

    func finishOnce() -> Bool {
        lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
    }

    func snapshot() -> Data {
        lock.withLock { data }
    }
}
