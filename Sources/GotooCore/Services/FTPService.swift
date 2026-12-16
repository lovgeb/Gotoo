import Darwin
import Foundation

/// 基于 macOS 系统 `/usr/bin/curl` 的应用内 FTP / FTPS 客户端服务（零第三方依赖），
/// 支持目录列表解析、流式下载/上传、断点续传（`-C -`）、无活动看门狗、暂停/恢复与目录管理。
public enum FTPService {

    public static let curlExecutablePath = "/usr/bin/curl"

    // MARK: - URL 与参数构造

    public static func buildFTPURL(
        config: ServerConnectionConfig,
        remotePath: String,
        ensureTrailingSlash: Bool = false
    ) -> URL? {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty,
            !host.hasPrefix("-"),
            !host.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" }),
            (1...65535).contains(config.port)
        else {
            return nil
        }

        let isImplicitFTPS = config.useTLS && config.port == 990
        let scheme = isImplicitFTPS ? "ftps" : "ftp"
        var normalized = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        if normalized.isEmpty {
            normalized = "/"
        }
        if !normalized.hasPrefix("/") {
            normalized = "/\(normalized)"
        }
        if ensureTrailingSlash && !normalized.hasSuffix("/") {
            normalized += "/"
        }

        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        let isDefaultPort = (isImplicitFTPS && config.port == 990) || (!isImplicitFTPS && config.port == 21)
        comps.port = isDefaultPort ? nil : config.port
        comps.path = normalized
        return comps.url
    }

    public static func validateFTPRemotePath(_ path: String) -> Result<String, FileOpError> {
        if path.contains("\n") || path.contains("\r") || path.contains("\0") {
            return .failure(FileOpError(message: "FTP 路径包含非法控制字符或换行符"))
        }
        if path.split(separator: "/").contains("..") {
            return .failure(FileOpError(message: "FTP 路径不允许 '..' 上级穿越段"))
        }
        var normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        if normalized.isEmpty {
            normalized = "/"
        }
        if !normalized.hasPrefix("/") {
            normalized = "/\(normalized)"
        }
        return .success(normalized)
    }

    public enum CurlOperation: Sendable, Equatable {
        case list
        case download(localPath: String, resume: Bool)
        case upload(localPath: String, resume: Bool)
        case quote([String])
    }

    public static func buildCurlFTPArguments(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        authConfigPath: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[String], FileOpError> {
        let normalizedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        let ensureSlash: Bool
        if case .list = operation {
            ensureSlash = true
        } else {
            ensureSlash = false
        }

        guard let targetURL = buildFTPURL(config: config, remotePath: normalizedPath, ensureTrailingSlash: ensureSlash) else {
            return .failure(FileOpError(message: "无效的 FTP 服务器地址或端口"))
        }

        var args: [String] = [
            "--fail",
            "--show-error",
            "--connect-timeout",
            "15",
        ]

        if config.useTLS {
            if config.port != 990 {
                args.append("--ssl-reqd")
            }
            if config.allowInsecureTLS {
                args.append("--insecure")
            }
        }

        if let route = tailscaleRoute,
            let socksHost = route.socksProxyHost,
            let socksPort = route.socksProxyPort
        {
            args.append(contentsOf: ["--socks5-hostname", "\(socksHost):\(socksPort)"])
        }

        if let authConfigPath, !authConfigPath.isEmpty {
            args.append(contentsOf: ["-K", authConfigPath])
        }

        switch operation {
        case .list:
            args.append(contentsOf: ["--silent", "--max-time", "30"])
            args.append(contentsOf: ["--", targetURL.absoluteString])
        case .download(let localPath, let resume):
            if resume {
                args.append(contentsOf: ["-C", "-"])
            }
            args.append(contentsOf: ["-o", localPath, "--", targetURL.absoluteString])
        case .upload(let localPath, let resume):
            args.append("--ftp-create-dirs")
            if resume {
                args.append(contentsOf: ["-C", "-"])
            }
            args.append(contentsOf: ["-T", localPath, "--", targetURL.absoluteString])
        case .quote(let commands):
            args.append(contentsOf: ["--silent", "--max-time", "30"])
            for cmd in commands {
                args.append(contentsOf: ["-Q", cmd])
            }
            let baseURL = buildFTPURL(config: config, remotePath: "/", ensureTrailingSlash: true) ?? targetURL
            args.append(contentsOf: ["--", baseURL.absoluteString])
        }

        return .success(args)
    }

    // MARK: - 列表与进度解析

    /// 解析 FTP `LIST` 输出（同时兼容 Unix 风格与 DOS/IIS 风格）。
    public static func parseFTPListing(
        _ output: String,
        config: ServerConnectionConfig,
        parentPath: String
    ) -> [FileEntry] {
        var entries: [FileEntry] = []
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

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("total ") { continue }

            if let entry = parseUnixListingLine(trimmed, config: config, base: base)
                ?? parseDOSListingLine(trimmed, config: config, base: base)
            {
                entries.append(entry)
            }
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func parseUnixListingLine(
        _ trimmed: String,
        config: ServerConnectionConfig,
        base: String
    ) -> FileEntry? {
        guard trimmed.hasPrefix("d") || trimmed.hasPrefix("-") || trimmed.hasPrefix("l") else {
            return nil
        }
        let parts = trimmed.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 9 else { return nil }
        let rawName = String(parts[8])
        let isSymlink = trimmed.hasPrefix("l")
        let name: String
        if isSymlink, let arrowRange = rawName.range(of: " -> ") {
            name = String(rawName[..<arrowRange.lowerBound])
        } else {
            name = rawName
        }
        if name == "." || name == ".." || name.isEmpty { return nil }
        let isDir = trimmed.hasPrefix("d")
        let sizeVal = Int64(parts[4])
        let modDate = parseUnixDate(month: String(parts[5]), day: String(parts[6]), timeOrYear: String(parts[7]))
        let fullRemote = "\(base)/\(name)"
        guard let url = buildFTPURL(config: config, remotePath: fullRemote, ensureTrailingSlash: isDir) else {
            return nil
        }
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDir,
            isSymlink: isSymlink,
            fileSize: isDir ? nil : sizeVal,
            modificationDate: modDate,
            isRemote: true
        )
    }

    private static func parseDOSListingLine(
        _ trimmed: String,
        config: ServerConnectionConfig,
        base: String
    ) -> FileEntry? {
        let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 4 else { return nil }
        let dateToken = String(parts[0])
        guard dateToken.contains("-") || dateToken.contains("/") else { return nil }
        let sizeOrDir = String(parts[2])
        let name = String(parts[3]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let isDir = sizeOrDir.caseInsensitiveCompare("<DIR>") == .orderedSame
        let sizeVal = isDir ? nil : Int64(sizeOrDir)
        if !isDir && sizeVal == nil { return nil }
        let modDate = parseDOSDate(date: dateToken, time: String(parts[1]))
        let fullRemote = "\(base)/\(name)"
        guard let url = buildFTPURL(config: config, remotePath: fullRemote, ensureTrailingSlash: isDir) else {
            return nil
        }
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDir,
            isSymlink: false,
            fileSize: sizeVal,
            modificationDate: modDate,
            isRemote: true
        )
    }

    private static let unixDateWithTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d HH:mm"
        return f
    }()

    private static let unixDateWithYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d"
        return f
    }()

    private static let dosDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd-yy hh:mma"
        return f
    }()

    private static func parseUnixDate(month: String, day: String, timeOrYear: String) -> Date? {
        if timeOrYear.contains(":") {
            let year = Calendar.current.component(.year, from: Date())
            return unixDateWithTimeFormatter.date(from: "\(year) \(month) \(day) \(timeOrYear)")
        }
        return unixDateWithYearFormatter.date(from: "\(timeOrYear) \(month) \(day)")
    }

    private static func parseDOSDate(date: String, time: String) -> Date? {
        dosDateFormatter.date(from: "\(date) \(time)")
    }

    /// 解析 `/usr/bin/curl` 进度表格行：
    /// ` 42  100M   42 42.0M    0     0  10.5M      0  0:00:09  0:00:04  0:00:05 10.5M`
    public static func parseCurlProgress(
        from chunk: String,
        isUpload: Bool,
        knownTotalBytes: Int64 = 0
    ) -> SFTPProgressParser.Sample? {
        let cleaned = SFTPProgressParser.stripANSIEscapes(chunk)
        let segments = cleaned.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        var latest: SFTPProgressParser.Sample?
        for raw in segments {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard tokens.count >= 6,
                let totalPct = Int(tokens[0]),
                (0...100).contains(totalPct)
            else { continue }

            let totalToken = String(tokens[1])
            let transferredToken = isUpload ? String(tokens[5]) : String(tokens[3])
            guard let transferred = SFTPProgressParser.parseHumanByteSize(transferredToken) else { continue }
            let parsedTotal = SFTPProgressParser.parseHumanByteSize(totalToken) ?? 0
            let effectiveTotal = max(knownTotalBytes, parsedTotal, transferred)
            let fraction: Double
            if effectiveTotal > 0 {
                fraction = min(1.0, max(0.0, Double(transferred) / Double(effectiveTotal)))
            } else {
                fraction = min(1.0, max(0.0, Double(totalPct) / 100.0))
            }
            latest = SFTPProgressParser.Sample(
                fraction: fraction,
                transferredBytes: transferred,
                estimatedTotalBytes: effectiveTotal
            )
        }
        return latest
    }

    // MARK: - 远程操作实现

    public static func listFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[FileEntry], FileOpError> {
        let normalizedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        let res = runCurlCommand(
            config: config,
            remotePath: normalizedPath,
            operation: .list,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 30
        )
        return res.map { output in
            parseFTPListing(output, config: config, parentPath: normalizedPath)
        }
    }

    public static func downloadFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        do {
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "创建下载目标目录"))
        }

        let res = runCurlTransferResumable(
            config: config,
            remotePath: remotePath,
            localURL: localURL,
            isUpload: false,
            password: password,
            tailscaleRoute: tailscaleRoute,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )

        if case .success = res {
            let sourceURL = buildFTPURL(config: config, remotePath: remotePath)
            if case .failure(let quarantineError) = FileQuarantine.apply(to: localURL, sourceURL: sourceURL) {
                return .failure(quarantineError)
            }
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, finalSize, finalSize)
        }
        return res
    }

    public static func uploadFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "本地文件不存在：\(localURL.lastPathComponent)"))
        }
        let totalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let res = runCurlTransferResumable(
            config: config,
            remotePath: remotePath,
            localURL: localURL,
            isUpload: true,
            password: password,
            tailscaleRoute: tailscaleRoute,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
        if case .success = res {
            onProgress?(1.0, totalSize, totalSize)
        }
        return res
    }

    public static func createFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = false
    ) -> OpResult {
        guard case .success(let normalized) = validateFTPRemotePath(remotePath) else {
            return .failure(FileOpError(message: "FTP 路径包含非法字符"))
        }
        let cmd = allowExisting ? "*MKD \(normalized)" : "MKD \(normalized)"
        return runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote([cmd]),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 25
        ).map { _ in () }
    }

    public static func renameFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let normFrom) = validateFTPRemotePath(fromPath),
            case .success(let normTo) = validateFTPRemotePath(toPath)
        else {
            return .failure(FileOpError(message: "FTP 路径包含非法字符"))
        }
        return runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote(["RNFR \(normFrom)", "RNTO \(normTo)"]),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 25
        ).map { _ in () }
    }

    public static func deleteFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        guard case .success(let normalized) = validateFTPRemotePath(remotePath) else {
            return .failure(FileOpError(message: "FTP 路径包含非法字符"))
        }
        guard normalized != "/" else {
            return .failure(FileOpError(message: "拒绝删除 FTP 根目录"))
        }
        if !isDirectory || isSymlink {
            return runCurlCommand(
                config: config,
                remotePath: "/",
                operation: .quote(["DELE \(normalized)"]),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: 25
            ).map { _ in () }
        }

        var commands: [String] = []
        var visited = Set<String>()

        func walk(_ dirPath: String) -> FileOpError? {
            if isCancelled() {
                return FileOpError(message: "FTP 删除已取消")
            }
            guard visited.insert(dirPath).inserted else { return nil }
            let listRes = listFTP(config: config, remotePath: dirPath, password: password, tailscaleRoute: tailscaleRoute)
            guard case .success(let children) = listRes else {
                if case .failure(let err) = listRes { return err }
                return FileOpError(message: "读取 FTP 目录失败")
            }
            for child in children {
                if isCancelled() {
                    return FileOpError(message: "FTP 删除已取消")
                }
                let childPath = dirPath == "/" ? "/\(child.name)" : "\(dirPath)/\(child.name)"
                guard case .success(let validChild) = validateFTPRemotePath(childPath) else {
                    return FileOpError(message: "检测到非法 FTP 子路径：\(child.name)")
                }
                if child.isDirectory && !child.isSymlink {
                    if let err = walk(validChild) {
                        return err
                    }
                } else {
                    commands.append("DELE \(validChild)")
                }
            }
            commands.append("RMD \(dirPath)")
            return nil
        }

        if let err = walk(normalized) {
            return .failure(err)
        }
        guard !commands.isEmpty else { return .success(()) }
        return runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote(commands),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 90
        ).map { _ in () }
    }

    // MARK: - 内部执行器

    private static func writeAuthConfigFile(
        username: String,
        password: String?
    ) -> (dirURL: URL, configPath: String)? {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else { return nil }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let fileURL = dir.appendingPathComponent("auth.cfg")
            let escapedUser = escapeCurlConfigValue(cleanUser)
            let escapedPass = escapeCurlConfigValue(password ?? "")
            let content = "user = \"\(escapedUser):\(escapedPass)\"\n"
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return (dir, fileURL.path)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private static func escapeCurlConfigValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func runCurlCommand(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutSeconds: TimeInterval
    ) -> Result<String, FileOpError> {
        let authFile = writeAuthConfigFile(username: config.username, password: password)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let args: [String]
        switch buildCurlFTPArguments(
            config: config,
            remotePath: remotePath,
            operation: operation,
            authConfigPath: authFile?.configPath,
            tailscaleRoute: tailscaleRoute
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(err)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: curlExecutablePath)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = LockedDataBuffer()
        let errBox = LockedDataBuffer()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { outBox.append(chunk) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errBox.append(chunk) }
        }

        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in sem.signal() }

        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
        }

        do {
            try process.run()
            if sem.wait(timeout: .now() + max(5.0, timeoutSeconds)) == .timedOut {
                process.terminate()
                _ = sem.wait(timeout: .now() + 1.0)
                return .failure(FileOpError(message: "FTP 操作超时，请检查网络连接或服务器响应"))
            }
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            outBox.append((try? outPipe.fileHandleForReading.readToEnd()) ?? Data())
            errBox.append((try? errPipe.fileHandleForReading.readToEnd()) ?? Data())

            let output = String(data: outBox.snapshot(), encoding: .utf8) ?? ""
            let errText = String(data: errBox.snapshot(), encoding: .utf8) ?? ""
            if process.terminationStatus != 0 {
                return .failure(FileOpError(message: friendlyFTPErrorMessage(from: errText, fallback: "FTP 操作失败")))
            }
            return .success(output)
        } catch {
            return .failure(FileOpError.from(error, action: "执行 FTP 操作"))
        }
    }

    private static func runCurlTransferResumable(
        config: ServerConnectionConfig,
        remotePath: String,
        localURL: URL,
        isUpload: Bool,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        inactivityTimeout: TimeInterval,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        waitIfPaused: @Sendable () -> Bool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onProcessCreated: (@Sendable (Process) -> Void)?
    ) -> OpResult {
        let authFile = writeAuthConfigFile(username: config.username, password: password)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let knownTotalBytes: Int64 =
            isUpload
            ? ((try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0)
            : 0

        while true {
            if isCancelled() {
                return .failure(FileOpError(message: "任务已取消"))
            }
            if !waitIfPaused() || isCancelled() {
                return .failure(FileOpError(message: "任务已取消"))
            }

            let operation: CurlOperation =
                isUpload
                ? .upload(localPath: localURL.path, resume: true)
                : .download(localPath: localURL.path, resume: true)
            let args: [String]
            switch buildCurlFTPArguments(
                config: config,
                remotePath: remotePath,
                operation: operation,
                authConfigPath: authFile?.configPath,
                tailscaleRoute: tailscaleRoute
            ) {
            case .success(let built): args = built
            case .failure(let err): return .failure(err)
            }

            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1
            var ws = winsize(ws_row: 24, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
            let usePTY = (openpty(&masterFD, &slaveFD, nil, nil, &ws) == 0)
            let fallbackErrPipe = usePTY ? nil : Pipe()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: curlExecutablePath)
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice

            let masterHandle: FileHandle
            let slaveHandle: FileHandle?
            if usePTY {
                masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
                slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)
                process.standardError = slaveHandle
            } else {
                let pipe = fallbackErrPipe ?? Pipe()
                masterHandle = pipe.fileHandleForReading
                slaveHandle = nil
                process.standardError = pipe
            }

            let watchdog = TransferInactivityWatchdog(inactivityTimeout: inactivityTimeout)
            let errBox = LockedDataBuffer()
            let readFD = masterHandle.fileDescriptor
            let readDoneSem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let n = Darwin.read(readFD, &buffer, buffer.count)
                    if n <= 0 {
                        if n < 0 && errno == EINTR { continue }
                        break
                    }
                    let chunk = Data(bytes: buffer, count: n)
                    errBox.append(chunk)
                    if let text = String(data: chunk, encoding: .utf8),
                        let sample = parseCurlProgress(from: text, isUpload: isUpload, knownTotalBytes: knownTotalBytes)
                    {
                        watchdog.recordBytes(sample.transferredBytes)
                        onProgress?(sample.fraction, sample.transferredBytes, sample.estimatedTotalBytes)
                    }
                }
                readDoneSem.signal()
            }

            let finishSem = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finishSem.signal() }

            do {
                onProcessCreated?(process)
                try process.run()
                if let slaveHandle {
                    try? slaveHandle.close()
                }
            } catch {
                try? masterHandle.close()
                if let slaveHandle {
                    try? slaveHandle.close()
                }
                return .failure(FileOpError.from(error, action: "启动 FTP 传输"))
            }

            var timedOut = false
            var wasPaused = false
            while finishSem.wait(timeout: .now() + 0.5) == .timedOut {
                if isCancelled() {
                    process.terminate()
                    _ = finishSem.wait(timeout: .now() + 1.0)
                    break
                }
                let pausedNow = isPaused()
                if pausedNow && !wasPaused {
                    wasPaused = true
                    watchdog.pause()
                    process.terminate()
                    _ = finishSem.wait(timeout: .now() + 1.0)
                    break
                } else if !pausedNow && wasPaused {
                    wasPaused = false
                    watchdog.resume()
                }
                if !isUpload,
                    let localSize = try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64,
                    localSize > 0
                {
                    watchdog.recordBytes(localSize)
                }
                if watchdog.hasTimedOut() {
                    timedOut = true
                    process.terminate()
                    _ = finishSem.wait(timeout: .now() + 1.0)
                    break
                }
            }

            _ = readDoneSem.wait(timeout: .now() + 1.0)
            try? masterHandle.close()

            if isCancelled() {
                return .failure(FileOpError(message: "任务已取消"))
            }
            if isPaused() {
                continue
            }
            if timedOut {
                return .failure(FileOpError(message: "FTP 传输无响应超时（长时间无数据传输）"))
            }
            if process.terminationStatus == 0 {
                return .success(())
            }
            let errText = String(data: errBox.snapshot(), encoding: .utf8) ?? ""
            return .failure(FileOpError(message: friendlyFTPErrorMessage(from: errText, fallback: "FTP 传输失败")))
        }
    }

    public static func friendlyFTPErrorMessage(from rawError: String, fallback: String) -> String {
        let cleaned =
            SFTPProgressParser.stripANSIEscapes(rawError)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.lowercased().contains("curl:") || $0.lowercased().contains("error") }
            .last ?? rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        let lower = cleaned.lowercased()
        if lower.contains("67") || lower.contains("access denied") || lower.contains("login denied") {
            return "FTP 登录认证失败：请检查用户名或密码"
        }
        if lower.contains("could not resolve host") {
            return "无法解析 FTP 主机地址"
        }
        if lower.contains("failed to connect") || lower.contains("connection refused") {
            return "无法连接到 FTP 服务器（端口未开放或服务未启动）"
        }
        if lower.contains("ssl") || lower.contains("certificate") {
            return "FTPS TLS 证书校验失败（如使用自签名证书请勾选允许不安全 TLS）"
        }
        return cleaned
    }
}
