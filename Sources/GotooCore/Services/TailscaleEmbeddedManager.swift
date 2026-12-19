import Darwin
import Foundation

/// 管理内置 `gotoo-tsnet` 守护进程生命周期并通过 Unix Domain Socket 发起控制请求。
public final class TailscaleEmbeddedManager: @unchecked Sendable {

    public static let shared = TailscaleEmbeddedManager()

    private static let helperBinaryName = "gotoo-tsnet"
    private static let installedAppHelpersDirectoryURL = URL(
        fileURLWithPath: "/Applications/Gotoo.app/Contents/Helpers",
        isDirectory: true
    )
    private static let missingHelperErrorMessage = "未找到内置 gotoo-tsnet 服务程序，请重新构建并安装应用"

    static var defaultAllowDebugCurrentDirectoryFallback: Bool {
        #if DEBUG
            return true
        #else
            return false
        #endif
    }

    private let lock = NSLock()
    private var daemonProcess: Process?
    private var daemonStdinPipe: Pipe?
    private var activeSocketPath: String?
    private var activeHelperPath: String?

    public let stateRootURL: URL
    public let defaultSocketURL: URL

    public init(stateRootURL: URL? = nil) {
        let fm = FileManager.default
        let appSupport =
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let root =
            stateRootURL
            ?? appSupport
            .appendingPathComponent("Gotoo", isDirectory: true)
            .appendingPathComponent("tailscale", isDirectory: true)
        self.stateRootURL = root
        self.defaultSocketURL = root.appendingPathComponent("daemon.sock")
    }

    public static func discoverHelperBinaryPath() -> String? {
        discoverHelperBinaryPath(
            bundleURL: Bundle.main.bundleURL,
            executableURL: Bundle.main.executableURL,
            installedAppHelpersDirectoryURL: installedAppHelpersDirectoryURL,
            currentDirectoryURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            allowDebugCurrentDirectoryFallback: defaultAllowDebugCurrentDirectoryFallback
        )
    }

    static func discoverHelperBinaryPath(
        bundleURL: URL,
        executableURL: URL?,
        installedAppHelpersDirectoryURL: URL = TailscaleEmbeddedManager.installedAppHelpersDirectoryURL,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        allowDebugCurrentDirectoryFallback: Bool = defaultAllowDebugCurrentDirectoryFallback
    ) -> String? {
        let trustedDirectories = trustedHelperDirectories(
            bundleURL: bundleURL,
            executableURL: executableURL,
            installedAppHelpersDirectoryURL: installedAppHelpersDirectoryURL,
            currentDirectoryURL: currentDirectoryURL,
            allowDebugCurrentDirectoryFallback: allowDebugCurrentDirectoryFallback
        )

        for directoryURL in trustedDirectories {
            let candidateURL = directoryURL.appendingPathComponent(helperBinaryName)
            if let validatedPath = validateHelperBinaryPath(candidateURL.path, trustedDirectoryURL: directoryURL) {
                return validatedPath
            }
        }
        return nil
    }

    static func trustedHelperDirectories(
        bundleURL: URL = Bundle.main.bundleURL,
        executableURL: URL? = Bundle.main.executableURL,
        installedAppHelpersDirectoryURL: URL = TailscaleEmbeddedManager.installedAppHelpersDirectoryURL,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        allowDebugCurrentDirectoryFallback: Bool = defaultAllowDebugCurrentDirectoryFallback
    ) -> [URL] {
        var directories: [URL] = [
            bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        ]
        if let executableURL {
            directories.append(
                executableURL.deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Helpers", isDirectory: true)
            )
        }
        directories.append(installedAppHelpersDirectoryURL)
        if allowDebugCurrentDirectoryFallback {
            directories.append(currentDirectoryURL.appendingPathComponent(".build", isDirectory: true))
        }
        return directories
    }

    static func validateHelperBinaryPath(
        _ rawPath: String,
        trustedDirectories: [URL]? = nil
    ) -> String? {
        let directories = trustedDirectories ?? Self.trustedHelperDirectories()
        for directoryURL in directories {
            if let validatedPath = validateHelperBinaryPath(rawPath, trustedDirectoryURL: directoryURL) {
                return validatedPath
            }
        }
        return nil
    }

    static func validateHelperBinaryPath(_ rawPath: String, trustedDirectoryURL: URL) -> String? {
        guard !rawPath.isEmpty, !rawPath.contains("\0"), rawPath.hasPrefix("/") else {
            return nil
        }
        let candidateURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        guard candidateURL.lastPathComponent == helperBinaryName else {
            return nil
        }

        let fm = FileManager.default
        let trustedDirPath = trustedDirectoryURL.standardizedFileURL.path
        guard let dirAttrs = try? fm.attributesOfItem(atPath: trustedDirPath),
            (dirAttrs[.type] as? FileAttributeType) == .typeDirectory
        else {
            return nil
        }

        let resolvedTrustedDir = trustedDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let trustedPrefix = resolvedTrustedDir.hasSuffix("/") ? resolvedTrustedDir : resolvedTrustedDir + "/"
        let resolvedCandidate = candidateURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedCandidate.hasPrefix(trustedPrefix) else {
            return nil
        }
        guard isExecutableRegularFile(atPath: resolvedCandidate) else {
            return nil
        }
        return resolvedCandidate
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        let fm = FileManager.default
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard let attrs = try? fm.attributesOfItem(atPath: resolvedPath),
            (attrs[.type] as? FileAttributeType) == .typeRegular
        else {
            return false
        }
        return fm.isExecutableFile(atPath: resolvedPath)
    }

    public var isDaemonRunning: Bool {
        lock.withLock {
            daemonProcess?.isRunning == true
        }
    }

    public func fetchStatus() async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return TailscaleStatusSnapshot(
                state: .notInstalled,
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: nil,
                socketPath: defaultSocketURL.path
            )
        }

        let sockPath = defaultSocketURL.path
        if !isDaemonRunning && !FileManager.default.fileExists(atPath: sockPath) {
            return TailscaleStatusSnapshot(
                state: .stopped,
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helper,
                socketPath: sockPath
            )
        }

        return await requestStatus(method: "GET", path: "/v1/status", body: nil, helperPath: helper, socketPath: sockPath)
    }

    public func enable(
        hostname: String,
        controlURL: String,
        authKey: String?,
        tags: [String],
        enableOutbound: Bool
    ) async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return TailscaleStatusSnapshot(
                state: .error(Self.missingHelperErrorMessage),
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: nil,
                socketPath: defaultSocketURL.path
            )
        }

        if let errMsg = await ensureDaemonStarted(helperPath: helper) {
            return TailscaleStatusSnapshot(
                state: .error(errMsg),
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helper,
                socketPath: defaultSocketURL.path
            )
        }

        var payload: [String: Any] = [
            "hostname": hostname,
            "controlURL": controlURL,
            "tags": tags,
            "enableOutbound": enableOutbound,
        ]
        if let authKey = authKey?.trimmingCharacters(in: .whitespacesAndNewlines), !authKey.isEmpty {
            payload["authKey"] = authKey
        }
        let body = try? JSONSerialization.data(withJSONObject: payload)
        return await requestStatus(
            method: "POST",
            path: "/v1/up",
            body: body,
            helperPath: helper,
            socketPath: defaultSocketURL.path,
            timeoutSeconds: 8.0
        )
    }

    public func disable() async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return TailscaleStatusSnapshot(
                state: .stopped,
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: nil,
                socketPath: defaultSocketURL.path
            )
        }
        if !isDaemonRunning && !FileManager.default.fileExists(atPath: defaultSocketURL.path) {
            return TailscaleStatusSnapshot(
                state: .stopped,
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helper,
                socketPath: defaultSocketURL.path
            )
        }
        return await requestStatus(
            method: "POST",
            path: "/v1/down",
            body: Data("{}".utf8),
            helperPath: helper,
            socketPath: defaultSocketURL.path
        )
    }

    public func requestLogin() async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return await fetchStatus()
        }
        return await requestStatus(
            method: "POST",
            path: "/v1/login",
            body: Data("{}".utf8),
            helperPath: helper,
            socketPath: defaultSocketURL.path,
            timeoutSeconds: 8.0
        )
    }

    public func logout() async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return await fetchStatus()
        }
        return await requestStatus(
            method: "POST",
            path: "/v1/logout",
            body: Data("{}".utf8),
            helperPath: helper,
            socketPath: defaultSocketURL.path,
            timeoutSeconds: 8.0
        )
    }

    public func rename(hostname: String) async -> TailscaleStatusSnapshot {
        guard let helper = Self.discoverHelperBinaryPath() else {
            return await fetchStatus()
        }
        let body = try? JSONSerialization.data(withJSONObject: ["hostname": hostname])
        return await requestStatus(
            method: "POST",
            path: "/v1/rename",
            body: body,
            helperPath: helper,
            socketPath: defaultSocketURL.path,
            timeoutSeconds: 6.0
        )
    }

    public func ping(target: String) async -> (ok: Bool, summary: String) {
        let sockPath = defaultSocketURL.path
        guard isDaemonRunning || FileManager.default.fileExists(atPath: sockPath) else {
            return (false, "内置 Tailscale 服务未运行")
        }
        let body = try? JSONSerialization.data(withJSONObject: ["target": target])
        let res = await Self.performUnixHTTPRequestAsync(
            socketPath: sockPath,
            method: "POST",
            path: "/v1/ping",
            body: body,
            timeoutSeconds: 7.0
        )
        switch res {
        case .failure(let err):
            return (false, err.message)
        case .success(let (_, data)):
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return (false, "Ping 响应解析失败")
            }
            if let ok = obj["ok"] as? Bool, ok {
                let ms = obj["latencyMs"] as? Double ?? 0
                let endpoint = (obj["endpoint"] as? String) ?? ""
                let derp = (obj["derpRegion"] as? String) ?? ""
                let via = !endpoint.isEmpty ? "直连 \(endpoint)" : (!derp.isEmpty ? "中继 DERP(\(derp))" : "可达")
                return (true, String(format: "%.1f ms · %@", ms, via))
            }
            let errStr = (obj["error"] as? String) ?? "Ping 失败"
            return (false, errStr)
        }
    }

    public func shutdownSync() {
        let sockPath = defaultSocketURL.path
        if isDaemonRunning || FileManager.default.fileExists(atPath: sockPath) {
            _ = Self.performUnixHTTPRequest(
                socketPath: sockPath,
                method: "POST",
                path: "/v1/down",
                body: Data("{}".utf8),
                timeoutSeconds: 1.0
            )
        }
        lock.withLock {
            try? daemonStdinPipe?.fileHandleForWriting.close()
            daemonStdinPipe = nil
            if let proc = daemonProcess, proc.isRunning {
                proc.terminate()
            }
            daemonProcess = nil
            activeSocketPath = nil
        }
    }

    // MARK: - Daemon & Unix Socket Transport

    func ensureDaemonStarted(helperPath: String) async -> String? {
        let sockPath = defaultSocketURL.path
        let needLaunch: Bool = lock.withLock {
            if let proc = daemonProcess, proc.isRunning, activeSocketPath == sockPath {
                return false
            }
            return true
        }
        if !needLaunch {
            return nil
        }

        guard let validatedHelperPath = Self.validateHelperBinaryPath(helperPath) else {
            return Self.missingHelperErrorMessage
        }

        do {
            try FileManager.default.createDirectory(at: stateRootURL, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateRootURL.path)
        } catch {
            return UserFacingErrorMapper.map(error, action: "创建 Tailscale 状态目录").message
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: validatedHelperPath)
        proc.arguments = ["daemon", "--socket", sockPath, "--state-root", stateRootURL.path]

        let inPipe = Pipe()
        let outNull = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outNull
        proc.standardError = errPipe

        let errBox = LockedDataBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBox.append(chunk)
            }
        }
        defer {
            errPipe.fileHandleForReading.readabilityHandler = nil
        }

        do {
            try proc.run()
        } catch {
            return UserFacingErrorMapper.map(error, action: "启动内置 Tailscale 服务").message
        }

        lock.withLock {
            self.daemonProcess = proc
            self.daemonStdinPipe = inPipe
            self.activeSocketPath = sockPath
            self.activeHelperPath = validatedHelperPath
        }

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if Task.isCancelled {
                return "等待 gotoo-tsnet Unix Socket 就绪超时"
            }
            if !proc.isRunning {
                if errBox.snapshot().isEmpty {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                let errData = errBox.snapshot()
                let errStr =
                    String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return errStr.isEmpty ? "gotoo-tsnet 守护进程异常退出 (code \(proc.terminationStatus))" : errStr
            }
            if FileManager.default.fileExists(atPath: sockPath) {
                if case .success = await Self.performUnixHTTPRequestAsync(
                    socketPath: sockPath,
                    method: "GET",
                    path: "/v1/status",
                    body: nil,
                    timeoutSeconds: 1.0
                ) {
                    return nil
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return "等待 gotoo-tsnet Unix Socket 就绪超时"
    }

    private func requestStatus(
        method: String,
        path: String,
        body: Data?,
        helperPath: String,
        socketPath: String,
        timeoutSeconds: TimeInterval = 5.0
    ) async -> TailscaleStatusSnapshot {
        let res = await Self.performUnixHTTPRequestAsync(
            socketPath: socketPath,
            method: method,
            path: path,
            body: body,
            timeoutSeconds: timeoutSeconds
        )
        switch res {
        case .failure(let err):
            return TailscaleStatusSnapshot(
                state: .error(err.message),
                source: .embedded,
                cliPath: nil,
                tailnetName: nil,
                magicDNSSuffix: nil,
                selfNode: nil,
                peers: [],
                helperBinaryPath: helperPath,
                socketPath: socketPath
            )
        case .success(let (statusCode, data)):
            let snap = TailscaleService.parseEmbeddedStatusJSON(
                data,
                helperPath: helperPath,
                socketPath: socketPath
            )
            if statusCode >= 400, case .stopped = snap.state {
                let msg = String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)"
                return TailscaleStatusSnapshot(
                    state: .error(msg),
                    source: .embedded,
                    cliPath: nil,
                    tailnetName: nil,
                    magicDNSSuffix: nil,
                    selfNode: nil,
                    peers: [],
                    helperBinaryPath: helperPath,
                    socketPath: socketPath
                )
            }
            return snap
        }
    }

    static func performUnixHTTPRequestAsync(
        socketPath: String,
        method: String,
        path: String,
        body: Data?,
        timeoutSeconds: TimeInterval = 5.0
    ) async -> Result<(Int, Data), FileOpError> {
        await BlockingIOExecutor.run(qos: .utility) {
            performUnixHTTPRequest(
                socketPath: socketPath,
                method: method,
                path: path,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    static func performUnixHTTPRequest(
        socketPath: String,
        method: String,
        path: String,
        body: Data?,
        timeoutSeconds: TimeInterval = 5.0
    ) -> Result<(Int, Data), FileOpError> {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(FileOpError(message: "创建 Unix Socket 失败 (errno=\(errno))"))
        }
        defer { Darwin.close(fd) }

        let clampedSec = max(1, Int(ceil(timeoutSeconds)))
        var tv = timeval(tv_sec: clampedSec, tv_usec: 0)
        withUnsafePointer(to: &tv) { ptr in
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            return .failure(FileOpError(message: "Socket 路径过长"))
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            for (idx, byte) in pathBytes.enumerated() {
                rawBuf[idx] = UInt8(bitPattern: byte)
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            return .failure(FileOpError(message: "连接内置 Tailscale 服务失败 (errno=\(errno))"))
        }

        let payload = body ?? Data()
        var reqHeader = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
        if !payload.isEmpty || method == "POST" {
            reqHeader += "Content-Type: application/json\r\nContent-Length: \(payload.count)\r\n"
        }
        reqHeader += "\r\n"

        var fullReq = Data(reqHeader.utf8)
        fullReq.append(payload)

        let writeOK = fullReq.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return true }
            var sent = 0
            while sent < fullReq.count {
                let n = Darwin.write(fd, base.advanced(by: sent), fullReq.count - sent)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
        guard writeOK else {
            return .failure(FileOpError(message: "向内置 Tailscale 服务发送请求失败"))
        }

        var responseData = Data()
        var readBuf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(fd, &readBuf, readBuf.count)
            if n > 0 {
                responseData.append(readBuf, count: n)
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return .failure(FileOpError(message: "读取内置 Tailscale 响应超时或失败 (errno=\(errno))"))
            }
        }

        guard let headerEnd = responseData.range(of: Data("\r\n\r\n".utf8)) else {
            return .failure(FileOpError(message: "内置 Tailscale 服务返回格式无效"))
        }
        let headerText = String(data: responseData[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
        let firstLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let statusCode = (parts.count >= 2 ? Int(parts[1]) : nil) ?? 200
        let rawBody = responseData[headerEnd.upperBound...]

        if headerText.lowercased().contains("transfer-encoding: chunked") {
            return .success((statusCode, decodeChunkedBody(Data(rawBody))))
        }
        return .success((statusCode, Data(rawBody)))
    }

    private static func decodeChunkedBody(_ data: Data) -> Data {
        var out = Data()
        var idx = data.startIndex
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { break }
            let sizeLine =
                String(data: data[idx..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkSize = Int(sizeLine, radix: 16), chunkSize >= 0 else { break }
            idx = lineEnd.upperBound
            if chunkSize == 0 { break }
            guard let chunkEnd = data.index(idx, offsetBy: chunkSize, limitedBy: data.endIndex) else { break }
            out.append(data[idx..<chunkEnd])
            idx = chunkEnd
            if data[idx...].starts(with: crlf) {
                idx = data.index(idx, offsetBy: 2)
            }
        }
        return out
    }
}
