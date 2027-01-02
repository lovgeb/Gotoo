import Foundation
import GotooAI
import os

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

/// 归档格式统一分类器。
public enum ArchiveKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case zip
    case tar
    case tgz
    case tarGz
    case tbz2
    case tarBz2
    case txz
    case tarXz
    case sevenZ
    case rar

    public var isWritable: Bool { self == .zip || self == .sevenZ }
}

/// 仅驻留内存的会话级归档密码缓存（按窗口/窗格会话隔离，绝不落盘或写入日志）。
public final class ArchiveSessionPasswordStore: Sendable {
    public static let shared = ArchiveSessionPasswordStore()

    private struct Key: Hashable, Sendable {
        let sessionID: UUID
        let archivePath: String
    }

    private let passwords = OSAllocatedUnfairLock(initialState: [Key: String]())

    public init() {}

    public func password(for archiveURL: URL, sessionID: UUID) -> String? {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        return passwords.withLock { $0[key] }
    }

    public func setPassword(_ password: String, for archiveURL: URL, sessionID: UUID) {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        passwords.withLock { passwords in
            if password.isEmpty {
                passwords.removeValue(forKey: key)
            } else {
                passwords[key] = password
            }
        }
    }

    public func removePassword(for archiveURL: URL, sessionID: UUID) {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        passwords.withLock {
            _ = $0.removeValue(forKey: key)
        }
    }

    public func clearSession(_ sessionID: UUID) {
        passwords.withLock { passwords in
            passwords = passwords.filter { $0.key.sessionID != sessionID }
        }
    }

    public func clearAll() {
        passwords.withLock {
            $0.removeAll()
        }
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

    public static func archiveKind(for url: URL) -> ArchiveKind? {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".tar.gz") { return .tarGz }
        if lower.hasSuffix(".tar.bz2") { return .tarBz2 }
        if lower.hasSuffix(".tar.xz") { return .tarXz }
        if lower.hasSuffix(".zip") { return .zip }
        if lower.hasSuffix(".tar") { return .tar }
        if lower.hasSuffix(".tgz") { return .tgz }
        if lower.hasSuffix(".tbz2") { return .tbz2 }
        if lower.hasSuffix(".txz") { return .txz }
        if lower.hasSuffix(".7z") { return .sevenZ }
        if lower.hasSuffix(".rar") { return .rar }
        return nil
    }

    public static func isWritableArchive(_ url: URL) -> Bool {
        isWritableArchive(url, sevenZZPath: availableSevenZZTool())
    }

    internal static func isWritableArchive(_ url: URL, sevenZZPath: String?) -> Bool {
        guard let kind = archiveKind(for: url) else { return false }
        switch kind {
        case .zip:
            return true
        case .sevenZ:
            return sevenZZPath != nil
        default:
            return false
        }
    }

    public static func isRarArchive(_ url: URL) -> Bool {
        archiveKind(for: url) == .rar
    }

    public static func is7zArchive(_ url: URL) -> Bool {
        archiveKind(for: url) == .sevenZ
    }

    public static func isSupportedArchive(_ url: URL) -> Bool {
        archiveKind(for: url) != nil
    }

    /// 校验 `.zip` 归档文件是否以合法 ZIP 签名（`PK\x03\x04` 或 `PK\x05\x06`）起始于字节偏移 0，防止 TAR+ZIP 多态文件绕过。
    public static func validateZipHeader(at archiveURL: URL) -> Result<Void, FileOpError> {
        guard let handle = try? FileHandle(forReadingFrom: archiveURL) else {
            return .failure(FileOpError(message: "拒绝解压：无法读取 ZIP 文件头「\(archiveURL.lastPathComponent)」"))
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else {
            return .failure(FileOpError(message: "拒绝解压：无效的 ZIP 文件头「\(archiveURL.lastPathComponent)」"))
        }
        let isLocalFileHeader = header.elementsEqual([0x50, 0x4B, 0x03, 0x04])
        let isEmptyArchiveEOCD = header.elementsEqual([0x50, 0x4B, 0x05, 0x06])
        guard isLocalFileHeader || isEmptyArchiveEOCD else {
            return .failure(FileOpError(message: "拒绝解压：ZIP 文件头签名无效「\(archiveURL.lastPathComponent)」"))
        }
        return .success(())
    }

    /// 检查 ZIP 文件是否包含加密条目（解析中央目录或首个本地文件头的加密标志位 bit 0，无外部进程开销）。
    public static func zipContainsEncryptedEntries(at url: URL) -> Bool {
        guard archiveKind(for: url) == .zip,
            let handle = try? FileHandle(forReadingFrom: url)
        else {
            return false
        }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize >= 22 else {
            return false
        }

        let tailSize = min(fileSize, UInt64(65_557))
        let tailStart = fileSize - tailSize
        guard (try? handle.seek(toOffset: tailStart)) != nil,
            let tailData = try? handle.read(upToCount: Int(tailSize)),
            tailData.count >= 22
        else {
            return false
        }

        func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        // 从尾部向前查找 EOCD 签名 0x06054b50
        var eocdOffset: Int?
        var idx = tailData.count - 22
        while idx >= 0 {
            if readUInt32LE(tailData, at: idx) == 0x0605_4b50 {
                let commentLen = Int(readUInt16LE(tailData, at: idx + 20))
                if idx + 22 + commentLen == tailData.count {
                    eocdOffset = idx
                    break
                }
            }
            if idx == 0 { break }
            idx -= 1
        }

        if let eocd = eocdOffset {
            let cdSize = UInt64(readUInt32LE(tailData, at: eocd + 12))
            let cdOffset = UInt64(readUInt32LE(tailData, at: eocd + 16))
            if cdOffset < fileSize && cdSize > 0 && cdSize <= 64 * 1024 * 1024,
                (try? handle.seek(toOffset: cdOffset)) != nil,
                let cdData = try? handle.read(upToCount: Int(cdSize))
            {
                var pos = 0
                while pos + 46 <= cdData.count {
                    guard readUInt32LE(cdData, at: pos) == 0x0201_4b50 else { break }
                    let flags = readUInt16LE(cdData, at: pos + 8)
                    if (flags & 0x0001) != 0 {
                        return true
                    }
                    let nameLen = Int(readUInt16LE(cdData, at: pos + 28))
                    let extraLen = Int(readUInt16LE(cdData, at: pos + 30))
                    let commentLen = Int(readUInt16LE(cdData, at: pos + 32))
                    pos += 46 + nameLen + extraLen + commentLen
                }
                return false
            }
        }

        // 回退：检查首个本地文件头 0x04034b50
        guard (try? handle.seek(toOffset: 0)) != nil,
            let header = try? handle.read(upToCount: 30),
            header.count >= 8,
            readUInt32LE(header, at: 0) == 0x0403_4b50
        else {
            return false
        }
        return (readUInt16LE(header, at: 6) & 0x0001) != 0
    }

    private static func normalizedPassword(_ password: String?) -> Result<String?, FileOpError> {
        guard let password, !password.isEmpty else {
            return .success(nil)
        }
        guard FileService.isValidZipPassword(password) else {
            return .failure(FileOpError(message: "归档密码不能包含换行符或空字符"))
        }
        return .success(password)
    }

    internal static func classifyArchivePasswordError(
        status: Int32,
        stderr: String,
        stdout: String = "",
        kind: ArchiveKind?,
        archiveName: String,
        passwordProvided: Bool
    ) -> FileOpError? {
        let combined = (stderr + "\n" + stdout).lowercased()

        if kind == .zip {
            if status == 5 || status == 82
                || combined.contains("incorrect password")
                || combined.contains("unable to get password")
                || combined.contains("password")
                || combined.contains("encrypted")
            {
                return passwordProvided
                    ? FileOpError.archiveWrongPassword(archiveName: archiveName)
                    : FileOpError.archivePasswordRequired(archiveName: archiveName)
            }
        }

        let passwordSignals = [
            "wrong password",
            "incorrect password",
            "bad password",
            "password required",
            "password is required",
            "requires a password",
            "can not open encrypted archive",
            "cannot open encrypted archive",
            "data error in encrypted file",
            "encrypted archive",
            "encrypted file",
            "passphrase",
            "need a password",
        ]
        if passwordSignals.contains(where: { combined.contains($0) }) {
            return passwordProvided
                ? FileOpError.archiveWrongPassword(archiveName: archiveName)
                : FileOpError.archivePasswordRequired(archiveName: archiveName)
        }
        return nil
    }

    private static let rarToolCacheTTL: TimeInterval = 5.0
    private static let rarToolCache = RarToolProbeCache()
    private static let sevenZZToolCache = SevenZZToolProbeCache()
    private static let taskCancelledError = FileOpError(message: "任务已取消")

    private final class SevenZZToolProbeCache: Sendable {
        enum LookupResult: Sendable {
            case miss
            case hit(String?)
        }

        private struct Entry: Sendable {
            let pathEnvironment: String
            let expiresAt: TimeInterval
            let path: String?
        }

        private let entry = OSAllocatedUnfairLock<Entry?>(initialState: nil)

        func lookup(pathEnvironment: String, now: TimeInterval) -> LookupResult {
            entry.withLock { entry in
                guard let entry,
                    entry.pathEnvironment == pathEnvironment,
                    now < entry.expiresAt
                else {
                    return .miss
                }
                return .hit(entry.path)
            }
        }

        func store(_ path: String?, pathEnvironment: String, now: TimeInterval, ttl: TimeInterval) {
            entry.withLock {
                $0 = Entry(
                    pathEnvironment: pathEnvironment,
                    expiresAt: now + max(0, ttl),
                    path: path
                )
            }
        }

        func reset() {
            entry.withLock {
                $0 = nil
            }
        }
    }

    private final class RarToolProbeCache: Sendable {
        enum LookupResult: Sendable {
            case miss
            case hit(ArchiveRarTool?)
        }

        private struct Entry: Sendable {
            let pathEnvironment: String
            let expiresAt: TimeInterval
            let tool: ArchiveRarTool?
        }

        private let entry = OSAllocatedUnfairLock<Entry?>(initialState: nil)

        func lookup(pathEnvironment: String, now: TimeInterval) -> LookupResult {
            entry.withLock { entry in
                guard let entry,
                    entry.pathEnvironment == pathEnvironment,
                    now < entry.expiresAt
                else {
                    return .miss
                }
                return .hit(entry.tool)
            }
        }

        func store(_ tool: ArchiveRarTool?, pathEnvironment: String, now: TimeInterval, ttl: TimeInterval) {
            entry.withLock {
                $0 = Entry(
                    pathEnvironment: pathEnvironment,
                    expiresAt: now + max(0, ttl),
                    tool: tool
                )
            }
        }

        func reset() {
            entry.withLock {
                $0 = nil
            }
        }
    }

    internal static func resetRarToolCacheForTesting() {
        rarToolCache.reset()
    }

    public static func resetSevenZZToolCache() {
        sevenZZToolCache.reset()
    }

    /// 查找本机可用的 `7zz` 可执行文件路径（独立于 `availableRarTool()`，即使同时安装了 `unar` 也能直接定位 `7zz`）。
    public static func availableSevenZZTool(
        searchPaths: [String]? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        resolveAvailableSevenZZTool(searchPaths: searchPaths, fileManager: fileManager)
    }

    internal static func resolveAvailableSevenZZTool(
        searchPaths: [String]? = nil,
        fileManager: FileManager = .default,
        pathEnvironment: String? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        ttl: TimeInterval = rarToolCacheTTL,
        isExecutable: ((String) -> Bool)? = nil
    ) -> String? {
        let useDefaultCache = searchPaths == nil && fileManager === FileManager.default
        let resolvedPathEnv = pathEnvironment ?? (ProcessInfo.processInfo.environment["PATH"] ?? "")
        if useDefaultCache, case .hit(let cached) = sevenZZToolCache.lookup(pathEnvironment: resolvedPathEnv, now: now) {
            return cached
        }

        let dirs: [String]
        if let searchPaths {
            dirs = searchPaths
        } else {
            let envPaths =
                resolvedPathEnv
                .split(separator: ":")
                .map(String.init)
            dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"] + envPaths
        }

        let executableCheck: (String) -> Bool = isExecutable ?? { fileManager.isExecutableFile(atPath: $0) }
        var seen = Set<String>()
        var resolvedPath: String?
        for dir in dirs {
            let cleanDir = dir.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanDir.isEmpty, seen.insert(cleanDir).inserted else { continue }
            let candidate = (cleanDir as NSString).appendingPathComponent("7zz")
            if executableCheck(candidate) {
                resolvedPath = candidate
                break
            }
        }

        if useDefaultCache {
            sevenZZToolCache.store(resolvedPath, pathEnvironment: resolvedPathEnv, now: now, ttl: ttl)
        }
        return resolvedPath
    }

    /// 查找本机可用的 `.rar` 工具链（优先 `lsar` + `unar`，其次 `7zz`）。
    public static func availableRarTool(
        searchPaths: [String]? = nil,
        fileManager: FileManager = .default
    ) -> ArchiveRarTool? {
        resolveAvailableRarTool(searchPaths: searchPaths, fileManager: fileManager)
    }

    internal static func resolveAvailableRarTool(
        searchPaths: [String]? = nil,
        fileManager: FileManager = .default,
        pathEnvironment: String? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        ttl: TimeInterval = rarToolCacheTTL,
        isExecutable: ((String) -> Bool)? = nil
    ) -> ArchiveRarTool? {
        let useDefaultCache = searchPaths == nil && fileManager === FileManager.default
        let resolvedPathEnv = pathEnvironment ?? (ProcessInfo.processInfo.environment["PATH"] ?? "")
        if useDefaultCache, case .hit(let cached) = rarToolCache.lookup(pathEnvironment: resolvedPathEnv, now: now) {
            return cached
        }

        let dirs: [String]
        if let searchPaths {
            dirs = searchPaths
        } else {
            let envPaths =
                resolvedPathEnv
                .split(separator: ":")
                .map(String.init)
            dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"] + envPaths
        }

        let executableCheck: (String) -> Bool = isExecutable ?? { fileManager.isExecutableFile(atPath: $0) }

        func findExecutable(_ name: String) -> String? {
            var seen = Set<String>()
            for dir in dirs {
                let cleanDir = dir.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanDir.isEmpty, seen.insert(cleanDir).inserted else { continue }
                let candidate = (cleanDir as NSString).appendingPathComponent(name)
                if executableCheck(candidate) {
                    return candidate
                }
            }
            return nil
        }

        let resolvedTool: ArchiveRarTool?
        if let lsar = findExecutable("lsar"), let unar = findExecutable("unar") {
            resolvedTool = .unar(lsarPath: lsar, unarPath: unar)
        } else if let sevenZZ = findExecutable("7zz") {
            resolvedTool = .sevenZZ(path: sevenZZ)
        } else {
            resolvedTool = nil
        }

        if useDefaultCache {
            rarToolCache.store(resolvedTool, pathEnvironment: resolvedPathEnv, now: now, ttl: ttl)
        }
        return resolvedTool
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
    public static func validateSafeExtraction(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        allowSymlinks: Bool = true
    ) -> Result<Void, FileOpError> {
        let context: ArchiveInputContext
        switch prepareArchiveContext(for: archiveURL, password: password) {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }
        if context.kind == .zip {
            if case .failure(let headerErr) = validateZipHeader(at: archiveURL) {
                return .failure(headerErr)
            }
        }
        if context.shouldUseRarValidationBackend {
            return validateSafeRarExtraction(
                of: archiveURL,
                to: destination,
                password: context.password,
                allowSymlinks: allowSymlinks
            )
        }
        let output = executeSync(tarListCommandSpec(for: archiveURL))
        return decodeTarValidationOutput(
            output,
            archiveURL: archiveURL,
            destination: destination,
            kind: context.kind,
            password: context.password,
            allowSymlinks: allowSymlinks
        )
    }

    /// 解压前异步严格（fail-closed）校验归档全部条目，使用 `AsyncProcessRunner` 避免阻塞主线程或协作线程池。
    public static func validateSafeExtractionAsync(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        allowSymlinks: Bool = true
    ) async -> Result<Void, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let contextResult = await BlockingIOExecutor.run {
            prepareArchiveContext(for: archiveURL, password: password)
        }
        let context: ArchiveInputContext
        switch contextResult {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }
        if context.kind == .zip {
            let headerResult = await BlockingIOExecutor.run {
                validateZipHeader(at: archiveURL)
            }
            if case .failure(let headerErr) = headerResult {
                return .failure(headerErr)
            }
        }
        if context.shouldUseRarValidationBackend {
            return await validateSafeRarExtractionAsync(
                of: archiveURL,
                to: destination,
                password: context.password,
                allowSymlinks: allowSymlinks
            )
        }
        let output = await executeAsync(tarListCommandSpec(for: archiveURL))
        let decoded = decodeTarValidationOutput(
            output,
            archiveURL: archiveURL,
            destination: destination,
            kind: context.kind,
            password: context.password,
            allowSymlinks: allowSymlinks,
            skipEncryptedZipCheck: true
        )
        if case .failure = decoded {
            return decoded
        }
        if context.kind == .zip && context.password == nil {
            let hasEncrypted = await BlockingIOExecutor.run {
                zipContainsEncryptedEntries(at: archiveURL)
            }
            if hasEncrypted {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
        }
        return .success(())
    }

    private static func decodeTarValidationOutput(
        _ output: ArchiveProcessOutput,
        archiveURL: URL,
        destination: URL,
        kind: ArchiveKind?,
        password: String?,
        allowSymlinks: Bool,
        skipEncryptedZipCheck: Bool = false
    ) -> Result<Void, FileOpError> {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard output.launchError == nil, output.terminationStatus == 0 else {
            let errDetail = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: errDetail,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: password != nil
            ) {
                return .failure(pwdErr)
            }
            let fallbackDetail = output.launchError?.localizedDescription ?? ""
            let detail = errDetail.isEmpty ? fallbackDetail : errDetail
            let msg = detail.isEmpty ? "拒绝解压：无法校验归档内容（tar 退出码 \(output.terminationStatus)）" : "拒绝解压：归档校验失败（\(detail)）"
            return .failure(FileOpError(message: msg))
        }

        let text = String(decoding: output.stdout, as: UTF8.self)
        let validationResult = parseAndValidateTarListing(text, destination: destination, allowSymlinks: allowSymlinks)
        if case .failure = validationResult {
            return validationResult
        }
        if !skipEncryptedZipCheck && kind == .zip && password == nil && zipContainsEncryptedEntries(at: archiveURL) {
            return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
        }
        return .success(())
    }

    private static func parseAndValidateTarListing(
        _ text: String,
        destination: URL,
        allowSymlinks: Bool = true
    ) -> Result<Void, FileOpError> {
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
                if !allowSymlinks {
                    return .failure(FileOpError(message: "拒绝解压：归档包含不允许的符号链接「\(rawEntry)」"))
                }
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

    public static func listEntries(
        in archiveURL: URL,
        password: String? = nil
    ) -> Result<[ArchiveEntry], FileOpError> {
        let context: ArchiveInputContext
        switch prepareArchiveContext(for: archiveURL, password: password) {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }
        if context.kind == .zip {
            return listZipEntries(in: archiveURL, password: context.password)
        }
        if context.shouldUseRarValidationBackend {
            return listRarEntries(in: archiveURL, password: context.password)
        }
        return listTarEntries(in: archiveURL, kind: context.kind, passwordProvided: context.password != nil)
    }

    public static func listEntriesAsync(
        in archiveURL: URL,
        password: String? = nil
    ) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let contextResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            prepareArchiveContext(for: archiveURL, password: password)
        }
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let context: ArchiveInputContext
        switch contextResult {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }
        if context.kind == .zip {
            return await listZipEntriesAsync(in: archiveURL, password: context.password)
        }
        if context.shouldUseRarValidationBackend {
            return await listRarEntriesAsync(in: archiveURL, password: context.password)
        }
        return await listTarEntriesAsync(in: archiveURL, kind: context.kind, passwordProvided: context.password != nil)
    }

    /// 统一全量解压调度器：覆盖全部 10 种受支持归档格式，严格执行 fail-closed Zip-Slip / 符号链接隔离校验与暂存原子移入。
    public static func extractAll(
        from archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        let context: ArchiveInputContext
        switch prepareArchiveContext(for: archiveURL, password: password) {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination, password: context.password) {
            return .failure(safetyErr)
        }

        let stagingDir: URL
        switch prepareExtractionStaging(destination: destination, destinationErrorAction: "创建解压目标目录") {
        case .success(let dir):
            stagingDir = dir
        case .failure(let err):
            return .failure(err)
        }
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let command: ArchiveCommandSpec
        switch buildFullExtractCommand(archiveURL: archiveURL, stagingDir: stagingDir, password: context.password) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        var output = executeSync(command, beforeRun: processHandler)
        if context.kind == .zip,
            let pwd = context.password,
            shouldFallbackToSevenZZForZipAES(output),
            let sevenZZPath = availableSevenZZTool()
        {
            clearDirectoryContents(stagingDir)
            let fallbackCommand = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: sevenZZPath),
                arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path],
                captureStdout: false,
                ptyPassword: .singlePrompt(pwd)
            )
            output = executeSync(fallbackCommand, beforeRun: processHandler)
        }
        if case .failure(let err) = decodeExtractAllOutput(
            output,
            archiveURL: archiveURL,
            kind: context.kind,
            passwordProvided: context.password != nil,
            mapLaunchErrorWithFileOpError: true
        ) {
            return .failure(err)
        }

        return finalizeExtraction(
            stagingDir: stagingDir,
            archiveURL: archiveURL,
            destination: destination,
            moveErrorAction: nil
        )
    }

    /// 校验归档文件完整性（不向磁盘写入解压内容）：支持 ZIP、RAR、7Z 及全部 TAR 变体。
    public static func testArchive(
        at archiveURL: URL,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        let context: ArchiveInputContext
        switch prepareArchiveContext(for: archiveURL, password: password) {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }

        guard let kind = context.kind else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "archive.test.unsupportedFormat",
                            defaultValue: "Unsupported archive format: %@"
                        ),
                        archiveURL.lastPathComponent
                    )
                )
            )
        }

        if kind == .zip && context.password == nil && zipContainsEncryptedEntries(at: archiveURL) {
            return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
        }

        let command: ArchiveCommandSpec
        switch buildTestArchiveCommand(archiveURL: archiveURL, password: context.password) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        var output = executeSync(command, beforeRun: processHandler)
        if kind == .zip,
            let pwd = context.password,
            shouldFallbackToSevenZZForZipAES(output),
            let sevenZZPath = availableSevenZZTool()
        {
            let fallbackCommand = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: sevenZZPath),
                arguments: ["t", archiveURL.path],
                captureStdout: false,
                ptyPassword: .singlePrompt(pwd)
            )
            output = executeSync(fallbackCommand, beforeRun: processHandler)
        }

        return decodeTestArchiveOutput(
            output,
            archiveURL: archiveURL,
            kind: kind,
            passwordProvided: context.password != nil
        )
    }

    /// 异步校验归档文件完整性，避免阻塞主线程并响应 Swift Task 取消。
    public static func testArchiveAsync(
        at archiveURL: URL,
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.test.cancelled",
                        defaultValue: "Archive integrity test was cancelled"
                    )
                )
            )
        }

        let contextResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            prepareArchiveContext(for: archiveURL, password: password)
        }
        let context: ArchiveInputContext
        switch contextResult {
        case .success(let ctx):
            context = ctx
        case .failure(let err):
            return .failure(err)
        }

        guard let kind = context.kind else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "archive.test.unsupportedFormat",
                            defaultValue: "Unsupported archive format: %@"
                        ),
                        archiveURL.lastPathComponent
                    )
                )
            )
        }

        if kind == .zip && context.password == nil {
            let encrypted = await BlockingIOExecutor.run(qos: .userInitiated) {
                zipContainsEncryptedEntries(at: archiveURL)
            }
            if encrypted {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
        }

        let command: ArchiveCommandSpec
        switch buildTestArchiveCommand(archiveURL: archiveURL, password: context.password) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        var output = await executeAsync(command)
        if kind == .zip,
            let pwd = context.password,
            shouldFallbackToSevenZZForZipAES(output),
            let sevenZZPath = availableSevenZZTool()
        {
            let fallbackCommand = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: sevenZZPath),
                arguments: ["t", archiveURL.path],
                captureStdout: false,
                ptyPassword: .singlePrompt(pwd)
            )
            output = await executeAsync(fallbackCommand)
        }

        return decodeTestArchiveOutput(
            output,
            archiveURL: archiveURL,
            kind: kind,
            passwordProvided: context.password != nil
        )
    }

    internal static func buildTestArchiveCommand(
        archiveURL: URL,
        password: String?,
        sevenZZPathOverride: String? = nil
    ) -> Result<ArchiveCommandSpec, FileOpError> {
        guard let kind = archiveKind(for: archiveURL) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "archive.test.unsupportedFormat",
                            defaultValue: "Unsupported archive format: %@"
                        ),
                        archiveURL.lastPathComponent
                    )
                )
            )
        }
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        switch kind {
        case .zip:
            if let nonEmptyPassword {
                return .success(verifyZipPasswordCommandSpec(nonEmptyPassword, for: archiveURL, sampleMember: nil))
            }
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                    arguments: ["-t", "-q", archiveURL.path],
                    captureStdout: false,
                    useNullStdin: true
                )
            )

        case .rar:
            guard let sevenZZPath = sevenZZPathOverride ?? availableSevenZZTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            var args = ["t"]
            if nonEmptyPassword == nil {
                args.append("-p-")
            }
            args.append(archiveURL.path)
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: sevenZZPath),
                    arguments: args,
                    captureStdout: false,
                    ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                )
            )

        case .sevenZ:
            if let sevenZZPath = sevenZZPathOverride ?? availableSevenZZTool() {
                var args = ["t"]
                if nonEmptyPassword == nil {
                    args.append("-p-")
                }
                args.append(archiveURL.path)
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: sevenZZPath),
                        arguments: args,
                        captureStdout: false,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    )
                )
            }
            if nonEmptyPassword != nil {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-tf", archiveURL.path],
                    captureStdout: false,
                    useNullStdin: true
                )
            )

        case .tar, .tgz, .tarGz, .tbz2, .tarBz2, .txz, .tarXz:
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-tf", archiveURL.path],
                    captureStdout: false,
                    useNullStdin: true
                )
            )
        }
    }

    private static func decodeTestArchiveOutput(
        _ output: ArchiveProcessOutput,
        archiveURL: URL,
        kind: ArchiveKind?,
        passwordProvided: Bool
    ) -> OpResult {
        if output.cancelled || output.terminationReason == .uncaughtSignal {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.test.cancelled",
                        defaultValue: "Archive integrity test was cancelled"
                    )
                )
            )
        }
        if let error = output.launchError {
            return .failure(FileOpError.from(error))
        }
        if output.terminationStatus != 0 {
            let err = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: err,
                stdout: String(decoding: output.stdout, as: UTF8.self),
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            let fallbackMsg = String(
                format: GotooL10n.text(
                    "archive.test.failedExit",
                    defaultValue: "Archive integrity test failed (exit %d)"
                ),
                output.terminationStatus
            )
            return .failure(FileOpError(message: err.isEmpty ? fallbackMsg : err))
        }
        return .success(())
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
        to destination: URL,
        password: String? = nil
    ) -> Result<Int, FileOpError> {
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let safePaths: [String]
        switch prepareExtractionPaths(paths, for: archiveURL) {
        case .success(let prepared):
            safePaths = prepared
        case .failure(let err):
            return .failure(err)
        }

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination, password: validPassword) {
            return .failure(safetyErr)
        }

        let stagingDir: URL
        switch prepareExtractionStaging(destination: destination) {
        case .success(let dir):
            stagingDir = dir
        case .failure(let err):
            return .failure(err)
        }
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let command: ArchiveCommandSpec
        switch buildExtractCommand(
            safePaths: safePaths,
            archiveURL: archiveURL,
            stagingDir: stagingDir,
            password: validPassword
        ) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        var output = executeSync(command)
        let kind = archiveKind(for: archiveURL)
        if kind == .zip,
            let pwd = validPassword,
            shouldFallbackToSevenZZForZipAES(output),
            let sevenZZPath = availableSevenZZTool()
        {
            clearDirectoryContents(stagingDir)
            let fallbackCommand = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: sevenZZPath),
                arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path, "--"] + safePaths,
                captureStdout: false,
                ptyPassword: .singlePrompt(pwd)
            )
            output = executeSync(fallbackCommand)
        }
        if case .failure(let err) = decodeExtractSelectedOutput(
            output,
            archiveURL: archiveURL,
            kind: kind,
            passwordProvided: validPassword != nil
        ) {
            return .failure(err)
        }

        return finalizeExtraction(
            stagingDir: stagingDir,
            archiveURL: archiveURL,
            destination: destination,
            extractedCount: safePaths.count
        )
    }

    public static func extractSelectedAsync(
        _ paths: [String],
        from archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) async -> Result<Int, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let safePaths: [String]
        switch prepareExtractionPaths(paths, for: archiveURL) {
        case .success(let prepared):
            safePaths = prepared
        case .failure(let err):
            return .failure(err)
        }

        if case .failure(let safetyErr) = await validateSafeExtractionAsync(of: archiveURL, to: destination, password: validPassword) {
            return .failure(safetyErr)
        }
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }

        let stagingResult: Result<URL, FileOpError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            prepareExtractionStaging(destination: destination)
        }
        let stagingDir: URL
        switch stagingResult {
        case .success(let dir):
            stagingDir = dir
        case .failure(let err):
            return .failure(err)
        }
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let command: ArchiveCommandSpec
        switch buildExtractCommand(
            safePaths: safePaths,
            archiveURL: archiveURL,
            stagingDir: stagingDir,
            password: validPassword
        ) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        var output = await executeAsync(command)
        let kind = archiveKind(for: archiveURL)
        if kind == .zip,
            let pwd = validPassword,
            shouldFallbackToSevenZZForZipAES(output),
            let sevenZZPath = availableSevenZZTool()
        {
            clearDirectoryContents(stagingDir)
            let fallbackCommand = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: sevenZZPath),
                arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path, "--"] + safePaths,
                captureStdout: false,
                ptyPassword: .singlePrompt(pwd)
            )
            output = await executeAsync(fallbackCommand)
        }
        if case .failure(let err) = decodeExtractSelectedOutput(
            output,
            archiveURL: archiveURL,
            kind: kind,
            passwordProvided: validPassword != nil
        ) {
            return .failure(err)
        }

        return await BlockingIOExecutor.run(qos: .userInitiated) {
            finalizeExtraction(
                stagingDir: stagingDir,
                archiveURL: archiveURL,
                destination: destination,
                extractedCount: safePaths.count
            )
        }
    }

    private static func leadingDashPathError(for kind: ArchiveKind?) -> FileOpError {
        switch kind {
        case .zip:
            return FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径")
        case .rar:
            return FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径")
        case .sevenZ:
            return FileOpError(message: "不支持以 '-' 开头的 7Z 条目路径")
        default:
            return FileOpError(message: "不支持以 '-' 开头的归档条目路径")
        }
    }

    private static func validateLeadingDashPaths(_ safePaths: [String], kind: ArchiveKind?) -> OpResult {
        guard safePaths.contains(where: { $0.hasPrefix("-") }) else {
            return .success(())
        }
        switch kind {
        case .zip, .rar, .sevenZ:
            return .failure(leadingDashPathError(for: kind))
        default:
            return .success(())
        }
    }

    private static func prepareExtractionPaths(
        _ paths: [String],
        for archiveURL: URL
    ) -> Result<[String], FileOpError> {
        let safePaths = paths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效归档条目"))
        }

        let kind = archiveKind(for: archiveURL)
        if case .failure(let err) = validateLeadingDashPaths(safePaths, kind: kind) {
            return .failure(err)
        }
        return .success(safePaths)
    }

    private static func prepareExtractionStaging(
        destination: URL,
        destinationErrorAction: String? = nil
    ) -> Result<URL, FileOpError> {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            if let destinationErrorAction {
                return .failure(FileOpError.from(error, action: destinationErrorAction))
            }
            return .failure(FileOpError.from(error))
        }
        do {
            return .success(try makeStagingDirectory(appropriateFor: destination))
        } catch {
            return .failure(FileOpError.from(error, action: "创建临时暂存目录"))
        }
    }

    private static func finalizeExtraction(
        stagingDir: URL,
        archiveURL: URL,
        destination: URL,
        moveErrorAction: String? = "移动已解压文件"
    ) -> OpResult {
        if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
            return .failure(containmentErr)
        }
        if case .failure(let quarantineErr) = FileQuarantine.propagate(from: archiveURL, to: stagingDir) {
            return .failure(quarantineErr)
        }
        do {
            try moveVerifiedContents(from: stagingDir, to: destination)
        } catch {
            if let moveErrorAction {
                return .failure(FileOpError.from(error, action: moveErrorAction))
            }
            return .failure(FileOpError.from(error))
        }
        return .success(())
    }

    private static func finalizeExtraction(
        stagingDir: URL,
        archiveURL: URL,
        destination: URL,
        extractedCount: Int
    ) -> Result<Int, FileOpError> {
        finalizeExtraction(stagingDir: stagingDir, archiveURL: archiveURL, destination: destination)
            .map { extractedCount }
    }

    private static func shouldFallbackToSevenZZForZipAES(_ output: ArchiveProcessOutput) -> Bool {
        guard !output.cancelled,
            output.launchError == nil,
            output.terminationReason != .uncaughtSignal,
            output.terminationStatus != 0
        else {
            return false
        }
        let combined = (String(decoding: output.stderr, as: UTF8.self) + "\n" + String(decoding: output.stdout, as: UTF8.self)).lowercased()
        return combined.contains("unsupported compression method 99")
            || combined.contains("compression method 99")
            || combined.contains("pk compat")
            || combined.contains("aes")
    }

    private static func clearDirectoryContents(_ directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    private static func decodeExtractAllOutput(
        _ output: ArchiveProcessOutput,
        archiveURL: URL,
        kind: ArchiveKind?,
        passwordProvided: Bool,
        mapLaunchErrorWithFileOpError: Bool
    ) -> OpResult {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if output.terminationReason == .uncaughtSignal {
            return .failure(FileOpError(message: "解压已取消"))
        }
        if let error = output.launchError {
            if mapLaunchErrorWithFileOpError {
                return .failure(FileOpError.from(error))
            }
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "解压失败" : msg))
        }
        if output.terminationStatus != 0 {
            let err = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: err,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: err.isEmpty ? "解压失败（退出码 \(output.terminationStatus)）" : err))
        }
        return .success(())
    }

    private static func decodeExtractSelectedOutput(
        _ output: ArchiveProcessOutput,
        archiveURL: URL,
        kind: ArchiveKind?,
        passwordProvided: Bool
    ) -> OpResult {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = output.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }
        if output.terminationStatus != 0 {
            let msg = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: msg,
                stdout: String(decoding: output.stdout, as: UTF8.self),
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: msg.isEmpty ? "提取归档条目失败" : msg))
        }
        return .success(())
    }

    internal static func buildFullExtractCommand(
        archiveURL: URL,
        stagingDir: URL,
        password: String?,
        rarToolOverride: ArchiveRarTool? = nil
    ) -> Result<ArchiveCommandSpec, FileOpError> {
        let kind = archiveKind(for: archiveURL)
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        switch kind {
        case .rar:
            guard let rarTool = rarToolOverride ?? availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-y"]
                if nonEmptyPassword == nil {
                    args.append("-p-")
                }
                args.append(contentsOf: ["-o\(stagingDir.path)", archiveURL.path])
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: args,
                        captureStdout: false,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    )
                )
            case .unar(_, let unarPath):
                var args = ["-f", "-D"]
                if nonEmptyPassword == nil {
                    args.append(contentsOf: ["-p", ""])
                }
                args.append(contentsOf: ["-o", stagingDir.path, archiveURL.standardizedFileURL.path])
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: args,
                        captureStdout: false,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    )
                )
            }

        case .zip:
            if let nonEmptyPassword {
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                        arguments: ["-o", "-q", "-d", stagingDir.path, archiveURL.path],
                        captureStdout: false,
                        ptyPassword: .singlePrompt(nonEmptyPassword)
                    )
                )
            }
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path],
                    captureStdout: false
                )
            )

        case .sevenZ:
            if let nonEmptyPassword, let tool = rarToolOverride ?? availableRarTool() {
                switch tool {
                case .sevenZZ(let path):
                    return .success(
                        ArchiveCommandSpec(
                            executableURL: URL(fileURLWithPath: path),
                            arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path],
                            captureStdout: false,
                            ptyPassword: .singlePrompt(nonEmptyPassword)
                        )
                    )
                case .unar(_, let unarPath):
                    return .success(
                        ArchiveCommandSpec(
                            executableURL: URL(fileURLWithPath: unarPath),
                            arguments: ["-f", "-D", "-o", stagingDir.path, archiveURL.standardizedFileURL.path],
                            captureStdout: false,
                            ptyPassword: .singlePrompt(nonEmptyPassword)
                        )
                    )
                }
            }
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path],
                    captureStdout: false
                )
            )

        case .tar, .tgz, .tarGz, .tbz2, .tarBz2, .txz, .tarXz, .none:
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path],
                    captureStdout: false
                )
            )
        }
    }

    internal static func buildExtractCommand(
        safePaths: [String],
        archiveURL: URL,
        stagingDir: URL,
        password: String?,
        rarToolOverride: ArchiveRarTool? = nil
    ) -> Result<ArchiveCommandSpec, FileOpError> {
        let kind = archiveKind(for: archiveURL)
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
        if kind == .rar {
            guard let rarTool = rarToolOverride ?? availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-y"]
                if nonEmptyPassword == nil {
                    args.append("-p-")
                }
                args.append(contentsOf: ["-o\(stagingDir.path)", archiveURL.path, "--"])
                args.append(contentsOf: safePaths)
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: args,
                        captureStdout: nonEmptyPassword == nil,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    )
                )
            case .unar(_, let unarPath):
                if safePaths.contains(where: { $0.hasPrefix("-") }) {
                    return .failure(leadingDashPathError(for: kind))
                }
                var args = ["-f", "-D"]
                if nonEmptyPassword == nil {
                    args.append(contentsOf: ["-p", ""])
                }
                args.append(contentsOf: ["-o", stagingDir.path, archiveURL.standardizedFileURL.path])
                args.append(contentsOf: safePaths)
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: args,
                        captureStdout: nonEmptyPassword == nil,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    )
                )
            }
        } else if kind == .zip {
            if let nonEmptyPassword {
                var args = ["-o", "-q", "-d", stagingDir.path, archiveURL.path]
                args.append(contentsOf: escapedPaths)
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                        arguments: args,
                        captureStdout: false,
                        ptyPassword: .singlePrompt(nonEmptyPassword)
                    )
                )
            }
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path, "--"] + escapedPaths
                )
            )
        } else if kind == .sevenZ, let nonEmptyPassword, let tool = rarToolOverride ?? availableRarTool() {
            switch tool {
            case .sevenZZ(let path):
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: ["x", "-y", "-o\(stagingDir.path)", archiveURL.path, "--"] + safePaths,
                        captureStdout: false,
                        ptyPassword: .singlePrompt(nonEmptyPassword)
                    )
                )
            case .unar(_, let unarPath):
                if safePaths.contains(where: { $0.hasPrefix("-") }) {
                    return .failure(leadingDashPathError(for: kind))
                }
                return .success(
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: ["-f", "-D", "-o", stagingDir.path, archiveURL.standardizedFileURL.path] + safePaths,
                        captureStdout: false,
                        ptyPassword: .singlePrompt(nonEmptyPassword)
                    )
                )
            }
        } else {
            return .success(
                ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path, "--"] + escapedPaths
                )
            )
        }
    }

    /// 安全提取单个归档成员并精确落盘至 `destinationURL`（用于 `NSFilePromiseProvider` 拖拽解压）。
    public static func extractMember(
        _ entryPath: String,
        from archiveURL: URL,
        toExactURL destinationURL: URL,
        password: String? = nil
    ) -> Result<URL, FileOpError> {
        guard let safePath = sanitizeRelativePath(entryPath) else {
            return .failure(FileOpError(message: "拒绝提取：无效的归档条目路径"))
        }
        if case .failure(let err) = validateLeadingDashPaths([safePath], kind: archiveKind(for: archiveURL)) {
            return .failure(err)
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

        if case .failure(let err) = extractSelected([safePath], from: archiveURL, to: tempRoot, password: password) {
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

    private static let modifiedDateParser = LockedArchiveModifiedDateParser()

    /// 将归档条目的修改时间文本解析为 `Date`（支持 `yyyy-MM-dd HH:mm`、`yyyy-MM-dd HH:mm:ss` 及 `bsdtar` 月日格式）。
    public static func parseModifiedDate(_ text: String) -> Date? {
        modifiedDateParser.parse(text, now: Date())
    }

    internal static func parseModifiedDate(_ text: String, now: Date) -> Date? {
        modifiedDateParser.parse(text, now: now)
    }

    private final class LockedArchiveModifiedDateParser: Sendable {
        private struct State {
            var cachedTimeZone: TimeZone
            var gregorianCalendar: Calendar
            let fullDateFormatters: [DateFormatter]
            let monthDayTimeFormatter: DateFormatter
        }

        private let state: OSAllocatedUnfairLock<State>

        init() {
            let tz = TimeZone.current
            let posixLocale = Locale(identifier: "en_US_POSIX")
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz

            func makeFormatter(_ format: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.locale = posixLocale
                formatter.timeZone = tz
                formatter.dateFormat = format
                return formatter
            }

            let initial = State(
                cachedTimeZone: tz,
                gregorianCalendar: cal,
                fullDateFormatters: [
                    makeFormatter("yyyy-MM-dd HH:mm:ss"),
                    makeFormatter("yyyy-MM-dd HH:mm"),
                    makeFormatter("MMM d yyyy"),
                ],
                monthDayTimeFormatter: makeFormatter("MMM d HH:mm")
            )
            self.state = OSAllocatedUnfairLock(uncheckedState: initial)
        }

        func parse(_ text: String, now: Date) -> Date? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "—" else { return nil }
            return state.withLockUnchecked { state in
                let currentTimeZone = TimeZone.current
                if state.cachedTimeZone != currentTimeZone {
                    state.cachedTimeZone = currentTimeZone
                    state.gregorianCalendar.timeZone = currentTimeZone
                    for formatter in state.fullDateFormatters {
                        formatter.timeZone = currentTimeZone
                    }
                    state.monthDayTimeFormatter.timeZone = currentTimeZone
                }

                for formatter in state.fullDateFormatters {
                    if let date = formatter.date(from: trimmed) {
                        return date
                    }
                }

                if let date = state.monthDayTimeFormatter.date(from: trimmed) {
                    var comps = state.gregorianCalendar.dateComponents([.month, .day, .hour, .minute], from: date)
                    comps.year = state.gregorianCalendar.component(.year, from: now)
                    if let adjusted = state.gregorianCalendar.date(from: comps) {
                        if adjusted > now.addingTimeInterval(86400 * 30),
                            let prevYear = state.gregorianCalendar.date(byAdding: .year, value: -1, to: adjusted)
                        {
                            return prevYear
                        }
                        return adjusted
                    }
                    return date
                }

                return nil
            }
        }
    }

    public static func previewData(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) -> Data? {
        switch previewDataResult(for: entryPath, in: archiveURL, maxBytes: maxBytes, password: password) {
        case .success(let data):
            return data
        case .failure:
            return nil
        }
    }

    internal enum PreviewPlan: Sendable {
        case stream(ArchiveCommandSpec, kind: ArchiveKind?, passwordProvided: Bool)
        case unarStaging(unarPath: String, safePath: String, kind: ArchiveKind?, password: String?)
    }

    internal static func preparePreviewPlan(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int,
        password: String?,
        rarToolOverride: ArchiveRarTool? = nil
    ) -> Result<PreviewPlan, FileOpError> {
        guard let safe = sanitizeRelativePath(entryPath), maxBytes > 0 else {
            return .failure(FileOpError(message: "无效的归档预览路径"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)
        if case .failure(let err) = validateLeadingDashPaths([safe], kind: kind) {
            return .failure(err)
        }

        if kind == .rar {
            guard let rarTool = rarToolOverride ?? availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-so", "-y"]
                if validPassword == nil {
                    args.append("-p-")
                }
                args.append(contentsOf: [archiveURL.path, "--", safe])
                let spec = ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: path),
                    arguments: args,
                    maxStdoutBytes: maxBytes,
                    ptyPassword: validPassword.map(ArchivePTYPassword.singlePrompt)
                )
                return .success(.stream(spec, kind: kind, passwordProvided: validPassword != nil))
            case .unar(_, let unarPath):
                return .success(.unarStaging(unarPath: unarPath, safePath: safe, kind: kind, password: validPassword))
            }
        }

        if kind == .zip {
            if case .failure(let headerErr) = validateZipHeader(at: archiveURL) {
                return .failure(headerErr)
            }
            if zipContainsEncryptedEntries(at: archiveURL) && validPassword == nil {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
            let args = ["-p", archiveURL.path, escapeArchiveMemberPattern(safe)]
            let spec = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: args,
                maxStdoutBytes: maxBytes,
                ptyPassword: validPassword.map(ArchivePTYPassword.singlePrompt)
            )
            return .success(.stream(spec, kind: kind, passwordProvided: validPassword != nil))
        }

        if kind == .sevenZ, let validPassword, let tool = rarToolOverride ?? availableRarTool() {
            switch tool {
            case .sevenZZ(let path):
                let spec = ArchiveCommandSpec(
                    executableURL: URL(fileURLWithPath: path),
                    arguments: ["x", "-so", "-y", archiveURL.path, "--", safe],
                    maxStdoutBytes: maxBytes,
                    ptyPassword: .singlePrompt(validPassword)
                )
                return .success(.stream(spec, kind: kind, passwordProvided: true))
            case .unar(_, let unarPath):
                return .success(.unarStaging(unarPath: unarPath, safePath: safe, kind: kind, password: validPassword))
            }
        }

        let spec = ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xOf", archiveURL.path, "--", escapeArchiveMemberPattern(safe)],
            maxStdoutBytes: maxBytes
        )
        return .success(.stream(spec, kind: kind, passwordProvided: validPassword != nil))
    }

    private static func decodePreviewOutput(
        _ output: ArchiveProcessOutput,
        archiveURL: URL,
        kind: ArchiveKind?,
        passwordProvided: Bool
    ) -> Result<Data, FileOpError> {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = output.launchError {
            return .failure(FileOpError.from(error))
        }
        if output.terminationStatus != 0 && (output.stdout.isEmpty || !output.truncatedStdout) {
            let errText = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: errText,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: errText.isEmpty ? "无法读取归档预览数据" : errText))
        }
        return .success(output.stdout)
    }

    public static func previewDataResult(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) -> Result<Data, FileOpError> {
        let plan: PreviewPlan
        switch preparePreviewPlan(for: entryPath, in: archiveURL, maxBytes: maxBytes, password: password) {
        case .success(let prepared):
            plan = prepared
        case .failure(let err):
            return .failure(err)
        }

        switch plan {
        case .stream(let spec, let kind, let passwordProvided):
            let output = executeSync(spec)
            return decodePreviewOutput(output, archiveURL: archiveURL, kind: kind, passwordProvided: passwordProvided)
        case .unarStaging(let unarPath, let safePath, let kind, let validPassword):
            return previewViaUnarStaging(
                unarPath: unarPath,
                safePath: safePath,
                archiveURL: archiveURL,
                maxBytes: maxBytes,
                password: validPassword,
                kind: kind
            )
        }
    }

    internal static func buildUnarPreviewStagingCommand(
        unarPath: String,
        safePath: String,
        archiveURL: URL,
        stagingDir: URL,
        password: String?
    ) -> ArchiveCommandSpec {
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        var args = ["-f", "-D"]
        if nonEmptyPassword == nil {
            args.append(contentsOf: ["-p", ""])
        }
        args.append(contentsOf: ["-o", stagingDir.path, archiveURL.standardizedFileURL.path, safePath])
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: unarPath),
            arguments: args,
            captureStdout: nonEmptyPassword == nil,
            ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
        )
    }

    private static func previewViaUnarStaging(
        unarPath: String,
        safePath: String,
        archiveURL: URL,
        maxBytes: Int,
        password: String?,
        kind: ArchiveKind?
    ) -> Result<Data, FileOpError> {
        if safePath.hasPrefix("-") {
            return .failure(leadingDashPathError(for: kind))
        }
        let fm = FileManager.default
        let stagingDir: URL
        do {
            stagingDir = try makeStagingDirectory(appropriateFor: fm.temporaryDirectory)
        } catch {
            return .failure(FileOpError.from(error, action: "创建临时预览目录"))
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let spec = buildUnarPreviewStagingCommand(
            unarPath: unarPath,
            safePath: safePath,
            archiveURL: archiveURL,
            stagingDir: stagingDir,
            password: password
        )
        let output = executeSync(spec)
        if output.terminationStatus != 0 {
            let errText = trimmedUTF8(output.stderr)
            let outText = trimmedUTF8(output.stdout)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: errText,
                stdout: outText,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: password != nil
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: errText.isEmpty ? "无法读取归档预览数据" : errText))
        }

        if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
            return .failure(containmentErr)
        }

        let targetURL = stagingDir.appendingPathComponent(safePath)
        guard let handle = try? FileHandle(forReadingFrom: targetURL) else {
            return .failure(FileOpError(message: "归档中未找到预览条目：\(safePath)"))
        }
        defer { try? handle.close() }
        do {
            let data = try handle.read(upToCount: maxBytes) ?? Data()
            return .success(data)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func previewDataResultAsync(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) async -> Result<Data, FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let planResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            preparePreviewPlan(for: entryPath, in: archiveURL, maxBytes: maxBytes, password: password)
        }
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let plan: PreviewPlan
        switch planResult {
        case .success(let prepared):
            plan = prepared
        case .failure(let err):
            return .failure(err)
        }

        switch plan {
        case .stream(let spec, let kind, let passwordProvided):
            let output = await executeAsync(spec)
            return decodePreviewOutput(output, archiveURL: archiveURL, kind: kind, passwordProvided: passwordProvided)
        case .unarStaging(let unarPath, let safePath, let kind, let validPassword):
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                previewViaUnarStaging(
                    unarPath: unarPath,
                    safePath: safePath,
                    archiveURL: archiveURL,
                    maxBytes: maxBytes,
                    password: validPassword,
                    kind: kind
                )
            }
        }
    }

    // MARK: - 可写 ZIP / 7z 原子编辑（同卷临时副本替换）

    internal static func resolveWritableArchiveTarget(
        _ archiveURL: URL,
        sevenZZPathOverride: String? = nil,
        useDefaultSevenZZLookup: Bool = true
    ) -> Result<(kind: ArchiveKind, sevenZZPath: String?), FileOpError> {
        let resolvedSevenZZ = sevenZZPathOverride ?? (useDefaultSevenZZLookup ? availableSevenZZTool() : nil)
        guard let kind = archiveKind(for: archiveURL) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.readOnlyFormat",
                        defaultValue: "This archive format is read-only and cannot be modified"
                    )
                )
            )
        }
        switch kind {
        case .zip:
            return .success((.zip, resolvedSevenZZ))
        case .sevenZ:
            guard let sevenZZ = resolvedSevenZZ, !sevenZZ.isEmpty else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "archive.write.error.sevenZZMissing",
                            defaultValue: "Modifying .7z archives requires 7zz (install with: brew install 7zip)"
                        )
                    )
                )
            }
            return .success((.sevenZ, sevenZZ))
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.readOnlyFormat",
                        defaultValue: "This archive format is read-only and cannot be modified"
                    )
                )
            )
        }
    }

    internal static func validateArchiveEntryComponentName(_ rawName: String) -> Result<String, FileOpError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.emptyEntryName",
                        defaultValue: "Entry name cannot be empty"
                    )
                )
            )
        }
        guard
            trimmed != ".",
            trimmed != "..",
            !trimmed.contains("/"),
            !trimmed.contains("\\"),
            !trimmed.contains("\0"),
            !trimmed.hasPrefix("~")
        else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.invalidEntryName",
                        defaultValue: "Entry name contains invalid path characters"
                    )
                )
            )
        }
        guard !trimmed.hasPrefix("-") else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.leadingDashName",
                        defaultValue: "Archive entry names starting with '-' are not supported"
                    )
                )
            )
        }
        return .success(trimmed)
    }

    /// 向 `.zip` 或 `.7z` 归档原子添加本地文件或目录（可选目标内部子目录）。
    public static func addEntries(
        _ localURLs: [URL],
        toZipArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) -> OpResult {
        addEntries(localURLs, toArchive: archiveURL, inInternalDirectory: internalDir, password: password)
    }

    /// 向可写归档（`.zip` 或可用 `7zz` 的 `.7z`）原子添加本地文件或目录。
    public static func addEntries(
        _ localURLs: [URL],
        toArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) -> OpResult {
        addEntriesInternal(
            localURLs,
            toArchive: archiveURL,
            inInternalDirectory: internalDir,
            password: password
        )
    }

    internal static func addEntriesInternal(
        _ localURLs: [URL],
        toArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil,
        sevenZZPathOverride: String? = nil,
        useDefaultSevenZZLookup: Bool = true
    ) -> OpResult {
        let stdArchive = archiveURL.standardizedFileURL
        let target: (kind: ArchiveKind, sevenZZPath: String?)
        switch resolveWritableArchiveTarget(
            stdArchive,
            sevenZZPathOverride: sevenZZPathOverride,
            useDefaultSevenZZLookup: useDefaultSevenZZLookup
        ) {
        case .success(let resolved):
            target = resolved
        case .failure(let err):
            return .failure(err)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: stdArchive.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(stdArchive.lastPathComponent)"))
        }

        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let cleanInternalDir: String
        let trimmedDir = internalDir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmedDir.isEmpty {
            cleanInternalDir = ""
        } else if let safe = sanitizeRelativePath(trimmedDir) {
            if case .failure(let dashErr) = validateLeadingDashPaths([safe], kind: target.kind) {
                return .failure(dashErr)
            }
            cleanInternalDir = safe
        } else {
            return .failure(FileOpError(message: "拒绝修改：无效的归档内部目标路径"))
        }

        let fileURLs = localURLs.map(\.standardizedFileURL).filter(\.isFileURL)
        guard !fileURLs.isEmpty else {
            return .failure(FileOpError(message: "未提供有效的本地文件"))
        }
        for url in fileURLs {
            guard fm.fileExists(atPath: url.path) else {
                return .failure(FileOpError(message: "找不到源文件：\(url.lastPathComponent)"))
            }
            if FileService.isSelfOrDescendant(source: url, destination: stdArchive) {
                return .failure(FileOpError(message: "不能将归档本身或其父目录添加到归档中"))
            }
        }

        let workDir: URL
        do {
            workDir = try makeStagingDirectory(appropriateFor: stdArchive)
        } catch {
            return .failure(FileOpError.from(error, action: "创建同卷临时工作目录"))
        }
        defer { try? fm.removeItem(at: workDir) }

        let tempArchiveURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        let payloadRoot = workDir.appendingPathComponent("payload", isDirectory: true)
        let targetParent = cleanInternalDir.isEmpty ? payloadRoot : payloadRoot.appendingPathComponent(cleanInternalDir, isDirectory: true)

        var relativeTargets: [String] = []
        do {
            try fm.copyItem(at: stdArchive, to: tempArchiveURL)
            try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
            var usedLowercaseNames: Set<String> = []
            for srcURL in fileURLs {
                let stagedName = FileService.deterministicUniqueStagedName(
                    for: srcURL.lastPathComponent,
                    usedLowercaseNames: &usedLowercaseNames
                )
                let relPath = cleanInternalDir.isEmpty ? stagedName : "\(cleanInternalDir)/\(stagedName)"
                guard let safeRel = sanitizeRelativePath(relPath) else {
                    return .failure(FileOpError(message: "拒绝修改：无效的归档内部目标路径"))
                }
                if case .failure(let dashErr) = validateLeadingDashPaths([safeRel], kind: target.kind) {
                    return .failure(dashErr)
                }
                let dstURL = targetParent.appendingPathComponent(stagedName)
                try fm.copyItem(at: srcURL, to: dstURL)
                relativeTargets.append(safeRel)
            }
        } catch {
            return .failure(FileOpError.from(error, action: "准备归档临时更新副本"))
        }

        let spec: ArchiveCommandSpec
        switch target.kind {
        case .zip:
            spec = buildAddEntriesCommandSpec(
                tempZipURL: tempArchiveURL,
                payloadRoot: payloadRoot,
                relativeTargets: relativeTargets,
                password: validPassword
            )
        case .sevenZ:
            guard let sevenZZPath = target.sevenZZPath else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "archive.write.error.sevenZZMissing",
                            defaultValue: "Modifying .7z archives requires 7zz (install with: brew install 7zip)"
                        )
                    )
                )
            }
            spec = buildSevenZZAddEntriesCommandSpec(
                sevenZZPath: sevenZZPath,
                tempArchiveURL: tempArchiveURL,
                payloadRoot: payloadRoot,
                relativeTargets: relativeTargets,
                password: validPassword
            )
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.readOnlyFormat",
                        defaultValue: "This archive format is read-only and cannot be modified"
                    )
                )
            )
        }

        let output = executeSync(spec)
        if output.terminationStatus != 0 {
            let rawErr = trimmedUTF8(output.stderr)
            let rawOut = trimmedUTF8(output.stdout)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: rawErr,
                stdout: rawOut,
                kind: target.kind,
                archiveName: stdArchive.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            let errText = validPassword != nil ? FileService.sanitizeZipPTYErrorOutput(rawErr) : rawErr
            return .failure(
                FileOpError(
                    message: errText.isEmpty
                        ? GotooL10n.format(
                            "archive.write.error.addFailedFormat",
                            defaultValue: "Failed to add entries to archive (exit code %lld)",
                            Int64(output.terminationStatus)
                        )
                        : errText
                )
            )
        }

        let verifyDir = workDir.appendingPathComponent("verify", isDirectory: true)
        if case .failure(let safetyErr) = validateSafeExtraction(of: tempArchiveURL, to: verifyDir, password: validPassword) {
            return .failure(safetyErr)
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempArchiveURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "原子替换归档"))
        }
    }

    public static func addEntriesAsync(
        _ localURLs: [URL],
        toZipArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) async -> OpResult {
        await addEntriesAsync(localURLs, toArchive: archiveURL, inInternalDirectory: internalDir, password: password)
    }

    public static func addEntriesAsync(
        _ localURLs: [URL],
        toArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            addEntries(localURLs, toArchive: archiveURL, inInternalDirectory: internalDir, password: password)
        }
    }

    /// 从 `.zip` 或 `.7z` 归档原子删除指定内部条目（支持文件与目录递归删除）。
    public static func deleteEntries(
        _ internalPaths: [String],
        fromZipArchive archiveURL: URL,
        password: String? = nil
    ) -> OpResult {
        deleteEntries(internalPaths, fromArchive: archiveURL, password: password)
    }

    /// 从可写归档（`.zip` 或可用 `7zz` 的 `.7z`）原子删除指定内部条目。
    public static func deleteEntries(
        _ internalPaths: [String],
        fromArchive archiveURL: URL,
        password: String? = nil
    ) -> OpResult {
        deleteEntriesInternal(internalPaths, fromArchive: archiveURL, password: password)
    }

    internal static func deleteEntriesInternal(
        _ internalPaths: [String],
        fromArchive archiveURL: URL,
        password: String? = nil,
        sevenZZPathOverride: String? = nil,
        useDefaultSevenZZLookup: Bool = true
    ) -> OpResult {
        let stdArchive = archiveURL.standardizedFileURL
        let target: (kind: ArchiveKind, sevenZZPath: String?)
        switch resolveWritableArchiveTarget(
            stdArchive,
            sevenZZPathOverride: sevenZZPathOverride,
            useDefaultSevenZZLookup: useDefaultSevenZZLookup
        ) {
        case .success(let resolved):
            target = resolved
        case .failure(let err):
            return .failure(err)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: stdArchive.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(stdArchive.lastPathComponent)"))
        }

        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let safePaths = internalPaths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效的待删除归档条目"))
        }
        if case .failure(let dashErr) = validateLeadingDashPaths(safePaths, kind: target.kind) {
            return .failure(dashErr)
        }

        // 结合归档列表展开目录条目，避免仅删目录占位项而遗留子文件
        let existingEntries: [ArchiveEntry]
        switch listEntries(in: stdArchive, password: validPassword) {
        case .success(let listed):
            existingEntries = listed
        case .failure(let err):
            return .failure(err)
        }

        let deleteSpecs = expandedDeleteSpecs(for: safePaths, in: existingEntries, kind: target.kind)
        guard !deleteSpecs.isEmpty else {
            return .failure(FileOpError(message: "未找到可删除的归档条目"))
        }

        let workDir: URL
        do {
            workDir = try makeStagingDirectory(appropriateFor: stdArchive)
        } catch {
            return .failure(FileOpError.from(error, action: "创建同卷临时工作目录"))
        }
        defer { try? fm.removeItem(at: workDir) }

        let tempArchiveURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        do {
            try fm.copyItem(at: stdArchive, to: tempArchiveURL)
        } catch {
            return .failure(FileOpError.from(error, action: "创建归档临时删除副本"))
        }

        let spec: ArchiveCommandSpec
        switch target.kind {
        case .zip:
            spec = ArchiveCommandSpec(
                executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
                arguments: ["-d", "-q", tempArchiveURL.path, "--"] + deleteSpecs
            )
        case .sevenZ:
            guard let sevenZZPath = target.sevenZZPath else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "archive.write.error.sevenZZMissing",
                            defaultValue: "Modifying .7z archives requires 7zz (install with: brew install 7zip)"
                        )
                    )
                )
            }
            spec = buildSevenZZDeleteEntriesCommandSpec(
                sevenZZPath: sevenZZPath,
                tempArchiveURL: tempArchiveURL,
                memberPaths: deleteSpecs,
                password: validPassword
            )
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.readOnlyFormat",
                        defaultValue: "This archive format is read-only and cannot be modified"
                    )
                )
            )
        }

        let output = executeSync(spec)
        if output.terminationStatus != 0 {
            let rawErr = trimmedUTF8(output.stderr)
            let rawOut = trimmedUTF8(output.stdout)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: rawErr,
                stdout: rawOut,
                kind: target.kind,
                archiveName: stdArchive.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            let errText = validPassword != nil ? FileService.sanitizeZipPTYErrorOutput(rawErr) : rawErr
            return .failure(
                FileOpError(
                    message: errText.isEmpty
                        ? GotooL10n.format(
                            "archive.write.error.deleteFailedFormat",
                            defaultValue: "Failed to delete entries from archive (exit code %lld)",
                            Int64(output.terminationStatus)
                        )
                        : errText
                )
            )
        }

        let verifyDir = workDir.appendingPathComponent("verify", isDirectory: true)
        if case .failure(let safetyErr) = validateSafeExtraction(of: tempArchiveURL, to: verifyDir, password: validPassword) {
            return .failure(safetyErr)
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempArchiveURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "原子替换归档"))
        }
    }

    private static func expandedDeleteSpecs(
        for safePaths: [String],
        in existingEntries: [ArchiveEntry],
        kind: ArchiveKind
    ) -> [String] {
        var deleteSpecs: [String] = []
        var seenSpecs: Set<String> = []
        let entryByPath = Dictionary(existingEntries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for path in safePaths {
            let prefix = path + "/"
            let descendants = existingEntries.filter { $0.path.hasPrefix(prefix) }
            if entryByPath[path]?.isDirectory == true || !descendants.isEmpty {
                for child in descendants {
                    let raw = kind == .zip ? (child.isDirectory ? "\(child.path)/" : child.path) : child.path
                    let formatted = kind == .zip ? escapeArchiveMemberPattern(raw) : raw
                    if seenSpecs.insert(formatted).inserted {
                        deleteSpecs.append(formatted)
                    }
                }
                let dirRaw = kind == .zip ? "\(path)/" : path
                let dirSpec = kind == .zip ? escapeArchiveMemberPattern(dirRaw) : dirRaw
                if seenSpecs.insert(dirSpec).inserted {
                    deleteSpecs.append(dirSpec)
                }
            } else {
                let fileSpec = kind == .zip ? escapeArchiveMemberPattern(path) : path
                if seenSpecs.insert(fileSpec).inserted {
                    deleteSpecs.append(fileSpec)
                }
            }
        }
        return deleteSpecs
    }

    public static func deleteEntriesAsync(
        _ internalPaths: [String],
        fromZipArchive archiveURL: URL,
        password: String? = nil
    ) async -> OpResult {
        await deleteEntriesAsync(internalPaths, fromArchive: archiveURL, password: password)
    }

    public static func deleteEntriesAsync(
        _ internalPaths: [String],
        fromArchive archiveURL: URL,
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            deleteEntries(internalPaths, fromArchive: archiveURL, password: password)
        }
    }

    /// 在可写归档（`.zip` 或 `.7z`）内原子创建新文件夹，返回创建后的归档内部路径。
    public static func createDirectory(
        named folderName: String,
        inArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) -> Result<String, FileOpError> {
        createDirectoryInternal(
            named: folderName,
            inArchive: archiveURL,
            inInternalDirectory: internalDir,
            password: password
        )
    }

    internal static func createDirectoryInternal(
        named folderName: String,
        inArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil,
        sevenZZPathOverride: String? = nil,
        useDefaultSevenZZLookup: Bool = true
    ) -> Result<String, FileOpError> {
        let stdArchive = archiveURL.standardizedFileURL
        let target: (kind: ArchiveKind, sevenZZPath: String?)
        switch resolveWritableArchiveTarget(
            stdArchive,
            sevenZZPathOverride: sevenZZPathOverride,
            useDefaultSevenZZLookup: useDefaultSevenZZLookup
        ) {
        case .success(let resolved):
            target = resolved
        case .failure(let err):
            return .failure(err)
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: stdArchive.path) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.format(
                        "archive.load.error.notFoundFormat",
                        defaultValue: "Archive not found: %@",
                        stdArchive.lastPathComponent
                    )
                )
            )
        }

        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let cleanFolderName: String
        switch validateArchiveEntryComponentName(folderName) {
        case .success(let name): cleanFolderName = name
        case .failure(let err): return .failure(err)
        }

        let cleanInternalDir: String
        let trimmedDir = internalDir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmedDir.isEmpty {
            cleanInternalDir = ""
        } else if let safe = sanitizeRelativePath(trimmedDir) {
            if case .failure(let dashErr) = validateLeadingDashPaths([safe], kind: target.kind) {
                return .failure(dashErr)
            }
            cleanInternalDir = safe
        } else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.invalidInternalPath",
                        defaultValue: "Modification rejected: invalid internal archive path"
                    )
                )
            )
        }

        let rawRelPath = cleanInternalDir.isEmpty ? cleanFolderName : "\(cleanInternalDir)/\(cleanFolderName)"
        guard let fullRelPath = sanitizeRelativePath(rawRelPath) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.invalidInternalPath",
                        defaultValue: "Modification rejected: invalid internal archive path"
                    )
                )
            )
        }
        if case .failure(let dashErr) = validateLeadingDashPaths([fullRelPath], kind: target.kind) {
            return .failure(dashErr)
        }

        let existingEntries: [ArchiveEntry]
        switch listEntries(in: stdArchive, password: validPassword) {
        case .success(let listed):
            existingEntries = listed
        case .failure(let err):
            return .failure(err)
        }
        let targetPrefix = fullRelPath + "/"
        if existingEntries.contains(where: { $0.path == fullRelPath || $0.path.hasPrefix(targetPrefix) }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.format(
                        "archive.write.error.entryAlreadyExists",
                        defaultValue: "An entry named \"%@\" already exists in the archive",
                        cleanFolderName
                    )
                )
            )
        }

        let workDir: URL
        do {
            workDir = try makeStagingDirectory(appropriateFor: stdArchive)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.createStaging", defaultValue: "Create staging directory")
                )
            )
        }
        defer { try? fm.removeItem(at: workDir) }

        let tempArchiveURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        let payloadRoot = workDir.appendingPathComponent("payload", isDirectory: true)
        let stagedDirURL = payloadRoot.appendingPathComponent(fullRelPath, isDirectory: true)

        do {
            try fm.copyItem(at: stdArchive, to: tempArchiveURL)
            try fm.createDirectory(at: stagedDirURL, withIntermediateDirectories: true)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.prepareStagingCopy", defaultValue: "Prepare staging archive copy")
                )
            )
        }

        let spec: ArchiveCommandSpec
        switch target.kind {
        case .zip:
            spec = buildAddEntriesCommandSpec(
                tempZipURL: tempArchiveURL,
                payloadRoot: payloadRoot,
                relativeTargets: [fullRelPath],
                password: validPassword
            )
        case .sevenZ:
            guard let sevenZZPath = target.sevenZZPath else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "archive.write.error.sevenZZMissing",
                            defaultValue: "Modifying .7z archives requires 7zz (install with: brew install 7zip)"
                        )
                    )
                )
            }
            spec = buildSevenZZAddEntriesCommandSpec(
                sevenZZPath: sevenZZPath,
                tempArchiveURL: tempArchiveURL,
                payloadRoot: payloadRoot,
                relativeTargets: [fullRelPath],
                password: validPassword
            )
        default:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.readOnlyFormat",
                        defaultValue: "This archive format is read-only and cannot be modified"
                    )
                )
            )
        }

        let output = executeSync(spec)
        if output.terminationStatus != 0 {
            let rawErr = trimmedUTF8(output.stderr)
            let rawOut = trimmedUTF8(output.stdout)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: rawErr,
                stdout: rawOut,
                kind: target.kind,
                archiveName: stdArchive.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            let errText = validPassword != nil ? FileService.sanitizeZipPTYErrorOutput(rawErr) : rawErr
            return .failure(
                FileOpError(
                    message: errText.isEmpty
                        ? GotooL10n.format(
                            "archive.write.error.createFolderFailedFormat",
                            defaultValue: "Failed to create folder in archive (exit code %lld)",
                            Int64(output.terminationStatus)
                        )
                        : errText
                )
            )
        }

        let verifyDir = workDir.appendingPathComponent("verify", isDirectory: true)
        if case .failure(let safetyErr) = validateSafeExtraction(of: tempArchiveURL, to: verifyDir, password: validPassword) {
            return .failure(safetyErr)
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempArchiveURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(fullRelPath)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.replaceArchive", defaultValue: "Replace archive atomically")
                )
            )
        }
    }

    public static func createDirectoryAsync(
        named folderName: String,
        inArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) async -> Result<String, FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            createDirectory(named: folderName, inArchive: archiveURL, inInternalDirectory: internalDir, password: password)
        }
    }

    /// 在可写归档（`.zip` 或 `.7z`）内原子重命名指定条目（支持文件与目录），返回重命名后的归档内部路径。
    public static func renameEntry(
        at oldInternalPath: String,
        to newName: String,
        inArchive archiveURL: URL,
        password: String? = nil
    ) -> Result<String, FileOpError> {
        renameEntryInternal(at: oldInternalPath, to: newName, inArchive: archiveURL, password: password)
    }

    internal static func renameEntryInternal(
        at oldInternalPath: String,
        to newName: String,
        inArchive archiveURL: URL,
        password: String? = nil,
        sevenZZPathOverride: String? = nil,
        useDefaultSevenZZLookup: Bool = true
    ) -> Result<String, FileOpError> {
        let stdArchive = archiveURL.standardizedFileURL
        let target: (kind: ArchiveKind, sevenZZPath: String?)
        switch resolveWritableArchiveTarget(
            stdArchive,
            sevenZZPathOverride: sevenZZPathOverride,
            useDefaultSevenZZLookup: useDefaultSevenZZLookup
        ) {
        case .success(let resolved):
            target = resolved
        case .failure(let err):
            return .failure(err)
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: stdArchive.path) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.format(
                        "archive.load.error.notFoundFormat",
                        defaultValue: "Archive not found: %@",
                        stdArchive.lastPathComponent
                    )
                )
            )
        }

        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        guard let safeOldPath = sanitizeRelativePath(oldInternalPath) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.invalidInternalPath",
                        defaultValue: "Modification rejected: invalid internal archive path"
                    )
                )
            )
        }
        if case .failure(let dashErr) = validateLeadingDashPaths([safeOldPath], kind: target.kind) {
            return .failure(dashErr)
        }

        let cleanNewName: String
        switch validateArchiveEntryComponentName(newName) {
        case .success(let name): cleanNewName = name
        case .failure(let err): return .failure(err)
        }

        let rawParent = (safeOldPath as NSString).deletingLastPathComponent
        let parentDir = rawParent == "." ? "" : rawParent
        let rawNewPath = parentDir.isEmpty ? cleanNewName : "\(parentDir)/\(cleanNewName)"
        guard let safeNewPath = sanitizeRelativePath(rawNewPath) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.invalidInternalPath",
                        defaultValue: "Modification rejected: invalid internal archive path"
                    )
                )
            )
        }
        if case .failure(let dashErr) = validateLeadingDashPaths([safeNewPath], kind: target.kind) {
            return .failure(dashErr)
        }
        if safeNewPath == safeOldPath {
            return .success(safeNewPath)
        }

        let existingEntries: [ArchiveEntry]
        switch listEntries(in: stdArchive, password: validPassword) {
        case .success(let listed):
            existingEntries = listed
        case .failure(let err):
            return .failure(err)
        }

        let oldPrefix = safeOldPath + "/"
        let matchingExact = existingEntries.first(where: { $0.path == safeOldPath })
        let descendants = existingEntries.filter { $0.path.hasPrefix(oldPrefix) }
        guard matchingExact != nil || !descendants.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.format(
                        "archive.write.error.entryNotFound",
                        defaultValue: "Archive entry not found: %@",
                        safeOldPath
                    )
                )
            )
        }

        let newPrefix = safeNewPath + "/"
        if existingEntries.contains(where: { $0.path == safeNewPath || $0.path.hasPrefix(newPrefix) }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.format(
                        "archive.write.error.entryAlreadyExists",
                        defaultValue: "An entry named \"%@\" already exists in the archive",
                        cleanNewName
                    )
                )
            )
        }

        let workDir: URL
        do {
            workDir = try makeStagingDirectory(appropriateFor: stdArchive)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.createStaging", defaultValue: "Create staging directory")
                )
            )
        }
        defer { try? fm.removeItem(at: workDir) }

        let tempArchiveURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        do {
            try fm.copyItem(at: stdArchive, to: tempArchiveURL)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.prepareStagingCopy", defaultValue: "Prepare staging archive copy")
                )
            )
        }

        if let sevenZZPath = target.sevenZZPath, !sevenZZPath.isEmpty {
            let renamePairs = buildRenamePairs(
                safeOldPath: safeOldPath,
                safeNewPath: safeNewPath,
                matchingExact: matchingExact,
                descendants: descendants
            )
            let spec = buildSevenZZRenameCommandSpec(
                sevenZZPath: sevenZZPath,
                tempArchiveURL: tempArchiveURL,
                renamePairs: renamePairs,
                password: validPassword
            )
            let output = executeSync(spec)
            if output.terminationStatus != 0 {
                let rawErr = trimmedUTF8(output.stderr)
                let rawOut = trimmedUTF8(output.stdout)
                if let pwdErr = classifyArchivePasswordError(
                    status: output.terminationStatus,
                    stderr: rawErr,
                    stdout: rawOut,
                    kind: target.kind,
                    archiveName: stdArchive.lastPathComponent,
                    passwordProvided: validPassword != nil
                ) {
                    return .failure(pwdErr)
                }
                let errText = validPassword != nil ? FileService.sanitizeZipPTYErrorOutput(rawErr) : rawErr
                return .failure(
                    FileOpError(
                        message: errText.isEmpty
                            ? GotooL10n.format(
                                "archive.write.error.renameFailedFormat",
                                defaultValue: "Failed to rename archive entry (exit code %lld)",
                                Int64(output.terminationStatus)
                            )
                            : errText
                    )
                )
            }
        } else if target.kind == .zip {
            if case .failure(let fallbackErr) = renameZipEntryViaExtractAddDelete(
                tempZipURL: tempArchiveURL,
                workDir: workDir,
                safeOldPath: safeOldPath,
                safeNewPath: safeNewPath,
                matchingExact: matchingExact,
                descendants: descendants,
                existingEntries: existingEntries,
                password: validPassword
            ) {
                return .failure(fallbackErr)
            }
        } else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "archive.write.error.sevenZZMissing",
                        defaultValue: "Modifying .7z archives requires 7zz (install with: brew install 7zip)"
                    )
                )
            )
        }

        let verifyDir = workDir.appendingPathComponent("verify", isDirectory: true)
        if case .failure(let safetyErr) = validateSafeExtraction(of: tempArchiveURL, to: verifyDir, password: validPassword) {
            return .failure(safetyErr)
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempArchiveURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(safeNewPath)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.replaceArchive", defaultValue: "Replace archive atomically")
                )
            )
        }
    }

    private static func buildRenamePairs(
        safeOldPath: String,
        safeNewPath: String,
        matchingExact: ArchiveEntry?,
        descendants: [ArchiveEntry]
    ) -> [(oldPath: String, newPath: String)] {
        let oldPrefix = safeOldPath + "/"
        var pairs: [(oldPath: String, newPath: String)] = []
        // Order deepest descendants first so both exact-match and prefix-match 7zz rn work cleanly.
        let sortedDescendants = descendants.sorted { lhs, rhs in
            let lhsDepth = lhs.path.split(separator: "/").count
            let rhsDepth = rhs.path.split(separator: "/").count
            if lhsDepth != rhsDepth { return lhsDepth > rhsDepth }
            if lhs.isDirectory != rhs.isDirectory { return !lhs.isDirectory }
            return lhs.path > rhs.path
        }
        for child in sortedDescendants {
            let suffix = String(child.path.dropFirst(oldPrefix.count))
            pairs.append((oldPath: child.path, newPath: "\(safeNewPath)/\(suffix)"))
        }
        if matchingExact != nil {
            pairs.append((oldPath: safeOldPath, newPath: safeNewPath))
        }
        return pairs
    }

    private static func renameZipEntryViaExtractAddDelete(
        tempZipURL: URL,
        workDir: URL,
        safeOldPath: String,
        safeNewPath: String,
        matchingExact: ArchiveEntry?,
        descendants: [ArchiveEntry],
        existingEntries: [ArchiveEntry],
        password: String?
    ) -> OpResult {
        let fm = FileManager.default
        let extractDir = workDir.appendingPathComponent("rename-extract", isDirectory: true)
        let payloadRoot = workDir.appendingPathComponent("rename-payload", isDirectory: true)
        let targetDstURL = payloadRoot.appendingPathComponent(safeNewPath)

        do {
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: targetDstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("archive.write.action.prepareStagingCopy", defaultValue: "Prepare staging archive copy")
                )
            )
        }

        let isDirectory = (matchingExact?.isDirectory == true) || !descendants.isEmpty
        let fileDescendants = descendants.filter { !$0.isDirectory }.map(\.path)
        let extractPaths: [String]
        if isDirectory {
            extractPaths = fileDescendants
        } else {
            extractPaths = [safeOldPath]
        }

        if !extractPaths.isEmpty {
            if case .failure(let extractErr) = extractSelected(extractPaths, from: tempZipURL, to: extractDir, password: password) {
                return .failure(extractErr)
            }
            let extractedSrcURL = extractDir.appendingPathComponent(safeOldPath)
            guard fm.fileExists(atPath: extractedSrcURL.path) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.format(
                            "archive.write.error.entryNotFound",
                            defaultValue: "Archive entry not found: %@",
                            safeOldPath
                        )
                    )
                )
            }
            do {
                try fm.moveItem(at: extractedSrcURL, to: targetDstURL)
            } catch {
                return .failure(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("archive.write.action.prepareStagingCopy", defaultValue: "Prepare staging archive copy")
                    )
                )
            }
        } else if isDirectory {
            do {
                try fm.createDirectory(at: targetDstURL, withIntermediateDirectories: true)
            } catch {
                return .failure(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("archive.write.action.prepareStagingCopy", defaultValue: "Prepare staging archive copy")
                    )
                )
            }
        }

        let addSpec = buildAddEntriesCommandSpec(
            tempZipURL: tempZipURL,
            payloadRoot: payloadRoot,
            relativeTargets: [safeNewPath],
            password: password
        )
        let addOutput = executeSync(addSpec)
        if addOutput.terminationStatus != 0 {
            let rawErr = trimmedUTF8(addOutput.stderr)
            let errText = password != nil ? FileService.sanitizeZipPTYErrorOutput(rawErr) : rawErr
            return .failure(
                FileOpError(
                    message: errText.isEmpty
                        ? GotooL10n.format(
                            "archive.write.error.renameFailedFormat",
                            defaultValue: "Failed to rename archive entry (exit code %lld)",
                            Int64(addOutput.terminationStatus)
                        )
                        : errText
                )
            )
        }

        let deleteSpecs = expandedDeleteSpecs(for: [safeOldPath], in: existingEntries, kind: .zip)
        let delSpec = ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-d", "-q", tempZipURL.path, "--"] + deleteSpecs
        )
        let delOutput = executeSync(delSpec)
        if delOutput.terminationStatus != 0 {
            let errText = trimmedUTF8(delOutput.stderr)
            return .failure(
                FileOpError(
                    message: errText.isEmpty
                        ? GotooL10n.format(
                            "archive.write.error.renameFailedFormat",
                            defaultValue: "Failed to rename archive entry (exit code %lld)",
                            Int64(delOutput.terminationStatus)
                        )
                        : errText
                )
            )
        }

        return .success(())
    }

    public static func renameEntryAsync(
        at oldInternalPath: String,
        to newName: String,
        inArchive archiveURL: URL,
        password: String? = nil
    ) async -> Result<String, FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            renameEntry(at: oldInternalPath, to: newName, inArchive: archiveURL, password: password)
        }
    }

    // MARK: - 解析器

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

    internal static func buildAddEntriesCommandSpec(
        tempZipURL: URL,
        payloadRoot: URL,
        relativeTargets: [String],
        password: String?
    ) -> ArchiveCommandSpec {
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        var args = ["-r", "-y", "-q"]
        if nonEmptyPassword != nil {
            args.append("-e")
        }
        args.append(tempZipURL.path)
        args.append("--")
        args.append(contentsOf: relativeTargets)
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: args,
            currentDirectoryURL: payloadRoot,
            captureStdout: nonEmptyPassword == nil,
            ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.confirmPrompt)
        )
    }

    internal static func buildSevenZZAddEntriesCommandSpec(
        sevenZZPath: String,
        tempArchiveURL: URL,
        payloadRoot: URL,
        relativeTargets: [String],
        password: String?
    ) -> ArchiveCommandSpec {
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        var args = ["a", "-t7z", "-y"]
        if nonEmptyPassword != nil {
            args.append("-p")
        } else {
            args.append("-p-")
        }
        args.append("--")
        args.append(tempArchiveURL.path)
        args.append(contentsOf: relativeTargets)
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: sevenZZPath),
            arguments: args,
            currentDirectoryURL: payloadRoot,
            captureStdout: false,
            ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.confirmPrompt)
        )
    }

    internal static func buildSevenZZDeleteEntriesCommandSpec(
        sevenZZPath: String,
        tempArchiveURL: URL,
        memberPaths: [String],
        password: String?
    ) -> ArchiveCommandSpec {
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        var args = ["d", "-y"]
        if nonEmptyPassword == nil {
            args.append("-p-")
        }
        args.append("--")
        args.append(tempArchiveURL.path)
        args.append(contentsOf: memberPaths)
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: sevenZZPath),
            arguments: args,
            captureStdout: false,
            ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
        )
    }

    internal static func buildSevenZZRenameCommandSpec(
        sevenZZPath: String,
        tempArchiveURL: URL,
        renamePairs: [(oldPath: String, newPath: String)],
        password: String?
    ) -> ArchiveCommandSpec {
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        var args = ["rn", "-y"]
        if nonEmptyPassword == nil {
            args.append("-p-")
        }
        args.append("--")
        args.append(tempArchiveURL.path)
        for pair in renamePairs {
            args.append(pair.oldPath)
            args.append(pair.newPath)
        }
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: sevenZZPath),
            arguments: args,
            captureStdout: false,
            ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
        )
    }

    internal static func verifyZipPasswordCommandSpec(
        _ password: String,
        for url: URL,
        sampleMember: String?
    ) -> ArchiveCommandSpec {
        var args = ["-t", "-q", url.path]
        if let sampleMember, !sampleMember.isEmpty, !sampleMember.hasPrefix("-") {
            args.append(escapeArchiveMemberPattern(sampleMember))
        }
        return ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: args,
            environment: nil,
            captureStdout: false,
            ptyPassword: .singlePrompt(password)
        )
    }

    private static func decodeVerifyZipPasswordOutput(
        _ output: ArchiveProcessOutput,
        for url: URL
    ) -> Result<Void, FileOpError> {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if output.launchError == nil && output.terminationStatus == 0 {
            return .success(())
        }
        let errText = trimmedUTF8(output.stderr)
        if let pwdErr = classifyArchivePasswordError(
            status: output.terminationStatus,
            stderr: errText,
            kind: .zip,
            archiveName: url.lastPathComponent,
            passwordProvided: true
        ) {
            return .failure(pwdErr)
        }
        return .failure(FileOpError.archiveWrongPassword(archiveName: url.lastPathComponent))
    }

    private static func verifyZipPassword(
        _ password: String,
        for url: URL,
        sampleMember: String?
    ) -> Result<Void, FileOpError> {
        let output = executeSync(verifyZipPasswordCommandSpec(password, for: url, sampleMember: sampleMember))
        return decodeVerifyZipPasswordOutput(output, for: url)
    }

    private static func verifyZipPasswordAsync(
        _ password: String,
        for url: URL,
        sampleMember: String?
    ) async -> Result<Void, FileOpError> {
        let output = await executeAsync(verifyZipPasswordCommandSpec(password, for: url, sampleMember: sampleMember))
        return decodeVerifyZipPasswordOutput(output, for: url)
    }

    private static func sampleMemberForZipPasswordVerification(in entries: [ArchiveEntry]) -> String? {
        entries.first(where: { !$0.isDirectory && !$0.path.hasPrefix("-") })?.path
    }

    private static func listZipEntries(in url: URL, password: String? = nil) -> Result<[ArchiveEntry], FileOpError> {
        if case .failure(let headerErr) = validateZipHeader(at: url) {
            return .failure(headerErr)
        }
        let isEncrypted = zipContainsEncryptedEntries(at: url)
        if isEncrypted && password == nil {
            return .failure(FileOpError.archivePasswordRequired(archiveName: url.lastPathComponent))
        }

        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs and keeps listing aligned with validation.
        let entriesResult = listTarEntries(in: url, ignoreMacOSJunk: true, kind: .zip, passwordProvided: password != nil)
        guard case .success(let entries) = entriesResult else {
            return entriesResult
        }

        if isEncrypted, let password {
            let sample = sampleMemberForZipPasswordVerification(in: entries)
            if case .failure(let pwdErr) = verifyZipPassword(password, for: url, sampleMember: sample) {
                return .failure(pwdErr)
            }
        }
        return .success(entries)
    }

    private static func listZipEntriesAsync(in url: URL, password: String? = nil) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let preflightResult: Result<Bool, FileOpError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            if case .failure(let headerErr) = validateZipHeader(at: url) {
                return .failure(headerErr)
            }
            return .success(zipContainsEncryptedEntries(at: url))
        }
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let isEncrypted: Bool
        switch preflightResult {
        case .success(let encrypted):
            isEncrypted = encrypted
        case .failure(let headerErr):
            return .failure(headerErr)
        }
        if isEncrypted && password == nil {
            return .failure(FileOpError.archivePasswordRequired(archiveName: url.lastPathComponent))
        }

        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs and keeps listing aligned with validation.
        let entriesResult = await listTarEntriesAsync(in: url, ignoreMacOSJunk: true, kind: .zip, passwordProvided: password != nil)
        guard case .success(let entries) = entriesResult else {
            return entriesResult
        }

        if isEncrypted, let password {
            let sample = sampleMemberForZipPasswordVerification(in: entries)
            if case .failure(let pwdErr) = await verifyZipPasswordAsync(password, for: url, sampleMember: sample) {
                return .failure(pwdErr)
            }
        }
        return .success(entries)
    }

    private static func decodeTarListOutput(
        _ output: ArchiveProcessOutput,
        url: URL,
        ignoreMacOSJunk: Bool,
        kind: ArchiveKind?,
        passwordProvided: Bool
    ) -> Result<[ArchiveEntry], FileOpError> {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = output.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }
        if output.terminationStatus != 0 {
            let msg = trimmedUTF8(output.stderr)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: msg,
                kind: kind,
                archiveName: url.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }
        return .success(parseTarOutput(String(decoding: output.stdout, as: UTF8.self), ignoreMacOSJunk: ignoreMacOSJunk))
    }

    private static func listTarEntries(
        in url: URL,
        ignoreMacOSJunk: Bool = false,
        kind: ArchiveKind? = nil,
        passwordProvided: Bool = false
    ) -> Result<[ArchiveEntry], FileOpError> {
        let output = executeSync(tarListCommandSpec(for: url))
        return decodeTarListOutput(output, url: url, ignoreMacOSJunk: ignoreMacOSJunk, kind: kind, passwordProvided: passwordProvided)
    }

    private static func listTarEntriesAsync(
        in url: URL,
        ignoreMacOSJunk: Bool = false,
        kind: ArchiveKind? = nil,
        passwordProvided: Bool = false
    ) async -> Result<[ArchiveEntry], FileOpError> {
        let output = await executeAsync(tarListCommandSpec(for: url))
        return decodeTarListOutput(output, url: url, ignoreMacOSJunk: ignoreMacOSJunk, kind: kind, passwordProvided: passwordProvided)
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

    internal enum RarListBackend: Sendable, Equatable {
        case lsar
        case sevenZZ
    }

    internal static func buildRarListCommand(
        for url: URL,
        password: String?,
        rarToolOverride: ArchiveRarTool? = nil
    ) -> Result<(spec: ArchiveCommandSpec, backend: RarListBackend), FileOpError> {
        guard let rarTool = rarToolOverride ?? availableRarTool() else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }
        let nonEmptyPassword = password?.isEmpty == false ? password : nil
        switch rarTool {
        case .unar(let lsarPath, _):
            let args = ["-j", url.standardizedFileURL.path]
            return .success(
                (
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: lsarPath),
                        arguments: args,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    ),
                    .lsar
                )
            )
        case .sevenZZ(let path):
            var args = ["l", "-slt", "-ba"]
            if nonEmptyPassword == nil {
                args.append("-p-")
            }
            args.append(url.path)
            return .success(
                (
                    ArchiveCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: args,
                        ptyPassword: nonEmptyPassword.map(ArchivePTYPassword.singlePrompt)
                    ),
                    .sevenZZ
                )
            )
        }
    }

    private static func decodeRawRarListOutput(
        _ output: ArchiveProcessOutput,
        backend: RarListBackend,
        url: URL,
        passwordProvided: Bool
    ) -> Result<[RawRarEntry], FileOpError> {
        if output.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard output.launchError == nil, output.terminationStatus == 0 else {
            let msg = trimmedUTF8(output.stderr)
            let out = String(decoding: output.stdout, as: UTF8.self)
            if let pwdErr = classifyArchivePasswordError(
                status: output.terminationStatus,
                stderr: msg,
                stdout: out,
                kind: archiveKind(for: url),
                archiveName: url.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            let fallback = output.launchError?.localizedDescription ?? ""
            let detail = msg.isEmpty ? fallback : msg
            return .failure(FileOpError(message: detail.isEmpty ? "读取 RAR 归档失败" : detail))
        }
        switch backend {
        case .lsar:
            return parseLsarJSON(output.stdout)
        case .sevenZZ:
            return .success(parseSevenZZListing(String(decoding: output.stdout, as: UTF8.self)))
        }
    }

    private static func listRawRarEntries(
        in url: URL,
        password: String? = nil
    ) -> Result<[RawRarEntry], FileOpError> {
        let plan: (spec: ArchiveCommandSpec, backend: RarListBackend)
        switch buildRarListCommand(for: url, password: password) {
        case .success(let built):
            plan = built
        case .failure(let err):
            return .failure(err)
        }
        let output = executeSync(plan.spec)
        return decodeRawRarListOutput(output, backend: plan.backend, url: url, passwordProvided: password != nil)
    }

    private static func listRawRarEntriesAsync(
        in url: URL,
        password: String? = nil
    ) async -> Result<[RawRarEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let planResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            buildRarListCommand(for: url, password: password)
        }
        if Task.isCancelled {
            return .failure(taskCancelledError)
        }
        let plan: (spec: ArchiveCommandSpec, backend: RarListBackend)
        switch planResult {
        case .success(let built):
            plan = built
        case .failure(let err):
            return .failure(err)
        }
        let output = await executeAsync(plan.spec)
        return decodeRawRarListOutput(output, backend: plan.backend, url: url, passwordProvided: password != nil)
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

    private static func validateSafeRarExtraction(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        allowSymlinks: Bool = true
    ) -> Result<Void, FileOpError> {
        listRawRarEntries(in: archiveURL, password: password).flatMap {
            validateRawRarEntries($0, destination: destination, allowSymlinks: allowSymlinks)
        }
    }

    private static func validateSafeRarExtractionAsync(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        allowSymlinks: Bool = true
    ) async -> Result<Void, FileOpError> {
        await listRawRarEntriesAsync(in: archiveURL, password: password).flatMap {
            validateRawRarEntries($0, destination: destination, allowSymlinks: allowSymlinks)
        }
    }

    private static func validateRawRarEntries(
        _ rawEntries: [RawRarEntry],
        destination: URL,
        allowSymlinks: Bool = true
    ) -> Result<Void, FileOpError> {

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
                if !allowSymlinks {
                    return .failure(FileOpError(message: "拒绝解压：RAR 归档包含不允许的符号链接「\(item.rawPath)」"))
                }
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

    private static func listRarEntries(in url: URL, password: String? = nil) -> Result<[ArchiveEntry], FileOpError> {
        listRawRarEntries(in: url, password: password).map(convertRawRarEntries)
    }

    private static func listRarEntriesAsync(in url: URL, password: String? = nil) async -> Result<[ArchiveEntry], FileOpError> {
        await listRawRarEntriesAsync(in: url, password: password).map(convertRawRarEntries)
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

    // MARK: - 共享命令构建与进程传输

    private struct ArchiveInputContext: Sendable {
        let kind: ArchiveKind?
        let password: String?
        let shouldUseRarValidationBackend: Bool
    }

    internal struct ArchivePTYPassword: Sendable, Equatable {
        let password: String
        let mode: SubprocessRunner.PTYPasswordMode

        static func singlePrompt(_ password: String) -> ArchivePTYPassword {
            ArchivePTYPassword(password: password, mode: .singlePrompt)
        }

        static func confirmPrompt(_ password: String) -> ArchivePTYPassword {
            ArchivePTYPassword(password: password, mode: .confirmPrompt)
        }
    }

    internal struct ArchiveCommandSpec: Sendable {
        let executableURL: URL
        let arguments: [String]
        let environment: [String: String]?
        let currentDirectoryURL: URL?
        let captureStdout: Bool
        let captureStderr: Bool
        let useNullStdin: Bool
        let maxStdoutBytes: Int?
        let ptyPassword: ArchivePTYPassword?

        init(
            executableURL: URL,
            arguments: [String],
            environment: [String: String]? = ArchiveBrowseService.utf8Environment(),
            currentDirectoryURL: URL? = nil,
            captureStdout: Bool = true,
            captureStderr: Bool = true,
            useNullStdin: Bool = true,
            maxStdoutBytes: Int? = nil,
            ptyPassword: ArchivePTYPassword? = nil
        ) {
            self.executableURL = executableURL
            self.arguments = arguments
            self.environment = environment
            self.currentDirectoryURL = currentDirectoryURL
            self.captureStdout = captureStdout
            self.captureStderr = captureStderr
            self.useNullStdin = useNullStdin
            self.maxStdoutBytes = maxStdoutBytes
            self.ptyPassword = ptyPassword
        }
    }

    private struct ArchiveProcessOutput: Sendable {
        let terminationStatus: Int32
        let terminationReason: Process.TerminationReason?
        let stdout: Data
        let stderr: Data
        let cancelled: Bool
        let truncatedStdout: Bool
        let launchError: (any Error)?

        init(
            terminationStatus: Int32,
            terminationReason: Process.TerminationReason? = nil,
            stdout: Data = Data(),
            stderr: Data = Data(),
            cancelled: Bool = false,
            truncatedStdout: Bool = false,
            launchError: (any Error)? = nil
        ) {
            self.terminationStatus = terminationStatus
            self.terminationReason = terminationReason
            self.stdout = stdout
            self.stderr = stderr
            self.cancelled = cancelled
            self.truncatedStdout = truncatedStdout
            self.launchError = launchError
        }
    }

    private static func utf8Environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        return env
    }

    private static func trimmedUTF8(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func prepareArchiveContext(
        for archiveURL: URL,
        password: String?
    ) -> Result<ArchiveInputContext, FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        switch normalizedPassword(password) {
        case .success(let validPassword):
            let kind = archiveKind(for: archiveURL)
            let shouldUseRarValidationBackend =
                kind == .rar || (kind == .sevenZ && validPassword != nil && availableRarTool() != nil)
            return .success(
                ArchiveInputContext(
                    kind: kind,
                    password: validPassword,
                    shouldUseRarValidationBackend: shouldUseRarValidationBackend
                )
            )
        case .failure(let err):
            return .failure(err)
        }
    }

    private static func tarListCommandSpec(for archiveURL: URL) -> ArchiveCommandSpec {
        ArchiveCommandSpec(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tvf", archiveURL.path]
        )
    }

    private static func executeSync(
        _ spec: ArchiveCommandSpec,
        beforeRun: (@Sendable (Process) -> Void)? = nil
    ) -> ArchiveProcessOutput {
        if let ptyPassword = spec.ptyPassword {
            do {
                let request = SubprocessRunner.PTYPasswordRequest(
                    executableURL: spec.executableURL,
                    arguments: spec.arguments,
                    password: ptyPassword.password,
                    mode: ptyPassword.mode,
                    environment: spec.environment,
                    currentDirectoryURL: spec.currentDirectoryURL,
                    captureStdout: spec.captureStdout,
                    maxStdoutBytes: spec.maxStdoutBytes,
                    beforeRun: beforeRun
                )
                let result = try SubprocessRunner.runWithPTYPassword(request)
                if result.timedOutWaitingForPrompt {
                    return ArchiveProcessOutput(
                        terminationStatus: -1,
                        terminationReason: .uncaughtSignal,
                        stdout: result.stdout,
                        stderr: Data("Timed out waiting for archive password prompt".utf8)
                    )
                }
                return ArchiveProcessOutput(
                    terminationStatus: result.terminationStatus,
                    terminationReason: result.terminationReason,
                    stdout: result.stdout,
                    stderr: result.stderr,
                    cancelled: result.cancelled,
                    truncatedStdout: result.truncatedStdout
                )
            } catch {
                return ArchiveProcessOutput(terminationStatus: -1, launchError: error)
            }
        }

        if let maxBytes = spec.maxStdoutBytes {
            return runCappedSyncProcess(spec, maxBytes: maxBytes)
        }

        let process = Process()
        process.executableURL = spec.executableURL
        process.arguments = spec.arguments
        if let environment = spec.environment {
            process.environment = environment
        }
        if let currentDirectoryURL = spec.currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }

        if !spec.captureStdout || beforeRun != nil {
            do {
                let result = try SubprocessRunner.run(
                    process,
                    options: SubprocessRunner.Options(
                        standardInput: spec.useNullStdin ? .nullDevice : .inherit,
                        captureStandardOutput: spec.captureStdout,
                        beforeRun: beforeRun
                    )
                )
                return ArchiveProcessOutput(
                    terminationStatus: result.terminationStatus,
                    terminationReason: result.terminationReason,
                    stdout: result.stdout,
                    stderr: result.stderr
                )
            } catch {
                return ArchiveProcessOutput(terminationStatus: -1, launchError: error)
            }
        }

        let res = runAndCapture(process, useNullStdin: spec.useNullStdin)
        return ArchiveProcessOutput(
            terminationStatus: res.status,
            stdout: res.stdout,
            stderr: res.stderr
        )
    }

    private static func executeAsync(_ spec: ArchiveCommandSpec) async -> ArchiveProcessOutput {
        if Task.isCancelled {
            return ArchiveProcessOutput(terminationStatus: -1, cancelled: true)
        }
        if let ptyPassword = spec.ptyPassword {
            let res = await AsyncProcessRunner.runWithPTYPassword(
                executableURL: spec.executableURL,
                arguments: spec.arguments,
                password: ptyPassword.password,
                mode: ptyPassword.mode,
                environment: spec.environment,
                currentDirectoryURL: spec.currentDirectoryURL,
                captureStdout: spec.captureStdout,
                maxStdoutBytes: spec.maxStdoutBytes
            )
            let stderrData = res.timedOut ? Data("Timed out waiting for archive password prompt".utf8) : res.stderr
            return ArchiveProcessOutput(
                terminationStatus: res.timedOut ? -1 : res.terminationStatus,
                stdout: res.stdout,
                stderr: stderrData,
                cancelled: res.cancelled || Task.isCancelled,
                truncatedStdout: res.truncatedStdout,
                launchError: res.launchError
            )
        }
        let res = await AsyncProcessRunner.run(
            executableURL: spec.executableURL,
            arguments: spec.arguments,
            environment: spec.environment,
            currentDirectoryURL: spec.currentDirectoryURL,
            captureStdout: spec.captureStdout,
            captureStderr: spec.captureStderr,
            useNullStdin: spec.useNullStdin,
            maxStdoutBytes: spec.maxStdoutBytes
        )
        return ArchiveProcessOutput(
            terminationStatus: res.terminationStatus,
            stdout: res.stdout,
            stderr: res.stderr,
            cancelled: res.cancelled || Task.isCancelled,
            truncatedStdout: res.truncatedStdout,
            launchError: res.launchError
        )
    }

    private static func runCappedSyncProcess(_ spec: ArchiveCommandSpec, maxBytes: Int) -> ArchiveProcessOutput {
        let process = Process()
        process.executableURL = spec.executableURL
        process.arguments = spec.arguments
        if let environment = spec.environment {
            process.environment = environment
        }
        if let currentDirectoryURL = spec.currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }
        if spec.useNullStdin {
            process.standardInput = FileHandle.nullDevice
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let errBox = LockedDataBuffer()
        let errHandle = errPipe.fileHandleForReading
        errHandle.readabilityHandler = { handle in
            guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            errBox.append(chunk)
        }

        var processStarted = false
        defer {
            errHandle.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errHandle.close()
        }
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
            return ArchiveProcessOutput(
                terminationStatus: process.terminationStatus,
                terminationReason: process.terminationReason,
                stdout: collected,
                stderr: errBox.snapshot(),
                truncatedStdout: truncatedByLimit
            )
        } catch {
            if processStarted {
                if process.isRunning {
                    process.terminate()
                }
                process.waitUntilExit()
            }
            return ArchiveProcessOutput(terminationStatus: -1, launchError: error)
        }
    }

    private static func runAndCapture(_ process: Process, useNullStdin: Bool = false) -> (status: Int32, stdout: Data, stderr: Data) {
        do {
            let options = SubprocessRunner.Options(standardInput: useNullStdin ? .nullDevice : .inherit)
            let result = try SubprocessRunner.run(process, options: options)
            return (result.terminationStatus, result.stdout, result.stderr)
        } catch {
            return (-1, Data(), Data(error.localizedDescription.utf8))
        }
    }
}

/// 会话级临时归档解压缓存：供 Quick Look 与双击打开归档成员按需解压，带容量上限、LRU 淘汰及会话/退出清理。
public final class ArchivePreviewCache: @unchecked Sendable {
    public static let shared = ArchivePreviewCache()

    private struct CacheKey: Hashable, Sendable {
        let archivePath: String
        let archiveMTime: Int64
        let archiveSize: Int64
        let internalPath: String
    }

    private let storage: SessionDiskLRUCache<CacheKey>

    public var rootDirectory: URL { storage.rootDirectory }
    public var maxCacheBytes: Int64 { storage.maxCacheBytes }

    public init(
        rootDirectory: URL? = nil,
        maxCacheBytes: Int64 = 256 * 1024 * 1024
    ) {
        let resolvedRoot =
            rootDirectory
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-archive-cache-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        self.storage = SessionDiskLRUCache(
            rootDirectory: resolvedRoot,
            maxCacheBytes: maxCacheBytes,
            minCacheBytes: 1024 * 1024,
            evictedFileCleanup: .removeFileOnly
        )
    }

    public var currentTotalBytes: Int64 { storage.currentTotalBytes }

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
        return storage.cachedFileURL(for: key)
    }

    public func materializeAsync(
        entryPath: String,
        in archiveURL: URL,
        sessionID: UUID,
        password: String? = nil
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

        let extractRes = await ArchiveBrowseService.extractSelectedAsync(
            [safe],
            from: archiveURL,
            to: sessionDir,
            password: password
        )
        switch extractRes {
        case .failure(let err):
            return .failure(err)
        case .success:
            let fileURL = sessionDir.appendingPathComponent(safe)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return .failure(FileOpError(message: "解压后未找到目标文件：\(safe)"))
            }
            let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            storage.insert(key: key, fileURL: fileURL, sessionID: sessionID, byteSize: size)
            return .success(fileURL)
        }
    }

    public func evictSession(_ sessionID: UUID) {
        storage.evictSession(sessionID)
    }

    public func clearAll() {
        storage.clearAll()
    }

    internal func waitForPendingCleanups() {
        storage.waitForPendingCleanups()
    }
}
