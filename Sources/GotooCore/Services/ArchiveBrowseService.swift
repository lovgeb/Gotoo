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

    public var isWritable: Bool { self == .zip }

    public var isTarFamily: Bool {
        switch self {
        case .tar, .tgz, .tarGz, .tbz2, .tarBz2, .txz, .tarXz:
            return true
        case .zip, .sevenZ, .rar:
            return false
        }
    }

    public var usesTarBackend: Bool { isTarFamily || self == .sevenZ }
}

/// 仅驻留内存的会话级归档密码缓存（按窗口/窗格会话隔离，绝不落盘或写入日志）。
public final class ArchiveSessionPasswordStore: @unchecked Sendable {
    public static let shared = ArchiveSessionPasswordStore()

    private struct Key: Hashable {
        let sessionID: UUID
        let archivePath: String
    }

    private let lock = NSLock()
    private var passwords: [Key: String] = [:]

    public init() {}

    public func password(for archiveURL: URL, sessionID: UUID) -> String? {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        return lock.withLock { passwords[key] }
    }

    public func setPassword(_ password: String, for archiveURL: URL, sessionID: UUID) {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        lock.withLock {
            if password.isEmpty {
                passwords.removeValue(forKey: key)
            } else {
                passwords[key] = password
            }
        }
    }

    public func removePassword(for archiveURL: URL, sessionID: UUID) {
        let key = Key(sessionID: sessionID, archivePath: archiveURL.standardizedFileURL.path)
        lock.withLock {
            passwords.removeValue(forKey: key)
        }
    }

    public func clearSession(_ sessionID: UUID) {
        lock.withLock {
            passwords = passwords.filter { $0.key.sessionID != sessionID }
        }
    }

    public func clearAll() {
        lock.withLock {
            passwords.removeAll()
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
        archiveKind(for: url)?.isWritable == true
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
    public static func validateSafeExtraction(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) -> Result<Void, FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)
        if kind == .rar {
            return validateSafeRarExtraction(of: archiveURL, to: destination, password: validPassword)
        }
        if kind == .sevenZ && validPassword != nil && availableRarTool() != nil {
            return validateSafeRarExtraction(of: archiveURL, to: destination, password: validPassword)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", archiveURL.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, useNullStdin: true)
        guard res.status == 0 else {
            let errDetail = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.status,
                stderr: errDetail,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            let msg = errDetail.isEmpty ? "拒绝解压：无法校验归档内容（tar 退出码 \(res.status)）" : "拒绝解压：归档校验失败（\(errDetail)）"
            return .failure(FileOpError(message: msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
        let validationResult = parseAndValidateTarListing(text, destination: destination)
        if case .failure = validationResult {
            return validationResult
        }
        if kind == .zip && zipContainsEncryptedEntries(at: archiveURL) && validPassword == nil {
            return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
        }
        return .success(())
    }

    /// 解压前异步严格（fail-closed）校验归档全部条目，使用 `AsyncProcessRunner` 避免阻塞主线程或协作线程池。
    public static func validateSafeExtractionAsync(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) async -> Result<Void, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let archiveExists = await BlockingIOExecutor.run {
            FileManager.default.fileExists(atPath: archiveURL.path)
        }
        guard archiveExists else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)
        if kind == .rar {
            return await validateSafeRarExtractionAsync(of: archiveURL, to: destination, password: validPassword)
        }
        if kind == .sevenZ && validPassword != nil && availableRarTool() != nil {
            return await validateSafeRarExtractionAsync(of: archiveURL, to: destination, password: validPassword)
        }

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tvf", archiveURL.path],
            environment: env,
            useNullStdin: true
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard res.launchError == nil, res.terminationStatus == 0 else {
            let errDetail = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.terminationStatus,
                stderr: errDetail,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            let fallbackDetail = res.launchError?.localizedDescription ?? ""
            let detail = errDetail.isEmpty ? fallbackDetail : errDetail
            let msg = detail.isEmpty ? "拒绝解压：无法校验归档内容（tar 退出码 \(res.terminationStatus)）" : "拒绝解压：归档校验失败（\(detail)）"
            return .failure(FileOpError(message: msg))
        }

        let text = String(decoding: res.stdout, as: UTF8.self)
        let validationResult = parseAndValidateTarListing(text, destination: destination)
        if case .failure = validationResult {
            return validationResult
        }
        if kind == .zip && validPassword == nil {
            let hasEncrypted = await BlockingIOExecutor.run {
                zipContainsEncryptedEntries(at: archiveURL)
            }
            if hasEncrypted {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
        }
        return .success(())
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

    public static func listEntries(
        in archiveURL: URL,
        password: String? = nil
    ) -> Result<[ArchiveEntry], FileOpError> {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)
        if kind == .rar {
            return listRarEntries(in: archiveURL, password: validPassword)
        }
        if kind == .zip {
            return listZipEntries(in: archiveURL, password: validPassword)
        }
        if kind == .sevenZ && validPassword != nil && availableRarTool() != nil {
            return listRarEntries(in: archiveURL, password: validPassword)
        }
        return listTarEntries(in: archiveURL, kind: kind, passwordProvided: validPassword != nil)
    }

    public static func listEntriesAsync(
        in archiveURL: URL,
        password: String? = nil
    ) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)
        if kind == .rar {
            return await listRarEntriesAsync(in: archiveURL, password: validPassword)
        }
        if kind == .zip {
            return await listZipEntriesAsync(in: archiveURL, password: validPassword)
        }
        if kind == .sevenZ && validPassword != nil && availableRarTool() != nil {
            return await listRarEntriesAsync(in: archiveURL, password: validPassword)
        }
        return await listTarEntriesAsync(in: archiveURL, kind: kind, passwordProvided: validPassword != nil)
    }

    /// 统一全量解压调度器：覆盖全部 10 种受支持归档格式，严格执行 fail-closed Zip-Slip / 符号链接隔离校验与暂存原子移入。
    public static func extractAll(
        from archiveURL: URL,
        to destination: URL,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination, password: validPassword) {
            return .failure(safetyErr)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "创建解压目标目录"))
        }

        let stagingDir: URL
        do {
            stagingDir = try makeStagingDirectory(appropriateFor: destination)
        } catch {
            return .failure(FileOpError.from(error, action: "创建临时暂存目录"))
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let command: ExtractCommandSpec
        switch buildFullExtractCommand(archiveURL: archiveURL, stagingDir: stagingDir, password: validPassword) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.environment = command.environment

        do {
            let result = try SubprocessRunner.run(
                process,
                options: SubprocessRunner.Options(
                    standardInput: .nullDevice,
                    captureStandardOutput: false,
                    beforeRun: processHandler
                )
            )
            if result.terminationReason == .uncaughtSignal {
                return .failure(FileOpError(message: "解压已取消"))
            }
            if result.terminationStatus != 0 {
                let err = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if let pwdErr = classifyArchivePasswordError(
                    status: result.terminationStatus,
                    stderr: err,
                    kind: kind,
                    archiveName: archiveURL.lastPathComponent,
                    passwordProvided: validPassword != nil
                ) {
                    return .failure(pwdErr)
                }
                return .failure(
                    FileOpError(message: err.isEmpty ? "解压失败（退出码 \(result.terminationStatus)）" : err)
                )
            }

            if case .failure(let containmentErr) = verifyExtractedContainment(in: stagingDir) {
                return .failure(containmentErr)
            }

            if case .failure(let quarantineErr) = FileQuarantine.propagate(from: archiveURL, to: stagingDir) {
                return .failure(quarantineErr)
            }

            try moveVerifiedContents(from: stagingDir, to: destination)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func extractAllAsync(
        from archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            return .failure(FileOpError(message: "找不到归档文件：\(archiveURL.lastPathComponent)"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)

        if case .failure(let safetyErr) = await validateSafeExtractionAsync(of: archiveURL, to: destination, password: validPassword) {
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
                return .failure(FileOpError.from(error, action: "创建解压目标目录"))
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

        let command: ExtractCommandSpec
        switch buildFullExtractCommand(archiveURL: archiveURL, stagingDir: stagingDir, password: validPassword) {
        case .success(let spec):
            command = spec
        case .failure(let err):
            return .failure(err)
        }

        let res = await AsyncProcessRunner.run(
            executableURL: command.executableURL,
            arguments: command.arguments,
            environment: command.environment,
            captureStdout: false,
            captureStderr: true,
            useNullStdin: true
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = res.launchError {
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: msg.isEmpty ? "解压失败" : msg))
        }
        if res.terminationStatus != 0 {
            let err = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.terminationStatus,
                stderr: err,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: err.isEmpty ? "解压失败（退出码 \(res.terminationStatus)）" : err))
        }

        return await BlockingIOExecutor.run(qos: .userInitiated) {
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
            return .success(())
        }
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

        let safePaths = paths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效归档条目"))
        }

        let kind = archiveKind(for: archiveURL)
        if kind == .zip && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
        }
        if kind == .rar && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
        }

        if case .failure(let safetyErr) = validateSafeExtraction(of: archiveURL, to: destination, password: validPassword) {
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

        let command: ExtractCommandSpec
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

        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.environment = command.environment

        let res = runAndCapture(process, useNullStdin: true)
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.status,
                stderr: msg,
                stdout: String(decoding: res.stdout, as: UTF8.self),
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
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

        let safePaths = paths.compactMap(sanitizeRelativePath)
        guard !safePaths.isEmpty else {
            return .failure(FileOpError(message: "未选中有效归档条目"))
        }

        let kind = archiveKind(for: archiveURL)
        if kind == .zip && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
        }
        if kind == .rar && safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
        }

        if case .failure(let safetyErr) = await validateSafeExtractionAsync(of: archiveURL, to: destination, password: validPassword) {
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

        let command: ExtractCommandSpec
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

        let res = await AsyncProcessRunner.run(
            executableURL: command.executableURL,
            arguments: command.arguments,
            environment: command.environment,
            useNullStdin: true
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
            if let pwdErr = classifyArchivePasswordError(
                status: res.terminationStatus,
                stderr: msg,
                stdout: String(decoding: res.stdout, as: UTF8.self),
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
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

    private static func buildFullExtractCommand(
        archiveURL: URL,
        stagingDir: URL,
        password: String?
    ) -> Result<ExtractCommandSpec, FileOpError> {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let kind = archiveKind(for: archiveURL)
        switch kind {
        case .rar:
            guard let rarTool = availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-y"]
                args.append(password.map { "-p\($0)" } ?? "-p-")
                args.append(contentsOf: ["-o\(stagingDir.path)", archiveURL.path])
                return .success(ExtractCommandSpec(executableURL: URL(fileURLWithPath: path), arguments: args, environment: env))
            case .unar(_, let unarPath):
                var args = ["-f", "-D"]
                args.append(contentsOf: ["-p", password ?? ""])
                args.append(contentsOf: ["-o", stagingDir.path, archiveURL.standardizedFileURL.path])
                return .success(ExtractCommandSpec(executableURL: URL(fileURLWithPath: unarPath), arguments: args, environment: env))
            }

        case .zip:
            var args = ["-o", "-q"]
            if let password, !password.isEmpty {
                args.append(contentsOf: ["-P", password])
            }
            args.append(contentsOf: ["-d", stagingDir.path, archiveURL.path])
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                    arguments: args,
                    environment: env
                )
            )

        case .sevenZ:
            if let password, !password.isEmpty, let tool = availableRarTool() {
                switch tool {
                case .sevenZZ(let path):
                    return .success(
                        ExtractCommandSpec(
                            executableURL: URL(fileURLWithPath: path),
                            arguments: ["x", "-y", "-p\(password)", "-o\(stagingDir.path)", archiveURL.path],
                            environment: env
                        )
                    )
                case .unar(_, let unarPath):
                    return .success(
                        ExtractCommandSpec(
                            executableURL: URL(fileURLWithPath: unarPath),
                            arguments: ["-f", "-D", "-p", password, "-o", stagingDir.path, archiveURL.standardizedFileURL.path],
                            environment: env
                        )
                    )
                }
            }
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path],
                    environment: env
                )
            )

        case .tar, .tgz, .tarGz, .tbz2, .tarBz2, .txz, .tarXz, .none:
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["-xf", archiveURL.path, "-C", stagingDir.path],
                    environment: env
                )
            )
        }
    }

    private static func buildExtractCommand(
        safePaths: [String],
        archiveURL: URL,
        stagingDir: URL,
        password: String?
    ) -> Result<ExtractCommandSpec, FileOpError> {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let kind = archiveKind(for: archiveURL)
        let escapedPaths = safePaths.map(escapeArchiveMemberPattern)
        if kind == .rar {
            guard let rarTool = availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-y"]
                args.append(password.map { "-p\($0)" } ?? "-p-")
                args.append(contentsOf: ["-o\(stagingDir.path)", archiveURL.path, "--"])
                args.append(contentsOf: safePaths)
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: args,
                        environment: env
                    )
                )
            case .unar(_, let unarPath):
                var args = ["-f", "-D"]
                args.append(contentsOf: ["-p", password ?? ""])
                args.append(contentsOf: ["-o", stagingDir.path, archiveURL.standardizedFileURL.path])
                args.append(contentsOf: safePaths)
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: args,
                        environment: env
                    )
                )
            }
        } else if kind == .zip {
            var args = ["-o", "-q"]
            if let password, !password.isEmpty {
                args.append(contentsOf: ["-P", password])
            }
            args.append(contentsOf: ["-d", stagingDir.path, archiveURL.path])
            args.append(contentsOf: escapedPaths)
            return .success(
                ExtractCommandSpec(
                    executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                    arguments: args,
                    environment: env
                )
            )
        } else if kind == .sevenZ, let password, !password.isEmpty, let tool = availableRarTool() {
            switch tool {
            case .sevenZZ(let path):
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: path),
                        arguments: ["x", "-y", "-p\(password)", "-o\(stagingDir.path)", archiveURL.path, "--"] + safePaths,
                        environment: env
                    )
                )
            case .unar(_, let unarPath):
                return .success(
                    ExtractCommandSpec(
                        executableURL: URL(fileURLWithPath: unarPath),
                        arguments: ["-f", "-D", "-p", password, "-o", stagingDir.path, archiveURL.standardizedFileURL.path] + safePaths,
                        environment: env
                    )
                )
            }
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
        toExactURL destinationURL: URL,
        password: String? = nil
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

    public static func previewDataResult(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) -> Result<Data, FileOpError> {
        guard let safe = sanitizeRelativePath(entryPath), maxBytes > 0 else {
            return .failure(FileOpError(message: "无效的归档预览路径"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }
        let kind = archiveKind(for: archiveURL)

        if kind == .rar {
            guard !safe.hasPrefix("-") else {
                return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
            }
            guard let rarTool = availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-so", "-y"]
                args.append(validPassword.map { "-p\($0)" } ?? "-p-")
                args.append(contentsOf: [archiveURL.path, "--", safe])
                return runCappedPreviewProcess(
                    executableURL: URL(fileURLWithPath: path),
                    arguments: args,
                    maxBytes: maxBytes,
                    kind: kind,
                    archiveName: archiveURL.lastPathComponent,
                    passwordProvided: validPassword != nil
                )
            case .unar(_, let unarPath):
                return previewViaUnarStaging(
                    unarPath: unarPath,
                    safePath: safe,
                    archiveURL: archiveURL,
                    maxBytes: maxBytes,
                    password: validPassword,
                    kind: kind
                )
            }
        }

        if kind == .zip {
            guard !safe.hasPrefix("-") else {
                return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
            }
            if zipContainsEncryptedEntries(at: archiveURL) && validPassword == nil {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
            var args = ["-p"]
            if let validPassword {
                args.append(contentsOf: ["-P", validPassword])
            }
            args.append(contentsOf: [archiveURL.path, escapeArchiveMemberPattern(safe)])
            return runCappedPreviewProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: args,
                maxBytes: maxBytes,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            )
        }

        if kind == .sevenZ, let validPassword, let tool = availableRarTool() {
            switch tool {
            case .sevenZZ(let path):
                return runCappedPreviewProcess(
                    executableURL: URL(fileURLWithPath: path),
                    arguments: ["x", "-so", "-y", "-p\(validPassword)", archiveURL.path, "--", safe],
                    maxBytes: maxBytes,
                    kind: kind,
                    archiveName: archiveURL.lastPathComponent,
                    passwordProvided: true
                )
            case .unar(_, let unarPath):
                return previewViaUnarStaging(
                    unarPath: unarPath,
                    safePath: safe,
                    archiveURL: archiveURL,
                    maxBytes: maxBytes,
                    password: validPassword,
                    kind: kind
                )
            }
        }

        return runCappedPreviewProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xOf", archiveURL.path, "--", escapeArchiveMemberPattern(safe)],
            maxBytes: maxBytes,
            kind: kind,
            archiveName: archiveURL.lastPathComponent,
            passwordProvided: validPassword != nil
        )
    }

    private static func runCappedPreviewProcess(
        executableURL: URL,
        arguments: [String],
        maxBytes: Int,
        kind: ArchiveKind?,
        archiveName: String,
        passwordProvided: Bool
    ) -> Result<Data, FileOpError> {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let errBox = LockedDataBuffer()
        let errHandle = errPipe.fileHandleForReading
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBox.append(chunk)
            }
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
            let errText = String(decoding: errBox.snapshot(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus != 0 && (collected.isEmpty || !truncatedByLimit) {
                if let pwdErr = classifyArchivePasswordError(
                    status: process.terminationStatus,
                    stderr: errText,
                    kind: kind,
                    archiveName: archiveName,
                    passwordProvided: passwordProvided
                ) {
                    return .failure(pwdErr)
                }
                return .failure(FileOpError(message: errText.isEmpty ? "无法读取归档预览数据" : errText))
            }
            return .success(collected)
        } catch {
            if processStarted {
                if process.isRunning {
                    process.terminate()
                }
                process.waitUntilExit()
            }
            return .failure(FileOpError.from(error))
        }
    }

    private static func previewViaUnarStaging(
        unarPath: String,
        safePath: String,
        archiveURL: URL,
        maxBytes: Int,
        password: String?,
        kind: ArchiveKind?
    ) -> Result<Data, FileOpError> {
        let fm = FileManager.default
        let stagingDir: URL
        do {
            stagingDir = try makeStagingDirectory(appropriateFor: fm.temporaryDirectory)
        } catch {
            return .failure(FileOpError.from(error, action: "创建临时预览目录"))
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: unarPath)
        process.arguments = ["-f", "-D", "-p", password ?? "", "-o", stagingDir.path, archiveURL.standardizedFileURL.path, safePath]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, useNullStdin: true)
        if res.status != 0 {
            let errText = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let outText = String(decoding: res.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.status,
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

    public static func previewDataAsync(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) async -> Data? {
        switch await previewDataResultAsync(for: entryPath, in: archiveURL, maxBytes: maxBytes, password: password) {
        case .success(let data):
            return data
        case .failure:
            return nil
        }
    }

    public static func previewDataResultAsync(
        for entryPath: String,
        in archiveURL: URL,
        maxBytes: Int = 256 * 1024,
        password: String? = nil
    ) async -> Result<Data, FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard let safe = sanitizeRelativePath(entryPath), maxBytes > 0 else {
            return .failure(FileOpError(message: "无效的归档预览路径"))
        }
        let validPassword: String?
        switch normalizedPassword(password) {
        case .success(let pwd): validPassword = pwd
        case .failure(let err): return .failure(err)
        }

        let kind = archiveKind(for: archiveURL)
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let executableURL: URL
        let arguments: [String]

        if kind == .rar {
            guard !safe.hasPrefix("-") else {
                return .failure(FileOpError(message: "不支持以 '-' 开头的 RAR 条目路径"))
            }
            guard let rarTool = availableRarTool() else {
                return .failure(FileOpError(message: missingRarToolMessage))
            }
            switch rarTool {
            case .sevenZZ(let path):
                var args = ["x", "-so", "-y"]
                args.append(validPassword.map { "-p\($0)" } ?? "-p-")
                args.append(contentsOf: [archiveURL.path, "--", safe])
                executableURL = URL(fileURLWithPath: path)
                arguments = args
            case .unar(_, let unarPath):
                return await BlockingIOExecutor.run(qos: .userInitiated) {
                    previewViaUnarStaging(
                        unarPath: unarPath,
                        safePath: safe,
                        archiveURL: archiveURL,
                        maxBytes: maxBytes,
                        password: validPassword,
                        kind: kind
                    )
                }
            }
        } else if kind == .zip {
            guard !safe.hasPrefix("-") else {
                return .failure(FileOpError(message: "不支持以 '-' 开头的 ZIP 条目路径"))
            }
            if zipContainsEncryptedEntries(at: archiveURL) && validPassword == nil {
                return .failure(FileOpError.archivePasswordRequired(archiveName: archiveURL.lastPathComponent))
            }
            var args = ["-p"]
            if let validPassword {
                args.append(contentsOf: ["-P", validPassword])
            }
            args.append(contentsOf: [archiveURL.path, escapeArchiveMemberPattern(safe)])
            executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            arguments = args
        } else if kind == .sevenZ, let validPassword, let tool = availableRarTool() {
            switch tool {
            case .sevenZZ(let path):
                executableURL = URL(fileURLWithPath: path)
                arguments = ["x", "-so", "-y", "-p\(validPassword)", archiveURL.path, "--", safe]
            case .unar(_, let unarPath):
                return await BlockingIOExecutor.run(qos: .userInitiated) {
                    previewViaUnarStaging(
                        unarPath: unarPath,
                        safePath: safe,
                        archiveURL: archiveURL,
                        maxBytes: maxBytes,
                        password: validPassword,
                        kind: kind
                    )
                }
            }
        } else {
            executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            arguments = ["-xOf", archiveURL.path, "--", escapeArchiveMemberPattern(safe)]
        }

        let result = await AsyncProcessRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            maxStdoutBytes: maxBytes
        )
        if result.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let error = result.launchError {
            return .failure(FileOpError.from(error))
        }
        if result.terminationStatus != 0 && (result.stdout.isEmpty || !result.truncatedStdout) {
            let errText = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: result.terminationStatus,
                stderr: errText,
                kind: kind,
                archiveName: archiveURL.lastPathComponent,
                passwordProvided: validPassword != nil
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: errText.isEmpty ? "无法读取归档预览数据" : errText))
        }
        return .success(result.stdout)
    }

    // MARK: - 可写 ZIP 原子编辑（仅支持 .zip，同卷临时副本替换）

    /// 向 `.zip` 归档原子添加本地文件或目录（可选目标内部子目录）。非 `.zip` 格式拒绝修改。
    public static func addEntries(
        _ localURLs: [URL],
        toZipArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) -> OpResult {
        let stdArchive = archiveURL.standardizedFileURL
        guard isWritableArchive(stdArchive) else {
            return .failure(FileOpError(message: "仅支持向 .zip 归档添加文件，当前格式为只读归档"))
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

        let tempZipURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        let payloadRoot = workDir.appendingPathComponent("payload", isDirectory: true)
        let targetParent = cleanInternalDir.isEmpty ? payloadRoot : payloadRoot.appendingPathComponent(cleanInternalDir, isDirectory: true)

        var relativeTargets: [String] = []
        do {
            try fm.copyItem(at: stdArchive, to: tempZipURL)
            try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
            var usedLowercaseNames: Set<String> = []
            for srcURL in fileURLs {
                let stagedName = FileService.deterministicUniqueStagedName(
                    for: srcURL.lastPathComponent,
                    usedLowercaseNames: &usedLowercaseNames
                )
                let dstURL = targetParent.appendingPathComponent(stagedName)
                try fm.copyItem(at: srcURL, to: dstURL)
                let relPath = cleanInternalDir.isEmpty ? stagedName : "\(cleanInternalDir)/\(stagedName)"
                relativeTargets.append(relPath)
            }
        } catch {
            return .failure(FileOpError.from(error, action: "准备 ZIP 临时更新副本"))
        }

        var args = ["-r", "-y", "-q"]
        if let validPassword {
            args.append(contentsOf: ["-P", validPassword])
        }
        args.append(tempZipURL.path)
        args.append("--")
        args.append(contentsOf: relativeTargets)

        let process = Process()
        process.currentDirectoryURL = payloadRoot
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, useNullStdin: true)
        if res.status != 0 {
            let errText = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: errText.isEmpty ? "向 ZIP 归档添加条目失败（退出码 \(res.status)）" : errText))
        }

        let verifyDir = workDir.appendingPathComponent("verify", isDirectory: true)
        if case .failure(let safetyErr) = validateSafeExtraction(of: tempZipURL, to: verifyDir, password: validPassword) {
            return .failure(safetyErr)
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempZipURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "原子替换 ZIP 归档"))
        }
    }

    public static func addEntriesAsync(
        _ localURLs: [URL],
        toZipArchive archiveURL: URL,
        inInternalDirectory internalDir: String = "",
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            addEntries(localURLs, toZipArchive: archiveURL, inInternalDirectory: internalDir, password: password)
        }
    }

    /// 从 `.zip` 归档原子删除指定内部条目（支持文件与目录递归删除）。非 `.zip` 格式拒绝修改。
    public static func deleteEntries(
        _ internalPaths: [String],
        fromZipArchive archiveURL: URL,
        password: String? = nil
    ) -> OpResult {
        let stdArchive = archiveURL.standardizedFileURL
        guard isWritableArchive(stdArchive) else {
            return .failure(FileOpError(message: "仅支持从 .zip 归档删除条目，当前格式为只读归档"))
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
        if safePaths.contains(where: { $0.hasPrefix("-") }) {
            return .failure(FileOpError(message: "不支持删除以 '-' 开头的 ZIP 条目路径"))
        }

        // 结合归档列表展开目录条目，避免仅删目录占位项而遗留子文件
        var deleteSpecs: [String] = []
        var seenSpecs: Set<String> = []
        let existingEntries: [ArchiveEntry]
        switch listEntries(in: stdArchive, password: validPassword) {
        case .success(let listed):
            existingEntries = listed
        case .failure(let err):
            return .failure(err)
        }

        let entryByPath = Dictionary(existingEntries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for path in safePaths {
            let prefix = path + "/"
            let descendants = existingEntries.filter { $0.path.hasPrefix(prefix) }
            if entryByPath[path]?.isDirectory == true || !descendants.isEmpty {
                for child in descendants {
                    let raw = child.isDirectory ? "\(child.path)/" : child.path
                    let escaped = escapeArchiveMemberPattern(raw)
                    if seenSpecs.insert(escaped).inserted {
                        deleteSpecs.append(escaped)
                    }
                }
                let dirSpec = escapeArchiveMemberPattern("\(path)/")
                if seenSpecs.insert(dirSpec).inserted {
                    deleteSpecs.append(dirSpec)
                }
            } else {
                let fileSpec = escapeArchiveMemberPattern(path)
                if seenSpecs.insert(fileSpec).inserted {
                    deleteSpecs.append(fileSpec)
                }
            }
        }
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

        let tempZipURL = workDir.appendingPathComponent(stdArchive.lastPathComponent)
        do {
            try fm.copyItem(at: stdArchive, to: tempZipURL)
        } catch {
            return .failure(FileOpError.from(error, action: "创建 ZIP 临时删除副本"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-d", "-q", tempZipURL.path, "--"] + deleteSpecs
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, useNullStdin: true)
        if res.status != 0 {
            let errText = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(FileOpError(message: errText.isEmpty ? "从 ZIP 归档删除条目失败（退出码 \(res.status)）" : errText))
        }

        do {
            _ = try fm.replaceItemAt(stdArchive, withItemAt: tempZipURL, backupItemName: nil, options: [.usingNewMetadataOnly])
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "原子替换 ZIP 归档"))
        }
    }

    public static func deleteEntriesAsync(
        _ internalPaths: [String],
        fromZipArchive archiveURL: URL,
        password: String? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            deleteEntries(internalPaths, fromZipArchive: archiveURL, password: password)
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

    private static func verifyZipPassword(
        _ password: String,
        for url: URL,
        sampleMember: String?
    ) -> Result<Void, FileOpError> {
        var args = ["-t", "-q", "-P", password, url.path]
        if let sampleMember, !sampleMember.isEmpty, !sampleMember.hasPrefix("-") {
            args.append(escapeArchiveMemberPattern(sampleMember))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = args
        let res = runAndCapture(process, useNullStdin: true)
        if res.status == 0 {
            return .success(())
        }
        let errText = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let pwdErr = classifyArchivePasswordError(
            status: res.status,
            stderr: errText,
            kind: .zip,
            archiveName: url.lastPathComponent,
            passwordProvided: true
        ) {
            return .failure(pwdErr)
        }
        return .failure(FileOpError.archiveWrongPassword(archiveName: url.lastPathComponent))
    }

    private static func verifyZipPasswordAsync(
        _ password: String,
        for url: URL,
        sampleMember: String?
    ) async -> Result<Void, FileOpError> {
        var args = ["-t", "-q", "-P", password, url.path]
        if let sampleMember, !sampleMember.isEmpty, !sampleMember.hasPrefix("-") {
            args.append(escapeArchiveMemberPattern(sampleMember))
        }
        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: args,
            captureStdout: false,
            captureStderr: true,
            useNullStdin: true
        )
        if res.cancelled || Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if res.launchError == nil && res.terminationStatus == 0 {
            return .success(())
        }
        let errText = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let pwdErr = classifyArchivePasswordError(
            status: res.terminationStatus,
            stderr: errText,
            kind: .zip,
            archiveName: url.lastPathComponent,
            passwordProvided: true
        ) {
            return .failure(pwdErr)
        }
        return .failure(FileOpError.archiveWrongPassword(archiveName: url.lastPathComponent))
    }

    private static func listZipEntries(in url: URL, password: String? = nil) -> Result<[ArchiveEntry], FileOpError> {
        let isEncrypted = zipContainsEncryptedEntries(at: url)
        if isEncrypted && password == nil {
            return .failure(FileOpError.archivePasswordRequired(archiveName: url.lastPathComponent))
        }

        let entriesResult: Result<[ArchiveEntry], FileOpError>
        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs without zipinfo's `?` replacement.
        if case .success(let entries) = listTarEntries(in: url, ignoreMacOSJunk: true, kind: .zip, passwordProvided: password != nil) {
            entriesResult = .success(entries)
        } else {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
            process.arguments = ["-l", "-T", url.path]
            let res = runAndCapture(process, useNullStdin: true)
            if res.status != 0 && res.status != 1 {  // zipinfo returns 1 on empty/warnings
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(FileOpError(message: msg.isEmpty ? "读取 ZIP 目录失败" : msg))
            }
            entriesResult = .success(parseZipInfoOutput(String(decoding: res.stdout, as: UTF8.self)))
        }

        guard case .success(let entries) = entriesResult else {
            return entriesResult
        }
        if isEncrypted, let password {
            let sample = entries.first(where: { !$0.isDirectory && !$0.path.hasPrefix("-") })?.path
            if case .failure(let pwdErr) = verifyZipPassword(password, for: url, sampleMember: sample) {
                return .failure(pwdErr)
            }
        }
        return .success(entries)
    }

    private static func listZipEntriesAsync(in url: URL, password: String? = nil) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let isEncrypted = zipContainsEncryptedEntries(at: url)
        if isEncrypted && password == nil {
            return .failure(FileOpError.archivePasswordRequired(archiveName: url.lastPathComponent))
        }

        let entries: [ArchiveEntry]
        // bsdtar (`LC_ALL=en_US.UTF-8`) preserves UTF-8 filenames in ZIPs without zipinfo's `?` replacement.
        if case .success(let tarEntries) = await listTarEntriesAsync(in: url, ignoreMacOSJunk: true, kind: .zip, passwordProvided: password != nil) {
            entries = tarEntries
        } else {
            if Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }

            let res = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/zipinfo"),
                arguments: ["-l", "-T", url.path],
                useNullStdin: true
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
            entries = parseZipInfoOutput(String(decoding: res.stdout, as: UTF8.self))
        }

        if isEncrypted, let password {
            let sample = entries.first(where: { !$0.isDirectory && !$0.path.hasPrefix("-") })?.path
            if case .failure(let pwdErr) = await verifyZipPasswordAsync(password, for: url, sampleMember: sample) {
                return .failure(pwdErr)
            }
        }
        return .success(entries)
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
        ignoreMacOSJunk: Bool = false,
        kind: ArchiveKind? = nil,
        passwordProvided: Bool = false
    ) -> Result<[ArchiveEntry], FileOpError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tvf", url.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let res = runAndCapture(process, useNullStdin: true)
        if res.status != 0 {
            let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pwdErr = classifyArchivePasswordError(
                status: res.status,
                stderr: msg,
                kind: kind,
                archiveName: url.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
            return .failure(FileOpError(message: msg.isEmpty ? "读取 TAR 归档失败" : msg))
        }

        return .success(parseTarOutput(String(decoding: res.stdout, as: UTF8.self), ignoreMacOSJunk: ignoreMacOSJunk))
    }

    private static func listTarEntriesAsync(
        in url: URL,
        ignoreMacOSJunk: Bool = false,
        kind: ArchiveKind? = nil,
        passwordProvided: Bool = false
    ) async -> Result<[ArchiveEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        let res = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tvf", url.path],
            environment: env,
            useNullStdin: true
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
            if let pwdErr = classifyArchivePasswordError(
                status: res.terminationStatus,
                stderr: msg,
                kind: kind,
                archiveName: url.lastPathComponent,
                passwordProvided: passwordProvided
            ) {
                return .failure(pwdErr)
            }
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

    private static func listRawRarEntries(
        in url: URL,
        password: String? = nil
    ) -> Result<[RawRarEntry], FileOpError> {
        guard let rarTool = availableRarTool() else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }
        let kind = archiveKind(for: url)
        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        switch rarTool {
        case .unar(let lsarPath, _):
            process.executableURL = URL(fileURLWithPath: lsarPath)
            var args = ["-j"]
            if let password, !password.isEmpty {
                args.append(contentsOf: ["-p", password])
            }
            args.append(url.standardizedFileURL.path)
            process.arguments = args
            let res = runAndCapture(process, useNullStdin: true)
            guard res.status == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let out = String(decoding: res.stdout, as: UTF8.self)
                if let pwdErr = classifyArchivePasswordError(
                    status: res.status,
                    stderr: msg,
                    stdout: out,
                    kind: kind,
                    archiveName: url.lastPathComponent,
                    passwordProvided: password != nil
                ) {
                    return .failure(pwdErr)
                }
                return .failure(FileOpError(message: msg.isEmpty ? "读取 RAR 归档失败" : msg))
            }
            return parseLsarJSON(res.stdout)

        case .sevenZZ(let path):
            process.executableURL = URL(fileURLWithPath: path)
            var args = ["l", "-slt", "-ba"]
            args.append(password.map { "-p\($0)" } ?? "-p-")
            args.append(url.path)
            process.arguments = args
            let res = runAndCapture(process, useNullStdin: true)
            guard res.status == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let out = String(decoding: res.stdout, as: UTF8.self)
                if let pwdErr = classifyArchivePasswordError(
                    status: res.status,
                    stderr: msg,
                    stdout: out,
                    kind: kind,
                    archiveName: url.lastPathComponent,
                    passwordProvided: password != nil
                ) {
                    return .failure(pwdErr)
                }
                return .failure(FileOpError(message: msg.isEmpty ? "读取 RAR 归档失败" : msg))
            }
            let text = String(decoding: res.stdout, as: UTF8.self)
            return .success(parseSevenZZListing(text))
        }
    }

    private static func listRawRarEntriesAsync(
        in url: URL,
        password: String? = nil
    ) async -> Result<[RawRarEntry], FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard let rarTool = availableRarTool() else {
            return .failure(FileOpError(message: missingRarToolMessage))
        }
        let kind = archiveKind(for: url)
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"

        switch rarTool {
        case .unar(let lsarPath, _):
            var args = ["-j"]
            if let password, !password.isEmpty {
                args.append(contentsOf: ["-p", password])
            }
            args.append(url.standardizedFileURL.path)
            let res = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: lsarPath),
                arguments: args,
                environment: env,
                useNullStdin: true
            )
            if res.cancelled || Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            guard res.launchError == nil, res.terminationStatus == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let out = String(decoding: res.stdout, as: UTF8.self)
                if let pwdErr = classifyArchivePasswordError(
                    status: res.terminationStatus,
                    stderr: msg,
                    stdout: out,
                    kind: kind,
                    archiveName: url.lastPathComponent,
                    passwordProvided: password != nil
                ) {
                    return .failure(pwdErr)
                }
                let fallback = res.launchError?.localizedDescription ?? ""
                let detail = msg.isEmpty ? fallback : msg
                return .failure(FileOpError(message: detail.isEmpty ? "读取 RAR 归档失败" : detail))
            }
            return parseLsarJSON(res.stdout)

        case .sevenZZ(let path):
            var args = ["l", "-slt", "-ba"]
            args.append(password.map { "-p\($0)" } ?? "-p-")
            args.append(url.path)
            let res = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: path),
                arguments: args,
                environment: env,
                useNullStdin: true
            )
            if res.cancelled || Task.isCancelled {
                return .failure(FileOpError(message: "任务已取消"))
            }
            guard res.launchError == nil, res.terminationStatus == 0 else {
                let msg = String(decoding: res.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let out = String(decoding: res.stdout, as: UTF8.self)
                if let pwdErr = classifyArchivePasswordError(
                    status: res.terminationStatus,
                    stderr: msg,
                    stdout: out,
                    kind: kind,
                    archiveName: url.lastPathComponent,
                    passwordProvided: password != nil
                ) {
                    return .failure(pwdErr)
                }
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

    private static func validateSafeRarExtraction(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) -> Result<Void, FileOpError> {
        let rawResult = listRawRarEntries(in: archiveURL, password: password)
        guard case .success(let rawEntries) = rawResult else {
            if case .failure(let err) = rawResult {
                return .failure(err)
            }
            return .failure(FileOpError(message: "拒绝解压：无法校验 RAR 归档内容"))
        }
        return validateRawRarEntries(rawEntries, destination: destination)
    }

    private static func validateSafeRarExtractionAsync(
        of archiveURL: URL,
        to destination: URL,
        password: String? = nil
    ) async -> Result<Void, FileOpError> {
        let rawResult = await listRawRarEntriesAsync(in: archiveURL, password: password)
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

    private static func listRarEntries(in url: URL, password: String? = nil) -> Result<[ArchiveEntry], FileOpError> {
        switch listRawRarEntries(in: url, password: password) {
        case .failure(let err):
            return .failure(err)
        case .success(let rawItems):
            return .success(convertRawRarEntries(rawItems))
        }
    }

    private static func listRarEntriesAsync(in url: URL, password: String? = nil) async -> Result<[ArchiveEntry], FileOpError> {
        switch await listRawRarEntriesAsync(in: url, password: password) {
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
