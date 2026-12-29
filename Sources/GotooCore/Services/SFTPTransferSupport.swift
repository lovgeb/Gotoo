import Foundation
import os

/// 传输无活动看门狗：只要持续有字节流动就重置计时，暂停期间停止计时且恢复时重新归零，
/// 彻底替代固定的 300 秒墙钟超时。
public final class TransferInactivityWatchdog: Sendable {
    private struct State: Sendable {
        var lastActivityAt: Date
        var lastReportedBytes: Int64 = 0
        var isPaused: Bool = false
    }

    public let inactivityTimeout: TimeInterval

    private let state: OSAllocatedUnfairLock<State>

    public init(inactivityTimeout: TimeInterval = 60, startedAt: Date = Date()) {
        self.inactivityTimeout = max(1, inactivityTimeout)
        self.state = OSAllocatedUnfairLock(initialState: State(lastActivityAt: startedAt))
    }

    /// 当有字节推进时重置无活动计时器。
    public func recordBytes(_ bytes: Int64, at now: Date = Date()) {
        state.withLock { state in
            if bytes > state.lastReportedBytes {
                state.lastReportedBytes = bytes
                state.lastActivityAt = now
            }
        }
    }

    /// 通用心跳触碰（如握手成功或收到有效进度行）。
    public func touch(at now: Date = Date()) {
        state.withLock { state in
            state.lastActivityAt = now
        }
    }

    /// 暂停看门狗计时（暂停任意长时间都不会触发超时）。
    public func pause(at now: Date = Date()) {
        state.withLock { state in
            state.isPaused = true
            state.lastActivityAt = now
        }
    }

    /// 恢复看门狗计时并重置最后活动时间。
    public func resume(at now: Date = Date()) {
        state.withLock { state in
            state.isPaused = false
            state.lastActivityAt = now
        }
    }

    /// 返回当前是否已超过无活动阈值（暂停期间始终返回 `false`）。
    public func hasTimedOut(at now: Date = Date()) -> Bool {
        let timeout = inactivityTimeout
        return state.withLock { state in
            guard !state.isPaused else { return false }
            return now.timeIntervalSince(state.lastActivityAt) >= timeout
        }
    }
}

/// OpenSSH `sftp` PTY 进度条解析器。
public enum SFTPProgressParser {

    public struct Sample: Sendable, Equatable {
        public let fraction: Double
        public let transferredBytes: Int64
        public let estimatedTotalBytes: Int64

        public init(fraction: Double, transferredBytes: Int64, estimatedTotalBytes: Int64) {
            self.fraction = fraction
            self.transferredBytes = transferredBytes
            self.estimatedTotalBytes = estimatedTotalBytes
        }
    }

    /// 解析 OpenSSH `sftp` 输出块中最新的进度样本（自动剥离 ANSI 转义序列并按 `\r`/`\n` 拆分）。
    public static func parseLatestSample(
        from chunk: String,
        knownTotalBytes: Int64 = 0
    ) -> Sample? {
        let cleaned = stripANSIEscapes(chunk)
        let segments = cleaned.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        var latest: Sample?
        for segment in segments {
            if let sample = parseLine(segment, knownTotalBytes: knownTotalBytes) {
                latest = sample
            }
        }
        return latest
    }

    /// 解析单行 OpenSSH `sftp` 进度输出，例如：
    /// `archive.tar.gz   42%  128MB  12.4MB/s   00:15 ETA`
    public static func parseLine(
        _ line: String,
        knownTotalBytes: Int64 = 0
    ) -> Sample? {
        let trimmed = stripANSIEscapes(line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("%") else { return nil }

        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard tokens.count >= 2 else { return nil }

        for idx in 0..<(tokens.count - 1) {
            let pctToken = tokens[idx]
            guard pctToken.hasSuffix("%") else { continue }
            let pctStr = String(pctToken.dropLast())
            guard let pctInt = Int(pctStr), (0...100).contains(pctInt) else { continue }

            let sizeToken = String(tokens[idx + 1])
            guard let bytes = parseHumanByteSize(sizeToken) else { continue }

            let fraction = min(1.0, max(0.0, Double(pctInt) / 100.0))
            let estimatedTotal: Int64
            if knownTotalBytes > 0 {
                estimatedTotal = max(knownTotalBytes, bytes)
            } else if pctInt == 100 {
                estimatedTotal = bytes
            } else if pctInt > 0 && bytes > 0 {
                estimatedTotal = max(bytes, Int64((Double(bytes) / fraction).rounded()))
            } else {
                estimatedTotal = 0
            }
            return Sample(
                fraction: fraction,
                transferredBytes: bytes,
                estimatedTotalBytes: estimatedTotal
            )
        }
        return nil
    }

    /// 解析 OpenSSH `progressmeter.c` 字节大小格式（如 `512B`、`1280KB`、`12.4MB`、`1.2GB`、`4096`）。
    public static func parseHumanByteSize(_ token: String) -> Int64? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()

        let suffixes: [(String, Double)] = [
            ("TIB", 1024.0 * 1024.0 * 1024.0 * 1024.0),
            ("GIB", 1024.0 * 1024.0 * 1024.0),
            ("MIB", 1024.0 * 1024.0),
            ("KIB", 1024.0),
            ("TB", 1024.0 * 1024.0 * 1024.0 * 1024.0),
            ("GB", 1024.0 * 1024.0 * 1024.0),
            ("MB", 1024.0 * 1024.0),
            ("KB", 1024.0),
            ("T", 1024.0 * 1024.0 * 1024.0 * 1024.0),
            ("G", 1024.0 * 1024.0 * 1024.0),
            ("M", 1024.0 * 1024.0),
            ("K", 1024.0),
            ("B", 1.0),
        ]
        for (suffix, multiplier) in suffixes where upper.hasSuffix(suffix) {
            let numPart = String(upper.dropLast(suffix.count))
            if let value = Double(numPart), value.isFinite, value >= 0 {
                return Int64((value * multiplier).rounded())
            }
            return nil
        }
        if let raw = Double(upper), raw.isFinite, raw >= 0 {
            return Int64(raw.rounded())
        }
        return nil
    }

    public static func stripANSIEscapes(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\u{1B}" {
                let next = text.index(after: idx)
                if next < text.endIndex, text[next] == "[" {
                    var cursor = text.index(after: next)
                    while cursor < text.endIndex {
                        let scalar = text[cursor]
                        cursor = text.index(after: cursor)
                        if scalar.isASCII && scalar.isLetter {
                            break
                        }
                    }
                    idx = cursor
                    continue
                }
            }
            result.append(ch)
            idx = text.index(after: idx)
        }
        return result
    }
}

/// SFTP 符号链接目录探测工具：通过 `ls -d "<path>/."` 批量识别指向目录的符号链接。
public enum SFTPSymlinkProbe {

    public static func buildProbeCommands(
        parentPath: String,
        symlinkNames: [String]
    ) -> (commands: [String], probePathByName: [String: String]) {
        var base = parentPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.contains("//") {
            base = base.replacingOccurrences(of: "//", with: "/")
        }
        if base == "/" {
            base = ""
        } else {
            if !base.isEmpty && !base.hasPrefix("/") {
                base = "/\(base)"
            }
            if base.hasSuffix("/") {
                base = String(base.dropLast())
            }
        }

        var commands: [String] = []
        var probePathByName: [String: String] = [:]
        for name in symlinkNames where !name.isEmpty && name != "." && name != ".." {
            let probePath = "\(base)/\(name)/."
            guard case .success(let escaped) = NetworkService.validatedSFTPPath(probePath) else {
                continue
            }
            commands.append("ls -d \(escaped)")
            probePathByName[name] = probePath
        }
        return (commands, probePathByName)
    }

    public static func parseDirectorySymlinkNames(
        from output: String,
        probePathByName: [String: String]
    ) -> Set<String> {
        guard !probePathByName.isEmpty else { return [] }
        var matchedLines = Set<String>()
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("sftp>") {
                continue
            }
            matchedLines.insert(line)
        }

        var result = Set<String>()
        for (name, probePath) in probePathByName {
            let normalizedWithSlash = probePath.hasSuffix("/.") ? String(probePath.dropLast()) : probePath
            if matchedLines.contains(probePath) || matchedLines.contains(normalizedWithSlash) {
                result.insert(name)
            }
        }
        return result
    }
}

/// 本地目录递归上传预扫描规划器（供 WebDAV 与 FTP 递归上传使用）。
public enum LocalDirectoryUploadPlanner {

    public struct PlannedFile: Sendable, Equatable {
        public let localURL: URL
        public let remotePath: String
        public let size: Int64

        public init(localURL: URL, remotePath: String, size: Int64) {
            self.localURL = localURL
            self.remotePath = remotePath
            self.size = size
        }
    }

    public struct UploadPlan: Sendable, Equatable {
        public let directories: [String]
        public let files: [PlannedFile]
        public let totalBytes: Int64
        public let skippedCount: Int

        public init(directories: [String], files: [PlannedFile], totalBytes: Int64, skippedCount: Int = 0) {
            self.directories = directories
            self.files = files
            self.totalBytes = totalBytes
            self.skippedCount = skippedCount
        }
    }

    /// 递归扫描本地文件或文件夹，生成自顶向下的远程目录创建列表、待上传文件列表与总字节数。
    public static func plan(
        localURL: URL,
        remoteRootPath: String,
        skipRules: [TransferSkipRule] = [],
        onItemSkipped: (() -> Void)? = nil
    ) -> Result<UploadPlan, FileOpError> {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: localURL.path, isDirectory: &isDir) else {
            return .failure(FileOpError(message: "本地项目不存在：\(localURL.lastPathComponent)"))
        }

        let normalizedRemoteRoot = normalizeRemotePath(remoteRootPath)
        if !skipRules.isEmpty {
            let rootCandidate = TransferSkipCandidate(
                localURL: localURL,
                relativePath: localURL.lastPathComponent,
                isDirectory: isDir.boolValue
            )
            if TransferSkipRuleEngine.shouldSkip(rootCandidate, rules: skipRules) {
                onItemSkipped?()
                return .success(UploadPlan(directories: [], files: [], totalBytes: 0, skippedCount: 1))
            }
        }
        if !isDir.boolValue {
            let size = (try? fm.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            let file = PlannedFile(localURL: localURL, remotePath: normalizedRemoteRoot, size: max(0, size))
            return .success(UploadPlan(directories: [], files: [file], totalBytes: file.size, skippedCount: 0))
        }

        var directories: [String] = [normalizedRemoteRoot]
        var files: [PlannedFile] = []
        var totalBytes: Int64 = 0
        var skippedCount = 0
        var visitedDirs = Set<String>()
        let needsModificationDate = TransferSkipRuleEngine.rulesRequireModificationDate(skipRules)
        let resourceKeys: [URLResourceKey] =
            needsModificationDate
            ? [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            : [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

        func walk(localDir: URL, remoteDir: String, relativePrefix: String) -> FileOpError? {
            let canonical = localDir.resolvingSymlinksInPath().standardizedFileURL.path
            guard visitedDirs.insert(canonical).inserted else { return nil }

            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: localDir,
                    includingPropertiesForKeys: resourceKeys,
                    options: []
                )
            } catch {
                return FileOpError.from(error, action: "扫描本地目录")
            }

            let sortedChildren = children.sorted { lhs, rhs in
                lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
            for child in sortedChildren {
                let values = try? child.resourceValues(forKeys: Set(resourceKeys))
                if values?.isSymbolicLink == true {
                    continue
                }
                let childName = child.lastPathComponent
                let childRel = relativePrefix.isEmpty ? childName : "\(relativePrefix)/\(childName)"
                let childIsDir = values?.isDirectory == true
                if !skipRules.isEmpty {
                    let candidate = TransferSkipCandidate(
                        name: childName,
                        relativePath: childRel,
                        isDirectory: childIsDir,
                        fileSize: childIsDir ? nil : values?.fileSize.map { Int64(max(0, $0)) },
                        modificationDate: values?.contentModificationDate
                    )
                    if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                        skippedCount += 1
                        onItemSkipped?()
                        continue
                    }
                }
                let childRemote = joinRemotePath(parent: remoteDir, child: childName)
                if childIsDir {
                    directories.append(childRemote)
                    if let err = walk(localDir: child, remoteDir: childRemote, relativePrefix: childRel) {
                        return err
                    }
                } else {
                    let size = Int64(values?.fileSize ?? 0)
                    let safeSize = max(0, size)
                    files.append(PlannedFile(localURL: child, remotePath: childRemote, size: safeSize))
                    totalBytes += safeSize
                }
            }
            return nil
        }

        if let err = walk(localDir: localURL, remoteDir: normalizedRemoteRoot, relativePrefix: "") {
            return .failure(err)
        }
        return .success(UploadPlan(directories: directories, files: files, totalBytes: totalBytes, skippedCount: skippedCount))
    }

    private static func normalizeRemotePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        if path.isEmpty {
            return "/"
        }
        if !path.hasPrefix("/") {
            path = "/\(path)"
        }
        if path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func joinRemotePath(parent: String, child: String) -> String {
        let base = parent == "/" ? "" : (parent.hasSuffix("/") ? String(parent.dropLast()) : parent)
        return "\(base)/\(child)"
    }
}
