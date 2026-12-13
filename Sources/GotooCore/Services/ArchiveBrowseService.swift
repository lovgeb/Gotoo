import Foundation

/// 归档条目的只读虚拟目录项模型。
public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let name: String
    public let parentPath: String
    public let isDirectory: Bool
    public let uncompressedSize: Int64
    public let modifiedText: String

    public init(
        path: String,
        isDirectory: Bool,
        uncompressedSize: Int64,
        modifiedText: String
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
    }
}

/// 免全盘解压直接浏览 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ 内容与流式预览引擎。
public enum ArchiveBrowseService {

    public static func isSupportedArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") || lower.hasSuffix(".tar") || lower.hasSuffix(".tgz") ||
            lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tbz2") || lower.hasSuffix(".tar.bz2") ||
            lower.hasSuffix(".txz") || lower.hasSuffix(".tar.xz") {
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

    /// 解压前校验归档全部条目，拦截绝对路径、`..` 越界（Zip-Slip）以及逃逸目标目录的符号链接/硬链接。
    public static func validateSafeExtraction(of archiveURL: URL, to destination: URL) -> Result<Void, FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let destStd = destination.resolvingSymlinksInPath().standardizedFileURL
        let destPath = destStd.path
        let destPrefix = destPath.hasSuffix("/") ? destPath : destPath + "/"

        func isUnsafeRelativeMember(_ rawMember: String) -> Bool {
            var s = rawMember.trimmingCharacters(in: .newlines)
            if s.isEmpty { return false }
            if s.hasPrefix("/") || s.hasPrefix("~") { return true }
            while s.hasPrefix("./") { s.removeFirst(2) }
            if s == ".." { return true }
            let comps = s.split(separator: "/", omittingEmptySubsequences: false)
            if comps.contains("..") { return true }
            let resolved = destStd.appendingPathComponent(s).standardizedFileURL.path
            return resolved != destPath && !resolved.hasPrefix(destPrefix)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", archiveURL.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process)
        if res.status == 0 {
            let text = String(decoding: res.stdout, as: UTF8.self)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let lineStr = String(line)
                if let regex = tarListRegex,
                   let match = regex.firstMatch(in: lineStr, range: NSRange(lineStr.startIndex..<lineStr.endIndex, in: lineStr)),
                   let modeR = Range(match.range(at: 1), in: lineStr),
                   let pathR = Range(match.range(at: 4), in: lineStr) {
                    let mode = String(lineStr[modeR])
                    let rawEntry = String(lineStr[pathR])
                    if mode.hasPrefix("l"), let arrow = rawEntry.range(of: " -> ") {
                        let member = String(rawEntry[..<arrow.lowerBound])
                        let linkTarget = String(rawEntry[arrow.upperBound...])
                        if isUnsafeRelativeMember(member) || linkTarget.hasPrefix("/") {
                            return .failure(FileOpError(message: "拒绝解压：归档包含越界符号链接「\(rawEntry)」"))
                        }
                        var cleanMember = member
                        while cleanMember.hasPrefix("./") { cleanMember.removeFirst(2) }
                        let linkParent = destStd.appendingPathComponent(cleanMember).deletingLastPathComponent()
                        let resolvedTarget = linkParent.appendingPathComponent(linkTarget).standardizedFileURL.path
                        if resolvedTarget != destPath && !resolvedTarget.hasPrefix(destPrefix) {
                            return .failure(FileOpError(message: "拒绝解压：符号链接目标逃逸出解压目录「\(rawEntry)」"))
                        }
                    } else if mode.hasPrefix("h"), let linkRange = rawEntry.range(of: " link to ") {
                        let member = String(rawEntry[..<linkRange.lowerBound])
                        let hardTarget = String(rawEntry[linkRange.upperBound...])
                        if isUnsafeRelativeMember(member) || isUnsafeRelativeMember(hardTarget) {
                            return .failure(FileOpError(message: "拒绝解压：归档包含越界硬链接「\(rawEntry)」"))
                        }
                    } else if isUnsafeRelativeMember(rawEntry) {
                        return .failure(FileOpError(message: "拒绝解压：归档包含越界路径「\(rawEntry)」"))
                    }
                }
            }
            return .success(())
        }

        if archiveURL.lastPathComponent.lowercased().hasSuffix(".zip") {
            let zipInfo = Process()
            zipInfo.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
            zipInfo.arguments = ["-1", archiveURL.path]
            let zRes = runAndCapture(zipInfo)
            if zRes.status == 0 || zRes.status == 1 {
                let zText = String(decoding: zRes.stdout, as: UTF8.self)
                for line in zText.split(separator: "\n", omittingEmptySubsequences: true) {
                    let rawEntry = String(line)
                    if isUnsafeRelativeMember(rawEntry) {
                        return .failure(FileOpError(message: "拒绝解压：ZIP 包含越界路径「\(rawEntry)」"))
                    }
                }
            }
        }
        return .success(())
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
        return allEntries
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
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError(message: error.localizedDescription))
        }

        let lower = archiveURL.lastPathComponent.lowercased()
        let process = Process()
        if lower.hasSuffix(".zip") {
            if safePaths.contains(where: { $0.hasPrefix("-") }) {
                return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
            }
            let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-o", "-q", "-d", destination.path, archiveURL.path] + escapedPaths
        } else {
            let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xf", archiveURL.path, "-C", destination.path, "--"] + escapedPaths
        }
        let res = runAndCapture(process, processBox: processBox)
        if processBox?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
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
        if res.status != 0 && res.status != 1 { // zipinfo returns 1 on empty/warnings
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
                  let pathR = Range(match.range(at: 4), in: lineStr) else {
                continue
            }
            let mode = String(lineStr[modeR])
            let rawPath = String(lineStr[pathR])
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
                  let pathR = Range(match.range(at: 4), in: lineStr) else {
                continue
            }
            let mode = String(lineStr[modeR])
            var rawPath = String(lineStr[pathR])
            if mode.hasPrefix("h"), let linkRange = rawPath.range(of: " link to ") {
                rawPath = String(rawPath[..<linkRange.lowerBound])
            } else if let arrowRange = rawPath.range(of: " -> ") {
                rawPath = String(rawPath[..<arrowRange.lowerBound])
            }
            rawPath = rawPath.replacingOccurrences(of: "\\\\", with: "\\")
            let isDir = mode.hasPrefix("d") || rawPath.hasSuffix("/")
            guard let safe = sanitizeRelativePath(rawPath) else { continue }
            if ignoreMacOSJunk && (safe.hasPrefix("__MACOSX") || safe.hasSuffix("/.DS_Store") || safe == ".DS_Store") {
                continue
            }
            let size = Int64(lineStr[sizeR]) ?? 0
            let modText = String(lineStr[dateR]).replacingOccurrences(of: "  ", with: " ")
            rawEntries.append(ArchiveEntry(path: safe, isDirectory: isDir, uncompressedSize: size, modifiedText: modText))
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
