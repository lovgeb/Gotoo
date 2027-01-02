import AppKit
import Darwin
import Foundation
import GotooAI
import os

/// 系统钥匙串凭据读写（远程服务器密码绝不写入 JSON）。
public enum KeychainHelper {
    static let service = "com.gotoo.app.server"

    @discardableResult
    public static func savePassword(_ password: String, account: String) -> Bool {
        KeychainStore.save(password, service: service, account: account)
    }

    public static func loadPassword(account: String) -> String? {
        KeychainStore.load(service: service, account: account)
    }

    public static func deletePassword(account: String) {
        KeychainStore.delete(service: service, account: account)
    }

    public static func proxyPasswordAccount(for serverID: UUID) -> String {
        "\(serverID.uuidString):proxy-password"
    }

    @discardableResult
    public static func saveProxyPassword(_ password: String, for serverID: UUID) -> Bool {
        saveProxyPassword(password, for: serverID, backend: .live)
    }

    public static func loadProxyPassword(for serverID: UUID) -> String? {
        loadProxyPassword(for: serverID, backend: .live)
    }

    public static func deleteProxyPassword(for serverID: UUID) {
        deleteProxyPassword(for: serverID, backend: .live)
    }

    @discardableResult
    internal static func saveProxyPassword(
        _ password: String,
        for serverID: UUID,
        backend: KeychainStore.Backend
    ) -> Bool {
        KeychainStore.save(
            password,
            service: service,
            account: proxyPasswordAccount(for: serverID),
            backend: backend
        )
    }

    internal static func loadProxyPassword(
        for serverID: UUID,
        backend: KeychainStore.Backend
    ) -> String? {
        KeychainStore.load(
            service: service,
            account: proxyPasswordAccount(for: serverID),
            backend: backend
        )
    }

    internal static func deleteProxyPassword(
        for serverID: UUID,
        backend: KeychainStore.Backend
    ) {
        KeychainStore.delete(
            service: service,
            account: proxyPasswordAccount(for: serverID),
            backend: backend
        )
    }
}

/// Target scope for recursive remote permission and ownership operations.
public enum RemoteRecursiveScope: String, CaseIterable, Sendable, Equatable, Hashable {
    case all
    case filesOnly
    case directoriesOnly
}

/// 远程存储与网络盘服务：纯 Swift WebDAV PROPFIND + OpenSSH ControlMaster SFTP + curl FTP/FTPS + SMB 系统挂载。
public enum NetworkService {

    // MARK: - WebDAV HTTP 请求与解析

    public static func buildWebDAVURL(
        config: ServerConnectionConfig,
        remotePath: String,
        ensureTrailingSlash: Bool = false
    ) -> URL? {
        let scheme = config.useTLS ? "https" : "http"
        var normalized = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { normalized = "/" }
        if !normalized.hasPrefix("/") { normalized = "/\(normalized)" }
        if ensureTrailingSlash && !normalized.hasSuffix("/") {
            normalized += "/"
        }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = config.host
        let isDefaultPort = (config.useTLS && config.port == 443) || (!config.useTLS && config.port == 80)
        comps.port = isDefaultPort ? nil : config.port
        comps.path = normalized
        return comps.url
    }

    public static func makeWebDAVRequest(
        method: String,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutInterval: TimeInterval = 20,
        ensureTrailingSlash: Bool = false
    ) -> URLRequest? {
        guard let url = buildWebDAVURL(config: config, remotePath: remotePath, ensureTrailingSlash: ensureTrailingSlash) else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = method
        if !config.username.isEmpty {
            let token = Data("\(config.username):\(password ?? "")".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = body
        return request
    }

    internal static func makeWebDAVConfiguration(
        config: ServerConnectionConfig? = nil,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutInterval: TimeInterval,
        maxConnectionsPerHost: Int = 6,
        proxyPassword: String? = nil
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        let effectiveTimeout =
            config?.connectTimeoutSeconds.map { TimeInterval(max(1, min(300, $0))) } ?? timeoutInterval
        cfg.timeoutIntervalForRequest = effectiveTimeout
        cfg.timeoutIntervalForResource = max(60, effectiveTimeout * 4)
        let effectiveMaxConnections: Int
        if let serverCap = config?.effectiveMaxConcurrentTransfers {
            effectiveMaxConnections = max(1, min(maxConnectionsPerHost, serverCap))
        } else {
            effectiveMaxConnections = max(1, maxConnectionsPerHost)
        }
        cfg.httpMaximumConnectionsPerHost = effectiveMaxConnections
        if let route = tailscaleRoute,
            let proxyHost = route.httpProxyHost,
            let proxyPort = route.httpProxyPort
        {
            var proxyDict: [AnyHashable: Any] = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: proxyHost,
                kCFNetworkProxiesHTTPPort as String: proxyPort,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: proxyHost,
                kCFNetworkProxiesHTTPSPort as String: proxyPort,
            ]
            if let proxyUsername = route.proxyUsername, !proxyUsername.isEmpty,
                let proxyPassword = route.proxyPassword, !proxyPassword.isEmpty
            {
                proxyDict[kCFProxyUsernameKey as String] = proxyUsername
                proxyDict[kCFProxyPasswordKey as String] = proxyPassword
            }
            cfg.connectionProxyDictionary = proxyDict
        } else if let customProxy = config?.activeCustomProxy,
            case .success(let validProxy) = customProxy.validated()
        {
            var proxyDict: [AnyHashable: Any] = [:]
            switch validProxy.mode {
            case .none:
                break
            case .http:
                proxyDict[kCFNetworkProxiesHTTPEnable as String] = 1
                proxyDict[kCFNetworkProxiesHTTPProxy as String] = validProxy.host
                proxyDict[kCFNetworkProxiesHTTPPort as String] = validProxy.port
                proxyDict[kCFNetworkProxiesHTTPSEnable as String] = 1
                proxyDict[kCFNetworkProxiesHTTPSProxy as String] = validProxy.host
                proxyDict[kCFNetworkProxiesHTTPSPort as String] = validProxy.port
            case .socks5:
                proxyDict[kCFNetworkProxiesSOCKSEnable as String] = 1
                proxyDict[kCFNetworkProxiesSOCKSProxy as String] = validProxy.host
                proxyDict[kCFNetworkProxiesSOCKSPort as String] = validProxy.port
            }
            if !proxyDict.isEmpty {
                if let user = validProxy.username, !user.isEmpty {
                    proxyDict[kCFProxyUsernameKey as String] = user
                    if let pwd = proxyPassword, !pwd.isEmpty {
                        proxyDict[kCFProxyPasswordKey as String] = pwd
                    }
                }
                cfg.connectionProxyDictionary = proxyDict
            }
        }
        return cfg
    }

    public static func invalidateWebDAVSessions(for config: ServerConnectionConfig) {
        WebDAVSessionPool.shared.invalidate(for: config)
    }

    public static func invalidateWebDAVProxySessions() {
        WebDAVSessionPool.shared.invalidateProxySessions()
    }

    internal static func performWebDAVDataRequest(
        _ request: URLRequest,
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?,
        sessionPool: WebDAVSessionPool = .shared
    ) async throws -> (Data, URLResponse) {
        let method = request.httpMethod ?? "GET"
        let requestPath = request.url?.path ?? "/"
        let hostLabel = config.port == 443 || config.port == 80 ? config.host : "\(config.host):\(config.port)"
        ProtocolTranscriptStore.shared.record(
            protocolKind: .webdav,
            direction: .command,
            host: hostLabel,
            message: "\(method) \(requestPath)"
        )
        let lease = sessionPool.acquire(config: config, tailscaleRoute: tailscaleRoute)
        defer { sessionPool.release(lease) }
        do {
            let (data, response) = try await lease.session.data(for: request)
            if let http = response as? HTTPURLResponse {
                let isSuccess = (200...299).contains(http.statusCode)
                ProtocolTranscriptStore.shared.record(
                    protocolKind: .webdav,
                    direction: isSuccess ? .response : .error,
                    host: hostLabel,
                    message: "HTTP \(http.statusCode) (\(data.count) bytes) \(method) \(requestPath)"
                )
            }
            return (data, response)
        } catch {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .webdav,
                direction: .error,
                host: hostLabel,
                message: "\(method) \(requestPath) failed: \(error.localizedDescription)"
            )
            throw error
        }
    }

    public static func listWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> Result<[FileEntry], FileOpError> {
        await listWebDAV(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            sessionPool: .shared
        )
    }

    internal static func listWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        sessionPool: WebDAVSessionPool
    ) async -> Result<[FileEntry], FileOpError> {
        let propBody = Data(
            """
            <?xml version="1.0" encoding="utf-8" ?>
            <D:propfind xmlns:D="DAV:">
              <D:prop>
                <D:displayname/>
                <D:getcontentlength/>
                <D:getlastmodified/>
                <D:resourcetype/>
              </D:prop>
            </D:propfind>
            """.utf8)
        guard
            let request = makeWebDAVRequest(
                method: "PROPFIND",
                config: config,
                remotePath: remotePath,
                password: password,
                headers: [
                    "Depth": "1",
                    "Content-Type": "application/xml; charset=utf-8",
                ],
                body: propBody,
                ensureTrailingSlash: true
            ), let url = request.url
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }

        do {
            let (data, response) = try await performWebDAVDataRequest(
                request,
                config: config,
                tailscaleRoute: tailscaleRoute,
                sessionPool: sessionPool
            )
            if let http = response as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    return .failure(FileOpError(message: "WebDAV 响应错误：HTTP \(http.statusCode)"))
                }
                if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
                    contentType.contains("text/html")
                {
                    return .failure(FileOpError(message: "WebDAV 返回了 HTML 登录页而非目录 XML，请检查认证信息"))
                }
            }
            let parser = WebDAVXMLParser(baseURL: url)
            guard let entries = parser.parseStrict(data: data) else {
                return .failure(FileOpError(message: "WebDAV 响应不是有效的 XML 目录列表"))
            }
            return .success(entries)
        } catch {
            return .failure(FileOpError.from(error, action: "读取远程目录"))
        }
    }

    public static func downloadWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        await downloadWebDAVStreamingAsync(
            config: config,
            remotePath: remotePath,
            password: password,
            to: localURL,
            tailscaleRoute: tailscaleRoute
        )
    }

    public static func downloadWebDAVStreamingAsync(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        await downloadWebDAVStreamingAsync(
            config: config,
            remotePath: remotePath,
            password: password,
            to: localURL,
            tailscaleRoute: tailscaleRoute,
            sessionPool: .shared,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    internal static func downloadWebDAVStreamingAsync(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to localURL: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        sessionPool: WebDAVSessionPool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        guard let request = makeWebDAVRequest(method: "GET", config: config, remotePath: remotePath, password: password, timeoutInterval: 120) else {
            return .failure(FileOpError(message: "Invalid WebDAV URL"))
        }
        let lease = sessionPool.acquire(config: config, tailscaleRoute: tailscaleRoute)
        let preserveModificationDate = config.effectiveTransferMetadataPolicy().preserveTimestamps
        let taskBox = LockedURLSessionTaskBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = lease.session.dataTask(with: request)
                lease.delegate.registerDownloadTask(
                    task.taskIdentifier,
                    destinationURL: localURL,
                    preserveModificationDate: preserveModificationDate,
                    onProgress: onProgress,
                    onComplete: { res in
                        sessionPool.release(lease)
                        continuation.resume(returning: res)
                    }
                )
                task.resume()
                onTaskCreated?(task)
                taskBox.bind(task)
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    public struct WebDAVDownloadItem: Sendable, Hashable {
        public let remotePath: String
        public let localURL: URL
        public let byteSize: Int64

        public init(remotePath: String, localURL: URL, byteSize: Int64 = 0) {
            self.remotePath = remotePath
            self.localURL = localURL
            self.byteSize = max(0, byteSize)
        }
    }

    public static func downloadWebDAVBatch(
        items: [WebDAVDownloadItem],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> OpResult {
        await downloadWebDAVBatch(
            items: items,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            sessionPool: .shared,
            onProgress: onProgress
        )
    }

    internal static func downloadWebDAVBatch(
        items: [WebDAVDownloadItem],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        sessionPool: WebDAVSessionPool,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        guard !items.isEmpty else {
            return .success(())
        }
        if Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }

        let concurrencyLimit = max(1, min(maxConcurrency, items.count))
        let aggregator = BatchTransferProgressAggregator(itemSizes: items.map(\.byteSize), onProgress: onProgress)
        let activeTasks = ActiveTransferRegistry<Int, URLSessionTask>.makeURLSessionTaskRegistry()

        if let taskItem {
            activeTasks.bind(to: taskItem)
        }

        var firstFailure: (index: Int, error: FileOpError)?
        var nextIndex = 0

        await withTaskGroup(of: (Int, OpResult).self) { group in
            func waitWhilePaused() async -> Bool {
                guard let taskItem else { return !Task.isCancelled && isCancelled?() != true }
                while taskItem.isPaused && !taskItem.isCancelled && isCancelled?() != true && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return !taskItem.isCancelled && isCancelled?() != true && !Task.isCancelled
            }

            func enqueueOne(into group: inout TaskGroup<(Int, OpResult)>, index idx: Int) {
                let item = items[idx]
                group.addTask {
                    if Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true {
                        return (
                            idx,
                            .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                        )
                    }
                    let taskIDBox = LockedIntBox()
                    let res = await downloadWebDAVStreamingAsync(
                        config: config,
                        remotePath: item.remotePath,
                        password: password,
                        to: item.localURL,
                        tailscaleRoute: tailscaleRoute,
                        sessionPool: sessionPool,
                        onProgress: { _, done, expected in
                            aggregator.update(index: idx, bytesSent: done, expectedBytes: expected)
                        },
                        onTaskCreated: { urlTask in
                            taskIDBox.set(urlTask.taskIdentifier)
                            activeTasks.register(urlTask, key: urlTask.taskIdentifier)
                            onTaskCreated?(urlTask)
                        }
                    )
                    if let id = taskIDBox.value {
                        activeTasks.unregister(key: id)
                    }
                    if case .success = res {
                        aggregator.markCompleted(index: idx)
                    }
                    return (idx, res)
                }
            }

            while nextIndex < concurrencyLimit && firstFailure == nil && !Task.isCancelled && isCancelled?() != true && taskItem?.isCancelled != true {
                guard await waitWhilePaused() else { break }
                if firstFailure != nil || Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true {
                    break
                }
                enqueueOne(into: &group, index: nextIndex)
                nextIndex += 1
            }

            while let (idx, res) = await group.next() {
                if case .failure(let err) = res {
                    if firstFailure == nil && !Task.isCancelled && isCancelled?() != true && taskItem?.isCancelled != true {
                        firstFailure = (idx, err)
                        activeTasks.cancelAll()
                        group.cancelAll()
                    }
                } else if nextIndex < items.count && firstFailure == nil && !Task.isCancelled && isCancelled?() != true && taskItem?.isCancelled != true {
                    if await waitWhilePaused(), firstFailure == nil, !Task.isCancelled, isCancelled?() != true, taskItem?.isCancelled != true {
                        enqueueOne(into: &group, index: nextIndex)
                        nextIndex += 1
                    }
                }
            }
        }

        if Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        if let failure = firstFailure {
            let item = items[failure.index]
            let entry = TaskQueue.TaskErrorEntry(
                itemName: item.localURL.lastPathComponent,
                sourcePath: item.remotePath,
                message: failure.error.message
            )
            taskItem?.stagedErrorEntries = [entry]
            return .failure(FileOpError(message: "\(item.localURL.lastPathComponent): \(failure.error.message)"))
        }
        aggregator.finishAll()
        return .success(())
    }

    public static func downloadWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to destinationDir: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        await downloadWebDAVDirectory(
            config: config,
            remotePath: remotePath,
            password: password,
            to: destinationDir,
            tailscaleRoute: tailscaleRoute,
            sessionPool: .shared,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            isCancelled: isCancelled,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    internal static func downloadWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        to destinationDir: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        sessionPool: WebDAVSessionPool,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        } catch {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: GotooL10n.text("transfer.action.createDownloadDir", defaultValue: "Create download folder")
                )
            )
        }

        func isTraversalCancelled() -> Bool {
            Task.isCancelled || isCancelled() || taskItem?.isCancelled == true
        }

        func waitWhilePaused() async -> Bool {
            guard let taskItem else { return !isTraversalCancelled() }
            while taskItem.isPaused && !isTraversalCancelled() {
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !isTraversalCancelled()
        }

        func normalizeRemoteDir(_ path: String) -> String {
            path.hasSuffix("/") && path != "/" ? String(path.dropLast()) : path
        }

        if isTraversalCancelled() {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                )
            )
        }

        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules(for: config)
        let traversalConcurrency = max(1, min(maxConcurrency, 4))
        let normalizedRoot = normalizeRemoteDir(remotePath)
        var visitedPaths: Set<String> = [normalizedRoot]
        var pendingDirs: [(remoteDir: String, relativeSegments: [String])] = [(normalizedRoot, [])]
        var pendingHead = 0
        var downloadItems: [WebDAVDownloadItem] = []
        var traversalError: FileOpError?

        await withTaskGroup(of: (String, [String], Result<[FileEntry], FileOpError>).self) { group in
            var inFlight = 0

            func enqueuePending(into group: inout TaskGroup<(String, [String], Result<[FileEntry], FileOpError>)>) async {
                while inFlight < traversalConcurrency && pendingHead < pendingDirs.count && traversalError == nil {
                    if isTraversalCancelled() {
                        traversalError = FileOpError(
                            message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                        )
                        group.cancelAll()
                        return
                    }
                    guard await waitWhilePaused() else {
                        traversalError = FileOpError(
                            message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                        )
                        group.cancelAll()
                        return
                    }
                    if traversalError != nil || isTraversalCancelled() {
                        group.cancelAll()
                        return
                    }
                    let nextDir = pendingDirs[pendingHead]
                    pendingHead += 1
                    inFlight += 1
                    group.addTask {
                        if Task.isCancelled || isCancelled() || taskItem?.isCancelled == true {
                            return (
                                nextDir.remoteDir,
                                nextDir.relativeSegments,
                                .failure(
                                    FileOpError(
                                        message: GotooL10n.text(
                                            "paste.error.remoteDirDownloadCancelled",
                                            defaultValue: "Remote folder download cancelled"
                                        )
                                    )
                                )
                            )
                        }
                        let listRes = await listWebDAV(
                            config: config,
                            remotePath: nextDir.remoteDir,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            sessionPool: sessionPool
                        )
                        return (nextDir.remoteDir, nextDir.relativeSegments, listRes)
                    }
                }
            }

            await enqueuePending(into: &group)

            while let (normalized, relativeSegments, listRes) = await group.next() {
                inFlight -= 1
                if traversalError != nil {
                    continue
                }
                if isTraversalCancelled() {
                    traversalError = FileOpError(
                        message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                    )
                    group.cancelAll()
                    continue
                }
                guard case .success(let items) = listRes else {
                    if case .failure(let err) = listRes {
                        traversalError = err
                    } else {
                        traversalError = FileOpError(
                            message: String(
                                format: GotooL10n.text("paste.error.remoteDirReadFailed", defaultValue: "Unable to read remote folder: %@"),
                                normalized
                            )
                        )
                    }
                    group.cancelAll()
                    continue
                }

                for item in items {
                    if isTraversalCancelled() {
                        traversalError = FileOpError(
                            message: GotooL10n.text("paste.error.remoteDirDownloadCancelled", defaultValue: "Remote folder download cancelled")
                        )
                        group.cancelAll()
                        break
                    }
                    let nextSegments = relativeSegments + [item.name]
                    if !effectiveSkipRules.isEmpty {
                        let candidate = TransferSkipCandidate(entry: item, relativePath: nextSegments.joined(separator: "/"))
                        if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                            if let onItemSkipped {
                                onItemSkipped()
                            } else {
                                taskItem?.incrementSkippedCount()
                            }
                            continue
                        }
                    }
                    guard
                        let localTarget = CloudDriveService.sanitizedRelativeURL(
                            under: destinationDir,
                            relativeSegments: nextSegments
                        )
                    else {
                        traversalError = FileOpError(
                            message: String(
                                format: GotooL10n.text("paste.error.unsafeRemotePath", defaultValue: "Unsafe remote path detected: %@"),
                                item.name
                            )
                        )
                        group.cancelAll()
                        break
                    }
                    let childRemotePath = item.url.path.isEmpty ? "\(normalized)/\(item.name)" : item.url.path
                    if item.isDirectory {
                        do {
                            try fm.createDirectory(at: localTarget, withIntermediateDirectories: true)
                        } catch {
                            traversalError = UserFacingErrorMapper.fileOpError(
                                from: error,
                                action: GotooL10n.text("transfer.action.createLocalDir", defaultValue: "Create local folder")
                            )
                            group.cancelAll()
                            break
                        }
                        let normalizedChild = normalizeRemoteDir(childRemotePath)
                        if visitedPaths.insert(normalizedChild).inserted {
                            pendingDirs.append((remoteDir: normalizedChild, relativeSegments: nextSegments))
                        }
                    } else {
                        downloadItems.append(
                            WebDAVDownloadItem(
                                remotePath: childRemotePath,
                                localURL: localTarget,
                                byteSize: max(0, item.fileSize ?? 0)
                            )
                        )
                    }
                }

                if traversalError == nil {
                    await enqueuePending(into: &group)
                }
            }
        }

        if let err = traversalError {
            return .failure(err)
        }
        guard !downloadItems.isEmpty else {
            onProgress?(1.0, 0, 0)
            return .success(())
        }
        return await downloadWebDAVBatch(
            items: downloadItems,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            sessionPool: sessionPool,
            isCancelled: isCancelled,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    public static func uploadWebDAV(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        await uploadWebDAVStreamingAsync(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        )
    }

    public static func uploadWebDAVStreamingAsync(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        await uploadWebDAVStreamingAsync(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            sessionPool: .shared,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    internal static func uploadWebDAVStreamingAsync(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        sessionPool: WebDAVSessionPool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onTaskCreated: (@Sendable (URLSessionTask) -> Void)? = nil
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "本地文件不存在：\(localURL.lastPathComponent)"))
        }
        guard
            var request = makeWebDAVRequest(
                method: "PUT",
                config: config,
                remotePath: remotePath,
                password: password,
                headers: ["Content-Type": "application/octet-stream"],
                body: nil,
                timeoutInterval: 120
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        let fileSize = max(0, (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0)
        request.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")

        let lease = sessionPool.acquire(config: config, tailscaleRoute: tailscaleRoute)
        let taskBox = LockedURLSessionTaskBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let uploadLimitKBps = TransferBandwidthLimiter.shared.currentLimitKBps(for: .upload)
                let uploadStream: ThrottledUploadStream?
                let makeUploadStream: (@Sendable () -> ThrottledUploadStream?)?
                let task: URLSessionUploadTask
                if fileSize > 0, uploadLimitKBps > 0, let stream = ThrottledUploadStream(source: .file(localURL)) {
                    uploadStream = stream
                    makeUploadStream = { ThrottledUploadStream(source: .file(localURL)) }
                    var streamedRequest = request
                    streamedRequest.httpBodyStream = stream.inputStream
                    task = lease.session.uploadTask(withStreamedRequest: streamedRequest)
                } else if fileSize > 0 {
                    uploadStream = nil
                    makeUploadStream = nil
                    task = lease.session.uploadTask(with: request, fromFile: localURL)
                } else {
                    uploadStream = nil
                    makeUploadStream = nil
                    task = lease.session.uploadTask(with: request, from: Data())
                }
                lease.delegate.registerUploadTask(
                    task.taskIdentifier,
                    expectedBytes: fileSize,
                    uploadStream: uploadStream,
                    makeUploadStream: makeUploadStream,
                    onProgress: onProgress,
                    onComplete: { res in
                        sessionPool.release(lease)
                        continuation.resume(returning: res)
                    }
                )
                task.resume()
                onTaskCreated?(task)
                taskBox.bind(task)
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    public struct WebDAVUploadItem: Sendable, Hashable {
        public let localURL: URL
        public let remotePath: String
        public let byteSize: Int64

        public init(localURL: URL, remotePath: String, byteSize: Int64? = nil) {
            self.localURL = localURL
            self.remotePath = remotePath
            if let byteSize {
                self.byteSize = max(0, byteSize)
            } else {
                let sz = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
                self.byteSize = max(0, sz)
            }
        }
    }

    public static func uploadWebDAVBatch(
        items: [WebDAVUploadItem],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        skipRules: [TransferSkipRule]? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> OpResult {
        await uploadWebDAVBatch(
            items: items,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            sessionPool: .shared,
            skipRules: skipRules,
            onProgress: onProgress
        )
    }

    internal static func uploadWebDAVBatch(
        items: [WebDAVUploadItem],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        sessionPool: WebDAVSessionPool,
        skipRules: [TransferSkipRule]? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> OpResult {
        guard !items.isEmpty else {
            return .success(())
        }
        if Task.isCancelled || taskItem?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }

        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules(for: config)
        let filteredItems: [WebDAVUploadItem]
        if effectiveSkipRules.isEmpty {
            filteredItems = items
        } else {
            var kept: [WebDAVUploadItem] = []
            kept.reserveCapacity(items.count)
            var skipped = 0
            for item in items {
                let candidate = TransferSkipCandidate(localURL: item.localURL, relativePath: item.remotePath)
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                    skipped += 1
                    continue
                }
                kept.append(item)
            }
            if skipped > 0 {
                taskItem?.incrementSkippedCount(by: skipped)
            }
            filteredItems = kept
        }
        guard !filteredItems.isEmpty else {
            onProgress?(1.0, 0, 0)
            return .success(())
        }
        let items = filteredItems

        let serverCappedMax = config.effectiveMaxConcurrentTransfers.map { min(maxConcurrency, $0) } ?? maxConcurrency
        let concurrencyLimit = max(1, min(serverCappedMax, items.count))
        let aggregator = BatchTransferProgressAggregator(itemSizes: items.map(\.byteSize), onProgress: onProgress)
        let activeTasks = ActiveTransferRegistry<Int, URLSessionTask>(
            retainOnPause: true,
            onCancel: { $0.cancel() },
            onPause: { $0.suspend() },
            onResume: { $0.resume() }
        )

        if let taskItem {
            activeTasks.bind(to: taskItem)
        }

        var firstFailure: (index: Int, error: FileOpError)?
        var nextIndex = 0

        await withTaskGroup(of: (Int, OpResult).self) { group in
            func waitWhilePaused() async -> Bool {
                guard let taskItem else { return !Task.isCancelled }
                while taskItem.isPaused && !taskItem.isCancelled && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return !taskItem.isCancelled && !Task.isCancelled
            }

            func enqueueOne(into group: inout TaskGroup<(Int, OpResult)>, index idx: Int) {
                let item = items[idx]
                group.addTask {
                    let taskIDBox = LockedIntBox()
                    let res = await uploadWebDAVStreamingAsync(
                        localURL: item.localURL,
                        config: config,
                        remotePath: item.remotePath,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        sessionPool: sessionPool,
                        onProgress: { _, done, expected in
                            aggregator.update(index: idx, bytesSent: done, expectedBytes: expected)
                        },
                        onTaskCreated: { urlTask in
                            taskIDBox.set(urlTask.taskIdentifier)
                            activeTasks.register(urlTask, key: urlTask.taskIdentifier)
                        }
                    )
                    if let id = taskIDBox.value {
                        activeTasks.unregister(key: id)
                    }
                    if case .success = res {
                        aggregator.markCompleted(index: idx)
                    }
                    return (idx, res)
                }
            }

            while nextIndex < concurrencyLimit && firstFailure == nil && !Task.isCancelled && taskItem?.isCancelled != true {
                guard await waitWhilePaused() else { break }
                if firstFailure != nil || Task.isCancelled || taskItem?.isCancelled == true {
                    break
                }
                enqueueOne(into: &group, index: nextIndex)
                nextIndex += 1
            }

            while let (idx, res) = await group.next() {
                if case .failure(let err) = res {
                    if firstFailure == nil && !Task.isCancelled && taskItem?.isCancelled != true {
                        firstFailure = (idx, err)
                        activeTasks.cancelAll()
                        group.cancelAll()
                    }
                } else if nextIndex < items.count && firstFailure == nil && !Task.isCancelled && taskItem?.isCancelled != true {
                    if await waitWhilePaused(), firstFailure == nil, !Task.isCancelled, taskItem?.isCancelled != true {
                        enqueueOne(into: &group, index: nextIndex)
                        nextIndex += 1
                    }
                }
            }
        }

        if Task.isCancelled || taskItem?.isCancelled == true {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let failure = firstFailure {
            let item = items[failure.index]
            let entry = TaskQueue.TaskErrorEntry(
                itemName: item.localURL.lastPathComponent,
                sourcePath: item.localURL.path,
                message: failure.error.message
            )
            taskItem?.stagedErrorEntries = [entry]
            return .failure(FileOpError(message: "\(item.localURL.lastPathComponent)：\(failure.error.message)"))
        }
        aggregator.finishAll()
        return .success(())
    }

    public static func createWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = false
    ) async -> OpResult {
        await createWebDAVDirectory(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            allowExisting: allowExisting,
            sessionPool: .shared
        )
    }

    internal static func createWebDAVDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = false,
        sessionPool: WebDAVSessionPool
    ) async -> OpResult {
        guard
            let request = makeWebDAVRequest(
                method: "MKCOL",
                config: config,
                remotePath: remotePath,
                password: password,
                ensureTrailingSlash: true
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(
                request,
                config: config,
                tailscaleRoute: tailscaleRoute,
                sessionPool: sessionPool
            )
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if allowExisting && http.statusCode == 405 {
                    return .success(())
                }
                return .failure(FileOpError(message: "新建远程目录失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "新建远程目录"))
        }
    }

    internal static func groupWebDAVDirectoriesByDepth(_ remotePaths: [String]) -> [[String]] {
        var seen: Set<String> = []
        var buckets: [Int: [String]] = [:]
        for raw in remotePaths {
            var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { continue }
            if !normalized.hasPrefix("/") {
                normalized = "/\(normalized)"
            }
            while normalized.count > 1 && normalized.hasSuffix("/") {
                normalized.removeLast()
            }
            guard seen.insert(normalized).inserted else { continue }
            let depth = normalized.split(separator: "/", omittingEmptySubsequences: true).count
            buckets[depth, default: []].append(normalized)
        }
        return buckets.keys.sorted().compactMap { buckets[$0] }
    }

    public static func createWebDAVDirectoriesBatch(
        remotePaths: [String],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = true,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async -> OpResult {
        await createWebDAVDirectoriesBatch(
            remotePaths: remotePaths,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            allowExisting: allowExisting,
            maxConcurrency: maxConcurrency,
            taskItem: taskItem,
            sessionPool: .shared,
            isCancelled: isCancelled
        )
    }

    internal static func createWebDAVDirectoriesBatch(
        remotePaths: [String],
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = true,
        maxConcurrency: Int = 4,
        taskItem: TaskQueue.TaskItem? = nil,
        sessionPool: WebDAVSessionPool,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async -> OpResult {
        let levels = groupWebDAVDirectoriesByDepth(remotePaths)
        guard !levels.isEmpty else {
            return .success(())
        }

        func isBatchCancelled() -> Bool {
            Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true
        }

        func waitWhilePaused() async -> Bool {
            guard let taskItem else { return !isBatchCancelled() }
            while taskItem.isPaused && !isBatchCancelled() {
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !isBatchCancelled()
        }

        if isBatchCancelled() {
            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
        }

        let serverCappedMax = config.effectiveMaxConcurrentTransfers.map { min(maxConcurrency, $0) } ?? maxConcurrency
        let effectiveConcurrency = max(1, min(serverCappedMax, 6))

        for level in levels {
            guard await waitWhilePaused() else {
                return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
            }

            let levelConcurrency = min(effectiveConcurrency, level.count)
            var firstFailure: (remoteDir: String, error: FileOpError)?
            var nextIndex = 0

            await withTaskGroup(of: (String, OpResult).self) { group in
                func enqueueOne(into group: inout TaskGroup<(String, OpResult)>, remoteDir: String) {
                    group.addTask {
                        if Task.isCancelled || isCancelled?() == true || taskItem?.isCancelled == true {
                            return (
                                remoteDir,
                                .failure(
                                    FileOpError(
                                        message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")
                                    )
                                )
                            )
                        }
                        let res = await createWebDAVDirectory(
                            config: config,
                            remotePath: remoteDir,
                            password: password,
                            tailscaleRoute: tailscaleRoute,
                            allowExisting: allowExisting,
                            sessionPool: sessionPool
                        )
                        return (remoteDir, res)
                    }
                }

                while nextIndex < levelConcurrency && firstFailure == nil && !isBatchCancelled() {
                    guard await waitWhilePaused() else { break }
                    if firstFailure != nil || isBatchCancelled() {
                        break
                    }
                    enqueueOne(into: &group, remoteDir: level[nextIndex])
                    nextIndex += 1
                }

                while let (remoteDir, res) = await group.next() {
                    if case .failure(let err) = res {
                        if firstFailure == nil && !isBatchCancelled() {
                            firstFailure = (remoteDir, err)
                            group.cancelAll()
                        }
                    } else if nextIndex < level.count && firstFailure == nil && !isBatchCancelled() {
                        if await waitWhilePaused(), firstFailure == nil, !isBatchCancelled() {
                            enqueueOne(into: &group, remoteDir: level[nextIndex])
                            nextIndex += 1
                        }
                    }
                }
            }

            if isBatchCancelled() {
                return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
            }
            if let failure = firstFailure {
                taskItem?.stagedErrorEntries = [
                    TaskQueue.TaskErrorEntry(
                        itemName: (failure.remoteDir as NSString).lastPathComponent,
                        sourcePath: nil,
                        message: failure.error.message
                    )
                ]
                return .failure(failure.error)
            }
        }

        return .success(())
    }

    public static func deleteWebDAV(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        guard let request = makeWebDAVRequest(method: "DELETE", config: config, remotePath: remotePath, password: password) else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "删除远程项目失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "删除远程项目"))
        }
    }

    public static func moveWebDAV(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        guard let destURL = buildWebDAVURL(config: config, remotePath: toPath),
            let request = makeWebDAVRequest(
                method: "MOVE",
                config: config,
                remotePath: fromPath,
                password: password,
                headers: ["Destination": destURL.absoluteString, "Overwrite": "T"]
            )
        else {
            return .failure(FileOpError(message: "无效的 WebDAV 地址"))
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(request, config: config, tailscaleRoute: tailscaleRoute)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FileOpError(message: "移动/重命名失败：HTTP \(http.statusCode)"))
            }
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "移动或重命名远程项目"))
        }
    }

    public enum RemoteServerCopyError: Error, Sendable, Equatable {
        case unsupported(String)
        case cancelled
        case failed(FileOpError)

        public var message: String {
            switch self {
            case .unsupported(let msg):
                return msg
            case .cancelled:
                return GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")
            case .failed(let err):
                return err.message
            }
        }

        public static func == (lhs: RemoteServerCopyError, rhs: RemoteServerCopyError) -> Bool {
            switch (lhs, rhs) {
            case (.unsupported(let l), .unsupported(let r)):
                return l == r
            case (.cancelled, .cancelled):
                return true
            case (.failed(let l), .failed(let r)):
                return l.message == r.message
                    && l.recoverySuggestion == r.recoverySuggestion
                    && l.technicalDetail == r.technicalDetail
                    && l.archiveErrorKind == r.archiveErrorKind
            default:
                return false
            }
        }
    }

    public static func makeWebDAVCopyRequest(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        overwrite: Bool = true,
        timeoutInterval: TimeInterval = 60
    ) -> URLRequest? {
        guard let destURL = buildWebDAVURL(config: config, remotePath: toPath) else {
            return nil
        }
        return makeWebDAVRequest(
            method: "COPY",
            config: config,
            remotePath: fromPath,
            password: password,
            headers: [
                "Destination": destURL.absoluteString,
                "Depth": "infinity",
                "Overwrite": overwrite ? "T" : "F",
            ],
            timeoutInterval: timeoutInterval
        )
    }

    public static func classifyWebDAVCopyHTTPStatus(_ statusCode: Int) -> Result<Void, RemoteServerCopyError> {
        if (200...299).contains(statusCode) {
            return .success(())
        }
        if statusCode == 405 || statusCode == 501 {
            return .failure(
                .unsupported(
                    String(
                        format: GotooL10n.text(
                            "remoteCopy.error.webdavUnsupportedHTTP",
                            defaultValue: "WebDAV server does not support server-side COPY (HTTP %d)"
                        ),
                        statusCode
                    )
                )
            )
        }
        return .failure(
            .failed(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "remoteCopy.error.webdavHTTPFailed",
                            defaultValue: "Remote WebDAV copy failed: HTTP %d"
                        ),
                        statusCode
                    )
                )
            )
        )
    }

    public static func copyWebDAV(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        overwrite: Bool = true,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> Result<Void, RemoteServerCopyError> {
        await copyWebDAV(
            config: config,
            fromPath: fromPath,
            toPath: toPath,
            password: password,
            overwrite: overwrite,
            tailscaleRoute: tailscaleRoute,
            sessionPool: .shared
        )
    }

    internal static func copyWebDAV(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String?,
        overwrite: Bool = true,
        tailscaleRoute: TailscaleDialRoute? = nil,
        sessionPool: WebDAVSessionPool
    ) async -> Result<Void, RemoteServerCopyError> {
        if Task.isCancelled {
            return .failure(.cancelled)
        }
        if isRemotePathSelfOrDescendant(source: fromPath, destination: toPath) {
            return .failure(
                .failed(
                    FileOpError(
                        message: GotooL10n.text(
                            "remoteCopy.error.cannotCopyIntoSelf",
                            defaultValue: "Cannot copy an item into itself or one of its subfolders"
                        )
                    )
                )
            )
        }
        guard
            let request = makeWebDAVCopyRequest(
                config: config,
                fromPath: fromPath,
                toPath: toPath,
                password: password,
                overwrite: overwrite
            )
        else {
            return .failure(
                .failed(
                    FileOpError(
                        message: GotooL10n.text(
                            "remoteCopy.error.invalidWebDAVAddress",
                            defaultValue: "Invalid WebDAV address"
                        )
                    )
                )
            )
        }
        do {
            let (_, response) = try await performWebDAVDataRequest(
                request,
                config: config,
                tailscaleRoute: tailscaleRoute,
                sessionPool: sessionPool
            )
            if let http = response as? HTTPURLResponse {
                return classifyWebDAVCopyHTTPStatus(http.statusCode)
            }
            return .success(())
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            if (error as NSError).code == NSURLErrorCancelled || Task.isCancelled {
                return .failure(.cancelled)
            }
            return .failure(
                .failed(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("remoteCopy.action.webdavCopy", defaultValue: "Copy remote WebDAV item")
                    )
                )
            )
        }
    }

    /// 纯 Swift XMLParser 解析 WebDAV multistatus 响应（可直接离线单元测试）。
    public static func parseWebDAVMultiStatus(data: Data, requestURL: URL) -> [FileEntry] {
        let parser = WebDAVXMLParser(baseURL: requestURL)
        return parser.parse(data: data)
    }

    // MARK: - SFTP 私钥发现、权限检查与文件操作

    public struct SSHIdentityCandidate: Sendable, Hashable {
        public let path: String
        public let name: String
        public let posixPermissions: Int?
        public let isPermissionsSecure: Bool
    }

    public static func discoverSSHIdentityFiles(sshDirectory: URL? = nil) -> [SSHIdentityCandidate] {
        let fm = FileManager.default
        let dir = sshDirectory ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            return []
        }
        let ignoredNames: Set<String> = [
            ".ds_store", "config", "known_hosts", "known_hosts.old",
            "authorized_keys", "authorized_keys2", "environment",
        ]
        var items: [SSHIdentityCandidate] = []
        for u in urls {
            let name = u.lastPathComponent
            let lower = name.lowercased()
            if lower.hasSuffix(".pub") || ignoredNames.contains(lower) || lower.hasPrefix("agent") {
                continue
            }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                continue
            }
            let perm = (try? fm.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue
            let secure = perm.map { ($0 & 0o077) == 0 } ?? false
            items.append(SSHIdentityCandidate(path: u.path, name: name, posixPermissions: perm, isPermissionsSecure: secure))
        }
        let priority = ["id_ed25519", "id_rsa", "id_ecdsa", "id_dsa"]
        return items.sorted { a, b in
            let pa = priority.firstIndex(of: a.name) ?? Int.max
            let pb = priority.firstIndex(of: b.name) ?? Int.max
            if pa != pb { return pa < pb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    public static func fixSSHKeyPermissions(path: String) -> OpResult {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "修改私钥权限"))
        }
    }

    public static func escapeSFTPPath(_ path: String) -> String {
        let cleaned =
            path
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
        let escaped =
            cleaned
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    public static func validatedSFTPPath(_ path: String) -> Result<String, FileOpError> {
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        if path.hasPrefix("-") {
            return .failure(FileOpError(message: "SFTP 路径不能以 '-' 开头"))
        }
        if path.split(separator: "/").contains("..") {
            return .failure(FileOpError(message: "SFTP 路径不允许 '..' 上级穿越段"))
        }
        return .success(escapeSFTPPath(path))
    }

    public static func validatedSFTPSymlinkTarget(_ target: String) -> Result<String, FileOpError> {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(
                FileOpError(message: GotooL10n.text("sftp.error.emptySymlinkTarget", defaultValue: "Symlink target path cannot be empty"))
            )
        }
        if target.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.invalidControlChars",
                        defaultValue: "Remote path contains illegal control characters or newlines"
                    )
                )
            )
        }
        if trimmed.hasPrefix("-") {
            return .failure(
                FileOpError(message: GotooL10n.text("sftp.error.leadingDashPath", defaultValue: "Remote path cannot start with '-'"))
            )
        }
        return .success(escapeSFTPPath(trimmed))
    }

    public static func validatedPOSIXMode(_ mode: Int) -> Result<String, FileOpError> {
        guard (0...0o7777).contains(mode) else {
            return .failure(
                FileOpError(message: GotooL10n.text("remotePerm.error.invalidOctalMode", defaultValue: "Invalid POSIX permission mode"))
            )
        }
        let octal = mode <= 0o777 ? String(format: "%03o", mode) : String(format: "%04o", mode)
        return .success(octal)
    }

    private static func validateSSHHostAndUser(config: ServerConnectionConfig) -> Result<String, FileOpError> {
        let host: String
        switch SSHConnectionService.validateHost(config.host, fieldName: "SFTP 主机地址") {
        case .success(let validatedHost):
            host = validatedHost
        case .failure(let err):
            return .failure(err)
        }
        guard (1...65535).contains(config.port) else {
            return .failure(FileOpError(message: "无效的 SFTP 端口号：\(config.port)"))
        }
        let cleanUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetUser = cleanUser.isEmpty ? NSUserName() : cleanUser
        if !targetUser.isEmpty {
            switch SSHConnectionService.validateToken(targetUser, fieldName: "SFTP 用户名") {
            case .success:
                break
            case .failure(let err):
                return .failure(err)
            }
        }
        let formattedHost: String
        if host.contains(":") && !(host.hasPrefix("[") && host.hasSuffix("]")) {
            formattedHost = "[\(host)]"
        } else {
            formattedHost = host
        }
        if targetUser.isEmpty {
            return .success(formattedHost)
        }
        return .success("\(targetUser)@\(formattedHost)")
    }

    public static func buildSFTPURL(config: ServerConnectionConfig, remotePath: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "sftp"
        let cleanHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        comps.host = cleanHost
        comps.port = config.port
        var path = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        if !path.hasPrefix("/") {
            path = "/\(path)"
        }
        comps.path = path
        return comps.url
    }

    public static func buildOpenSSHProxyCommand(for proxy: ServerProxyConfig) -> Result<String?, FileOpError> {
        guard proxy.mode != .none else { return .success(nil) }
        switch proxy.validated() {
        case .failure(let err):
            return .failure(err)
        case .success(let valid):
            switch valid.mode {
            case .none:
                return .success(nil)
            case .http:
                return .success("/usr/bin/nc -X connect -x \(valid.formattedEndpoint) %h %p")
            case .socks5:
                return .success("/usr/bin/nc -X 5 -x \(valid.formattedEndpoint) %h %p")
            }
        }
    }

    public static func buildSFTPArguments(
        for config: ServerConnectionConfig,
        usePasswordAuth: Bool = false,
        tailscaleRoute: TailscaleDialRoute? = nil,
        controlSocketPath: String? = nil,
        bandwidthLimitKBps: Int? = nil,
        promptOnUnknownHostKey: Bool = false
    ) -> Result<[String], FileOpError> {
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(err)
        }

        let hostKeyCheckingValue = promptOnUnknownHostKey ? "yes" : "accept-new"
        let connectTimeout = config.effectiveConnectTimeoutSeconds(default: 8)
        var args = [
            "-P", "\(config.port)",
            "-o", "StrictHostKeyChecking=\(hostKeyCheckingValue)",
            "-o", "ConnectTimeout=\(connectTimeout)",
        ]
        if let keepAlive = config.effectiveKeepAliveIntervalSeconds {
            args.append(contentsOf: [
                "-o", "ServerAliveInterval=\(keepAlive)",
                "-o", "ServerAliveCountMax=3",
            ])
        }
        if usePasswordAuth {
            args.append(contentsOf: [
                "-o", "PreferredAuthentications=publickey,keyboard-interactive,password",
                "-o", "NumberOfPasswordPrompts=1",
            ])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }
        if let rawKey = config.sshIdentityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawKey.isEmpty
        {
            let expandedKey = (rawKey as NSString).expandingTildeInPath
            guard !expandedKey.hasPrefix("-"),
                !expandedKey.contains(where: { $0.isNewline || $0 == "\0" })
            else {
                return .failure(FileOpError(message: "无效的 SSH 私钥文件路径"))
            }
            args.append(contentsOf: ["-i", expandedKey, "-o", "IdentitiesOnly=yes"])
        }
        if let rawJump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawJump.isEmpty
        {
            switch SSHConnectionService.validateProxyJump(rawJump, fieldName: "ProxyJump 跳板机") {
            case .success(let jump):
                args.append(contentsOf: ["-J", jump])
            case .failure(let err):
                return .failure(err)
            }
        } else if let tailscaleRoute {
            args.append(contentsOf: ["-o", "ProxyCommand=\(tailscaleRoute.openSSHProxyCommand)"])
        } else if let customProxy = config.activeCustomProxy {
            switch buildOpenSSHProxyCommand(for: customProxy) {
            case .success(let proxyCommand?):
                args.append(contentsOf: ["-o", "ProxyCommand=\(proxyCommand)"])
            case .success(nil):
                break
            case .failure(let err):
                return .failure(err)
            }
        }
        if let controlSocketPath, !controlSocketPath.isEmpty {
            let persistSeconds = config.effectiveControlPersistSeconds ?? SSHControlMasterPool.defaultControlPersistSeconds
            args.append(
                contentsOf: SSHControlMasterPool.controlMasterArguments(
                    socketPath: controlSocketPath,
                    persistSeconds: persistSeconds
                )
            )
        }
        if let limitKBps = bandwidthLimitKBps, limitKBps > 0 {
            let limitKbps = limitKBps <= (Int.max / 8) ? (limitKBps * 8) : Int.max
            args.append(contentsOf: ["-l", "\(limitKbps)"])
        }
        args.append(contentsOf: ["--", targetSpec])
        return .success(args)
    }

    public static func disconnectSFTP(serverID: UUID) {
        SSHControlMasterPool.shared.closeConnection(forServerID: serverID)
    }

    public static func disconnectSFTP(config: ServerConnectionConfig, tailscaleRoute: TailscaleDialRoute? = nil) {
        if case .success(let spec) = validateSSHHostAndUser(config: config) {
            SSHControlMasterPool.shared.closeConnection(for: config, targetSpec: spec, tailscaleRoute: tailscaleRoute)
        } else {
            SSHControlMasterPool.shared.closeConnection(forServerID: config.id)
        }
    }

    public static func disconnectAllSFTP() {
        SSHControlMasterPool.shared.closeAll()
    }

    public static func friendlySSHErrorMessage(from rawError: String, fallback: String) -> String {
        let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let lower = trimmed.lowercased()
        if lower.contains("unprotected private key file") {
            return "SSH 私钥文件权限过宽，OpenSSH 已拒绝（请在连接弹窗中修复为 0600）"
        }
        if lower.contains("permission denied") {
            return "SSH/SFTP 认证失败：请检查用户名、密码或私钥（\(trimmed)）"
        }
        if lower.contains("connection refused") {
            return "远程主机拒绝连接（端口未开放或 SSH 服务未启动）"
        }
        if lower.contains("could not resolve hostname") || lower.contains("nodename nor servname provided") {
            return "无法解析主机地址（若使用 Tailscale MagicDNS，请确认 Tailscale 已连接）"
        }
        if lower.contains("operation timed out") || lower.contains("connection timed out") {
            return "连接远程主机超时（请检查网络、防火墙或 Tailscale 连通性）"
        }
        if lower.contains("host key verification failed") {
            return "主机指纹校验失败（~/.ssh/known_hosts 存在旧记录）"
        }
        if lower.contains("no such file or directory") {
            return "远程路径不存在"
        }
        return trimmed
    }

    public static func makeSSHError(
        from rawError: String,
        fallback: String,
        host: String,
        port: Int
    ) -> FileOpError {
        let hostKeyMismatch = SSHHostKeyService.parseHostKeyError(
            stderr: rawError,
            fallbackHost: host,
            fallbackPort: port
        )
        let message: String
        if let mismatch = hostKeyMismatch, mismatch.isUnknownHostKey {
            message = String(
                format: GotooL10n.text(
                    "sshHostKey.error.unknownHostSummary",
                    defaultValue: "SSH host key for %@ is not yet trusted. Verify its SHA-256 fingerprint to continue."
                ),
                mismatch.displayTarget
            )
        } else {
            message = friendlySSHErrorMessage(from: rawError, fallback: fallback)
        }
        return FileOpError(
            message: message,
            technicalDetail: rawError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : DiagnosticsService.sanitizeLogMessage(rawError),
            sshHostKeyMismatch: hostKeyMismatch
        )
    }

    private static func makeAskpassEnvironment(
        password: String?,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil
    ) -> (env: [String: String], askpassDir: URL?) {
        var askpassDir: URL?
        var env = ProcessInfo.processInfo.environment
        if let pwd = password, !pwd.isEmpty {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-askpass-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let scriptURL = dir.appendingPathComponent("askpass.sh")
                let scriptContent = "#!/bin/sh\nprintf '%s\\n' \"$GOTOO_SFTP_PASSWORD\"\n"
                try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
                askpassDir = dir
                onAskpassCreated?(dir)
                env["GOTOO_SFTP_PASSWORD"] = pwd
                env["SSH_ASKPASS"] = scriptURL.path
                env["SSH_ASKPASS_REQUIRE"] = "force"
                env["DISPLAY"] = env["DISPLAY"] ?? "gotoo:0"
            } catch {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        return (env, askpassDir)
    }

    internal struct SFTPBatchExecutionOutcome: Sendable {
        let stdout: String
        let stderr: String
        let terminationStatus: Int32
        let timedOut: Bool
        let cancelled: Bool
        let error: FileOpError?
    }

    internal struct SFTPBatchItemResults: Sendable {
        let succeededIndices: Set<Int>
        let failedErrors: [Int: FileOpError]
        let cancelled: Bool
    }

    private static func retryRemainingSFTPBatchItems<Item>(
        items: [Item],
        remainingIndices: [Int],
        succeeded: Set<Int>,
        failed: [Int: FileOpError],
        onItemCompleted: (@Sendable (Int) -> Void)?,
        runTailBatch: ([Item], @escaping @Sendable (Int) -> Void) -> SFTPBatchItemResults
    ) -> SFTPBatchItemResults {
        var mergedSucceeded = succeeded
        var mergedFailed = failed
        let tailItems = remainingIndices.map { items[$0] }
        let remappedOnItemCompleted: @Sendable (Int) -> Void = { localIdx in
            if localIdx < remainingIndices.count {
                onItemCompleted?(remainingIndices[localIdx])
            }
        }
        let tailResults = runTailBatch(tailItems, remappedOnItemCompleted)
        for localIdx in tailResults.succeededIndices {
            mergedSucceeded.insert(remainingIndices[localIdx])
        }
        for (localIdx, err) in tailResults.failedErrors {
            mergedFailed[remainingIndices[localIdx]] = err
        }
        return SFTPBatchItemResults(
            succeededIndices: mergedSucceeded,
            failedErrors: mergedFailed,
            cancelled: tailResults.cancelled
        )
    }

    internal static func runSFTPBatch(
        config: ServerConnectionConfig,
        commands: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        timeoutSeconds: TimeInterval = 25,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        ignoreExitStatus: Bool = false,
        retryOnStaleSocket: Bool = true,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<String, FileOpError> {
        let outcome = runSFTPBatchDetailed(
            config: config,
            commands: commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            timeoutSeconds: timeoutSeconds,
            executableURL: executableURL,
            ignoreExitStatus: ignoreExitStatus,
            retryOnStaleSocket: retryOnStaleSocket,
            isCancelled: isCancelled,
            onStdoutLine: onStdoutLine,
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        )
        if outcome.cancelled {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")
                )
            )
        }
        if let err = outcome.error {
            return .failure(err)
        }
        return .success(outcome.stdout)
    }

    internal static func runSFTPBatchDetailed(
        config: ServerConnectionConfig,
        commands: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        timeoutSeconds: TimeInterval = 25,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        ignoreExitStatus: Bool = false,
        retryOnStaleSocket: Bool = true,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> SFTPBatchExecutionOutcome {
        if isCancelled?() == true {
            return SFTPBatchExecutionOutcome(
                stdout: "",
                stderr: "",
                terminationStatus: -1,
                timedOut: false,
                cancelled: true,
                error: FileOpError(
                    message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")
                )
            )
        }
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err):
            return SFTPBatchExecutionOutcome(stdout: "", stderr: "", terminationStatus: -1, timedOut: false, cancelled: false, error: err)
        }
        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let hasPassword = (password?.isEmpty == false)
        let promptUnknown = SSHHostKeyService.isPromptOnUnknownHostKeyEnabled
        let args: [String]
        switch buildSFTPArguments(
            for: config,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath,
            bandwidthLimitKBps: bandwidthLimitKBps,
            promptOnUnknownHostKey: promptUnknown
        ) {
        case .success(let built): args = built
        case .failure(let err):
            return SFTPBatchExecutionOutcome(stdout: "", stderr: "", terminationStatus: -1, timedOut: false, cancelled: false, error: err)
        }

        let hostLabel = config.port == 22 ? config.host : "\(config.host):\(config.port)"
        let commandSummary = commands.joined(separator: "; ")
        ProtocolTranscriptStore.shared.record(
            protocolKind: .sftp,
            direction: .command,
            host: hostLabel,
            message: commandSummary.isEmpty ? "sftp \(targetSpec)" : commandSummary
        )

        let (env, askpassDir) = makeAskpassEnvironment(password: password, onAskpassCreated: onAskpassCreated)

        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = args
        process.environment = env
        let script = (commands + ["bye", ""]).joined(separator: "\n")
        let lineBuffer = onStdoutLine != nil ? LockedLineBuffer() : nil
        let stdoutChunkHandler: (@Sendable (Data) -> Void)?
        if let lineBuffer, let onStdoutLine {
            stdoutChunkHandler = { chunk in
                for line in lineBuffer.append(chunk) {
                    onStdoutLine(line)
                }
            }
        } else {
            stdoutChunkHandler = nil
        }

        do {
            let result = try SubprocessRunner.run(
                process,
                options: SubprocessRunner.Options(
                    standardInput: .data(Data(script.utf8)),
                    timeout: SubprocessRunner.Timeout(
                        duration: max(5.0, timeoutSeconds),
                        terminateGracePeriod: 0.8,
                        killGracePeriod: 0.5
                    ),
                    beforeRun: onProcessCreated,
                    onStdoutChunk: stdoutChunkHandler,
                    shouldCancel: isCancelled
                )
            )
            if result.cancelled || isCancelled?() == true {
                return SFTPBatchExecutionOutcome(
                    stdout: String(data: result.stdout, encoding: .utf8) ?? "",
                    stderr: String(data: result.stderr, encoding: .utf8) ?? "",
                    terminationStatus: result.terminationStatus,
                    timedOut: false,
                    cancelled: true,
                    error: FileOpError(
                        message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")
                    )
                )
            }
            if result.timedOut {
                return SFTPBatchExecutionOutcome(
                    stdout: String(data: result.stdout, encoding: .utf8) ?? "",
                    stderr: String(data: result.stderr, encoding: .utf8) ?? "",
                    terminationStatus: result.terminationStatus,
                    timedOut: true,
                    cancelled: false,
                    error: FileOpError(message: "SFTP 操作超时，请检查网络连接或服务器响应")
                )
            }

            if let lineBuffer, let onStdoutLine, let remainder = lineBuffer.flushRemaining() {
                onStdoutLine(remainder)
            }

            let output = String(data: result.stdout, encoding: .utf8) ?? ""
            let errOut = String(data: result.stderr, encoding: .utf8) ?? ""
            if result.terminationStatus != 0 {
                if let controlSocketPath, retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errOut) {
                    SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                    return runSFTPBatchDetailed(
                        config: config,
                        commands: commands,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        bandwidthLimitKBps: bandwidthLimitKBps,
                        timeoutSeconds: timeoutSeconds,
                        executableURL: executableURL,
                        ignoreExitStatus: ignoreExitStatus,
                        retryOnStaleSocket: false,
                        isCancelled: isCancelled,
                        onStdoutLine: onStdoutLine,
                        onAskpassCreated: onAskpassCreated,
                        onProcessCreated: onProcessCreated
                    )
                }
                if ignoreExitStatus {
                    return SFTPBatchExecutionOutcome(
                        stdout: output,
                        stderr: errOut,
                        terminationStatus: result.terminationStatus,
                        timedOut: false,
                        cancelled: false,
                        error: nil
                    )
                }
                let trimmedErr = errOut.trimmingCharacters(in: .whitespacesAndNewlines)
                ProtocolTranscriptStore.shared.record(
                    protocolKind: .sftp,
                    direction: .error,
                    host: hostLabel,
                    message: trimmedErr.isEmpty ? "SFTP exited with status \(result.terminationStatus)" : trimmedErr
                )
                return SFTPBatchExecutionOutcome(
                    stdout: output,
                    stderr: errOut,
                    terminationStatus: result.terminationStatus,
                    timedOut: false,
                    cancelled: false,
                    error: makeSSHError(
                        from: errOut,
                        fallback: "SFTP 操作失败（请确认密码、SSH 私钥或免密配置）",
                        host: config.host,
                        port: config.port
                    )
                )
            }
            ProtocolTranscriptStore.shared.record(
                protocolKind: .sftp,
                direction: .response,
                host: hostLabel,
                message: "OK (\(output.utf8.count) bytes)"
            )
            return SFTPBatchExecutionOutcome(
                stdout: output,
                stderr: errOut,
                terminationStatus: result.terminationStatus,
                timedOut: false,
                cancelled: false,
                error: nil
            )
        } catch {
            return SFTPBatchExecutionOutcome(
                stdout: "",
                stderr: "",
                terminationStatus: -1,
                timedOut: false,
                cancelled: false,
                error: FileOpError.from(error, action: "执行远程命令")
            )
        }
    }

    private static func runSFTPTransferWithPTY(
        config: ServerConnectionConfig,
        initialCommand: String,
        resumeCommand: String,
        localURL: URL,
        isUpload: Bool,
        knownTotalBytes: Int64,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        bandwidthLimitKBps: Int?,
        inactivityTimeout: TimeInterval,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        waitIfPaused: @Sendable () -> Bool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onProcessCreated: (@Sendable (Process) -> Void)?
    ) -> OpResult {
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(err)
        }

        let staleRetryGate = LockedOneShotFlag()
        let firstAttemptGate = LockedOneShotFlag()
        let runnerConfig = ResumablePTYTransferRunner.Configuration(
            localDownloadURL: isUpload ? nil : localURL,
            inactivityTimeout: inactivityTimeout,
            touchWatchdogOnNonProgressChunk: true,
            launchErrorAction: "执行 SFTP 传输",
            timeoutMessage: "SFTP 传输无响应超时（长时间无数据传输）",
            cancelledMessage: "任务已取消"
        )

        return ResumablePTYTransferRunner.run(
            configuration: runnerConfig,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            parseProgress: { text in
                SFTPProgressParser.parseLatestSample(from: text, knownTotalBytes: knownTotalBytes)
            },
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        ) {
            let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
                for: config,
                targetSpec: targetSpec,
                tailscaleRoute: tailscaleRoute
            )
            let hasPassword = (password?.isEmpty == false)
            let effectiveLimitKBps =
                bandwidthLimitKBps
                ?? (isUpload ? TaskQueue.currentUploadBandwidthLimitKBps : TaskQueue.currentDownloadBandwidthLimitKBps)
            let args: [String]
            switch buildSFTPArguments(
                for: config,
                usePasswordAuth: hasPassword,
                tailscaleRoute: tailscaleRoute,
                controlSocketPath: controlSocketPath,
                bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
                promptOnUnknownHostKey: SSHHostKeyService.isPromptOnUnknownHostKeyEnabled
            ) {
            case .success(let built): args = built
            case .failure(let err): return .failure(err)
            }

            let (env, askpassDir) = makeAskpassEnvironment(password: password)
            let command = firstAttemptGate.consumeIfAvailable() ? initialCommand : resumeCommand
            let script = "\(command)\nbye\n"
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/usr/bin/sftp"),
                    arguments: args,
                    environment: env,
                    streamConfiguration: .standardOutputPTY(stdinScript: Data(script.utf8)),
                    cleanup: {
                        if let askpassDir {
                            try? FileManager.default.removeItem(at: askpassDir)
                        }
                    },
                    evaluateFailure: { _, errOut in
                        if let controlSocketPath,
                            SSHControlMasterPool.isStaleControlSocketError(errOut),
                            staleRetryGate.consumeIfAvailable()
                        {
                            SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                            return .retry
                        }
                        return .fail(
                            makeSSHError(
                                from: errOut,
                                fallback: "SFTP 传输失败（请确认密码、SSH 私钥或网络连接）",
                                host: config.host,
                                port: config.port
                            )
                        )
                    }
                )
            )
        }
    }

    public static func listSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[FileEntry], FileOpError> {
        listSFTPWithResolvedPath(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map(\.entries)
    }

    public static func listSFTPWithResolvedPath(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<(entries: [FileEntry], resolvedPath: String), FileOpError> {
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let batchResult: Result<(output: String, resolvedPath: String), FileOpError>
        if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" {
            batchResult = runSFTPBatch(
                config: config,
                commands: ["pwd", "ls -la"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { output in
                (output, parseSFTPWorkingDirectory(output) ?? "/")
            }
        } else if trimmed.hasPrefix("~/") {
            let rel = String(trimmed.dropFirst(2))
            switch validatedSFTPPath(rel) {
            case .failure(let err): return .failure(err)
            case .success(let escapedRel):
                batchResult = runSFTPBatch(
                    config: config,
                    commands: ["pwd", "ls -la \(escapedRel)"],
                    password: password,
                    tailscaleRoute: tailscaleRoute
                ).map { output in
                    let home = parseSFTPWorkingDirectory(output) ?? "/"
                    let base = home == "/" ? "" : (home.hasSuffix("/") ? String(home.dropLast()) : home)
                    return (output, "\(base)/\(rel)")
                }
            }
        } else {
            let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            switch validatedSFTPPath(normalized) {
            case .failure(let err): return .failure(err)
            case .success(let escaped):
                batchResult = runSFTPBatch(
                    config: config,
                    commands: ["ls -la \(escaped)"],
                    password: password,
                    tailscaleRoute: tailscaleRoute
                ).map { output in
                    (output, normalized)
                }
            }
        }

        return batchResult.map { payload in
            let initialEntries = parseSFTPLongListing(payload.output, config: config, parentPath: payload.resolvedPath)
            let symlinkNames = initialEntries.filter(\.isSymlink).map(\.name)
            guard !symlinkNames.isEmpty else {
                return (initialEntries, payload.resolvedPath)
            }
            let dirSymlinks = probeSFTPSymlinkDirectories(
                config: config,
                parentPath: payload.resolvedPath,
                symlinkNames: symlinkNames,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
            guard !dirSymlinks.isEmpty else {
                return (initialEntries, payload.resolvedPath)
            }
            let resolvedEntries = parseSFTPLongListing(
                payload.output,
                config: config,
                parentPath: payload.resolvedPath,
                directorySymlinkNames: dirSymlinks
            )
            return (resolvedEntries, payload.resolvedPath)
        }
    }

    private static func probeSFTPSymlinkDirectories(
        config: ServerConnectionConfig,
        parentPath: String,
        symlinkNames: [String],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) -> Set<String> {
        let plan = SFTPSymlinkProbe.buildProbeCommands(parentPath: parentPath, symlinkNames: symlinkNames)
        guard !plan.commands.isEmpty else { return [] }
        let probeRes = runSFTPBatch(
            config: config,
            commands: plan.commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 15,
            ignoreExitStatus: true
        )
        guard case .success(let output) = probeRes else {
            return []
        }
        return SFTPSymlinkProbe.parseDirectorySymlinkNames(from: output, probePathByName: plan.probePathByName)
    }

    private static func parseSFTPWorkingDirectory(_ output: String) -> String? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = trimmed.range(of: "Remote working directory:", options: .caseInsensitive) {
                let path = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    return path
                }
            }
        }
        return nil
    }

    internal static func listSFTPBatch(
        config: ServerConnectionConfig,
        remotePaths: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 45,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<[String: [FileEntry]], FileOpError> {
        guard !remotePaths.isEmpty else {
            return .success([:])
        }
        if isCancelled?() == true {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")
                )
            )
        }

        if remotePaths.count == 1 {
            let raw = remotePaths[0]
            if case .failure(let err) = validatedSFTPPath(raw) {
                return .failure(err)
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" {
                return runSFTPBatch(
                    config: config,
                    commands: ["pwd", "ls -la"],
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeoutSeconds,
                    executableURL: executableURL,
                    isCancelled: isCancelled,
                    onAskpassCreated: onAskpassCreated,
                    onProcessCreated: onProcessCreated
                ).map { output in
                    let resolved = parseSFTPWorkingDirectory(output) ?? "/"
                    return [raw: parseSFTPLongListing(output, config: config, parentPath: resolved)]
                }
            }
            if trimmed.hasPrefix("~/") {
                let rel = String(trimmed.dropFirst(2))
                switch validatedSFTPPath(rel) {
                case .failure(let err):
                    return .failure(err)
                case .success(let escapedRel):
                    return runSFTPBatch(
                        config: config,
                        commands: ["pwd", "ls -la \(escapedRel)"],
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        timeoutSeconds: timeoutSeconds,
                        executableURL: executableURL,
                        isCancelled: isCancelled,
                        onAskpassCreated: onAskpassCreated,
                        onProcessCreated: onProcessCreated
                    ).map { output in
                        let home = parseSFTPWorkingDirectory(output) ?? "/"
                        let base = home == "/" ? "" : (home.hasSuffix("/") ? String(home.dropLast()) : home)
                        let resolved = "\(base)/\(rel)"
                        return [raw: parseSFTPLongListing(output, config: config, parentPath: resolved)]
                    }
                }
            }
        }

        var commands: [String] = []
        commands.reserveCapacity(remotePaths.count)
        var normalizedPaths: [String] = []
        normalizedPaths.reserveCapacity(remotePaths.count)

        for raw in remotePaths {
            if case .failure(let err) = validatedSFTPPath(raw) {
                return .failure(err)
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if case .failure(let err) = validatedSFTPPath(trimmed) {
                return .failure(err)
            }
            let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            switch validatedSFTPPath(normalized) {
            case .failure(let err):
                return .failure(err)
            case .success(let escaped):
                commands.append("ls -la \(escaped)")
                normalizedPaths.append(normalized)
            }
        }

        let scaledTimeout = max(timeoutSeconds, 25.0 + Double(remotePaths.count) * 1.5)
        return runSFTPBatch(
            config: config,
            commands: commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: scaledTimeout,
            executableURL: executableURL,
            isCancelled: isCancelled,
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        ).map { output in
            parseSFTPBatchListingOutput(
                output,
                requestedPaths: remotePaths,
                normalizedPaths: normalizedPaths,
                config: config
            )
        }
    }

    internal static func parseSFTPBatchListingOutput(
        _ output: String,
        requestedPaths: [String],
        normalizedPaths: [String],
        config: ServerConnectionConfig
    ) -> [String: [FileEntry]] {
        guard !requestedPaths.isEmpty, requestedPaths.count == normalizedPaths.count else {
            return [:]
        }
        var buckets: [[String]] = Array(repeating: [], count: requestedPaths.count)
        var currentIndex: Int?
        var nextIndex = 0
        var sawPrompt = false

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("sftp>") {
                sawPrompt = true
                let remainder = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if remainder.hasPrefix("ls -la ") || remainder.hasPrefix("-ls -la ") {
                    if nextIndex < requestedPaths.count {
                        currentIndex = nextIndex
                        nextIndex += 1
                    } else {
                        currentIndex = nil
                    }
                } else {
                    currentIndex = nil
                }
                continue
            }
            if let idx = currentIndex {
                buckets[idx].append(rawLine)
            }
        }

        if !sawPrompt && requestedPaths.count == 1 {
            buckets[0] = output.components(separatedBy: .newlines)
        }

        var parsed: [String: [FileEntry]] = [:]
        parsed.reserveCapacity(requestedPaths.count)
        for idx in 0..<requestedPaths.count {
            let sectionText = buckets[idx].joined(separator: "\n")
            parsed[requestedPaths[idx]] = parseSFTPLongListing(
                sectionText,
                config: config,
                parentPath: normalizedPaths[idx]
            )
        }
        return parsed
    }

    internal static func buildSFTPTransferCommand(
        verb: String,
        isDirectory: Bool,
        preserveMetadata: Bool,
        escapedSource: String,
        escapedDestination: String
    ) -> String {
        var parts: [String] = [verb]
        if isDirectory {
            parts.append("-r")
        }
        if preserveMetadata {
            parts.append("-p")
        }
        parts.append(escapedSource)
        parts.append(escapedDestination)
        return parts.joined(separator: " ")
    }

    internal static func buildSFTPPostUploadChmodCommands(
        localURL: URL,
        remotePath: String,
        isDirectory: Bool,
        metadataPolicy: TransferMetadataPolicy
    ) -> Result<[String], FileOpError> {
        let fileOctal: String?
        if let fileMode = metadataPolicy.parsedUploadFileMode {
            switch validatedPOSIXMode(fileMode) {
            case .success(let octal): fileOctal = octal
            case .failure(let err): return .failure(err)
            }
        } else {
            fileOctal = nil
        }

        let folderOctal: String?
        if let folderMode = metadataPolicy.parsedUploadFolderMode {
            switch validatedPOSIXMode(folderMode) {
            case .success(let octal): folderOctal = octal
            case .failure(let err): return .failure(err)
            }
        } else {
            folderOctal = nil
        }

        guard fileOctal != nil || folderOctal != nil else {
            return .success([])
        }

        if !isDirectory {
            guard let fileOctal else { return .success([]) }
            switch validatedSFTPPath(remotePath) {
            case .success(let escRemote):
                return .success(["-chmod \(fileOctal) \(escRemote)"])
            case .failure(let err):
                return .failure(err)
            }
        }

        var commands: [String] = []
        if let folderOctal {
            switch validatedSFTPPath(remotePath) {
            case .success(let escRoot):
                commands.append("-chmod \(folderOctal) \(escRoot)")
            case .failure(let err):
                return .failure(err)
            }
        }

        let fm = FileManager.default
        let normalizedBase = remotePath.hasSuffix("/") ? String(remotePath.dropLast()) : remotePath
        let rootComponents = localURL.standardizedFileURL.pathComponents
        if let enumerator = fm.enumerator(
            at: localURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) {
            while let itemURL = enumerator.nextObject() as? URL {
                let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true {
                    continue
                }
                let childComponents = itemURL.standardizedFileURL.pathComponents
                guard childComponents.count > rootComponents.count else { continue }
                let relative = childComponents.dropFirst(rootComponents.count).joined(separator: "/")
                guard !relative.isEmpty else { continue }
                let childRemotePath = normalizedBase.isEmpty ? "/\(relative)" : "\(normalizedBase)/\(relative)"
                let isChildDir = values?.isDirectory == true
                guard let modeOctal = isChildDir ? folderOctal : fileOctal else { continue }
                switch validatedSFTPPath(childRemotePath) {
                case .success(let escChild):
                    commands.append("-chmod \(modeOctal) \(escChild)")
                case .failure(let err):
                    return .failure(err)
                }
            }
        }

        return .success(commands)
    }

    public static func downloadSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        isDirectory: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        metadataPolicy: TransferMetadataPolicy? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath),
            case .success(let escLocal) = validatedSFTPPath(localURL.path)
        else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        do {
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "创建下载目标目录"))
        }
        let effectivePolicy = metadataPolicy ?? config.effectiveTransferMetadataPolicy()
        let preserveMetadata = effectivePolicy.shouldPassSFTPPreserveFlag
        let initialVerb = resumeExisting ? "reget" : "get"
        let initialCommand = buildSFTPTransferCommand(
            verb: initialVerb,
            isDirectory: isDirectory,
            preserveMetadata: preserveMetadata,
            escapedSource: escRemote,
            escapedDestination: escLocal
        )
        let resumeCommand = buildSFTPTransferCommand(
            verb: "reget",
            isDirectory: isDirectory,
            preserveMetadata: preserveMetadata,
            escapedSource: escRemote,
            escapedDestination: escLocal
        )
        let res = runSFTPTransferWithPTY(
            config: config,
            initialCommand: initialCommand,
            resumeCommand: resumeCommand,
            localURL: localURL,
            isUpload: false,
            knownTotalBytes: 0,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
        if case .success = res {
            let sourceURL = buildSFTPURL(config: config, remotePath: remotePath)
            if case .failure(let quarantineError) = FileQuarantine.apply(to: localURL, sourceURL: sourceURL) {
                return .failure(quarantineError)
            }
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, finalSize, finalSize)
        }
        return res
    }

    public struct SFTPDownloadItem: Sendable, Hashable {
        public let remotePath: String
        public let localURL: URL
        public let byteSize: Int64

        public init(remotePath: String, localURL: URL, byteSize: Int64 = 0) {
            self.remotePath = remotePath
            self.localURL = localURL
            self.byteSize = max(0, byteSize)
        }
    }

    internal struct SFTPBatchDownloadPlan: Sendable {
        let commands: [String]
        let totalBytes: Int64
        let timeoutSeconds: TimeInterval
    }

    internal static func buildSFTPBatchDownloadPlan(
        items: [SFTPDownloadItem],
        preserveMetadata: Bool = true
    ) -> Result<SFTPBatchDownloadPlan, FileOpError> {
        var commands: [String] = []
        commands.reserveCapacity(items.count)
        var totalBytes: Int64 = 0

        for item in items {
            let escRemote: String
            switch validatedSFTPPath(item.remotePath) {
            case .success(let escaped): escRemote = escaped
            case .failure(let err): return .failure(err)
            }
            let escLocal: String
            switch validatedSFTPPath(item.localURL.path) {
            case .success(let escaped): escLocal = escaped
            case .failure(let err): return .failure(err)
            }
            commands.append(
                buildSFTPTransferCommand(
                    verb: "get",
                    isDirectory: false,
                    preserveMetadata: preserveMetadata,
                    escapedSource: escRemote,
                    escapedDestination: escLocal
                )
            )
            totalBytes += max(0, item.byteSize)
        }

        let perItemAllowance = Double(items.count) * 10.0
        let byteTransferAllowance = Double(totalBytes) / (256.0 * 1024.0)
        let scaledTimeout = min(7200.0, max(300.0, 300.0 + perItemAllowance + byteTransferAllowance))
        return .success(
            SFTPBatchDownloadPlan(
                commands: commands,
                totalBytes: totalBytes,
                timeoutSeconds: scaledTimeout
            )
        )
    }

    internal static func downloadSFTPBatchPerItem(
        items: [SFTPDownloadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> SFTPBatchItemResults {
        guard !items.isEmpty else {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: false)
        }
        if isCancelled?() == true {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }

        let preserveMetadata = config.effectiveTransferMetadataPolicy().shouldPassSFTPPreserveFlag
        let plan: SFTPBatchDownloadPlan
        switch buildSFTPBatchDownloadPlan(items: items, preserveMetadata: preserveMetadata) {
        case .success(let built): plan = built
        case .failure(let err):
            var failed: [Int: FileOpError] = [:]
            for idx in items.indices { failed[idx] = err }
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        let fm = FileManager.default
        for item in items {
            do {
                try fm.createDirectory(at: item.localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                let err = FileOpError.from(error, action: "mkdir")
                var failed: [Int: FileOpError] = [:]
                for idx in items.indices { failed[idx] = err }
                return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
            }
        }

        let tracker = SFTPBatchProgressTracker(
            itemSizes: items.map { max(0, $0.byteSize) },
            commandPrefix: "get",
            transferPrefix: "Fetching",
            onProgress: onProgress,
            onItemCompleted: onItemCompleted
        )
        onProgress?(0.02, 0, plan.totalBytes)

        let effectiveLimitKBps = bandwidthLimitKBps ?? TaskQueue.currentDownloadBandwidthLimitKBps
        let outcome = runSFTPBatchDetailed(
            config: config,
            commands: plan.commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
            timeoutSeconds: plan.timeoutSeconds,
            executableURL: executableURL,
            isCancelled: isCancelled,
            onStdoutLine: { line in
                tracker.consumeStdoutLine(line)
            },
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        )

        if outcome.cancelled {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }

        var succeeded = Set<Int>()
        var failed: [Int: FileOpError] = [:]

        func finalizeDownloadedItem(_ idx: Int) {
            let item = items[idx]
            let sourceURL = buildSFTPURL(config: config, remotePath: item.remotePath)
            if case .failure(let quarantineError) = FileQuarantine.apply(to: item.localURL, sourceURL: sourceURL) {
                failed[idx] = quarantineError
            } else {
                succeeded.insert(idx)
            }
        }

        if outcome.error == nil {
            tracker.finish()
            for idx in items.indices {
                if fm.fileExists(atPath: items[idx].localURL.path) {
                    finalizeDownloadedItem(idx)
                } else {
                    failed[idx] = FileOpError(message: "Downloaded file missing after SFTP transfer")
                }
            }
            return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
        }

        let batchError = outcome.error!
        let perPathErrors = extractPerPathErrors(
            stderr: outcome.stderr,
            paths: items.map(\.remotePath)
        )

        if items.count == 1 {
            try? fm.removeItem(at: items[0].localURL)
            failed[0] = perPathErrors[0] ?? batchError
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        for idx in items.indices {
            if perPathErrors[idx] == nil, fm.fileExists(atPath: items[idx].localURL.path) {
                finalizeDownloadedItem(idx)
            }
        }

        if succeeded.isEmpty && isGlobalSFTPConnectionError(outcome.stderr) {
            for idx in items.indices {
                try? fm.removeItem(at: items[idx].localURL)
                failed[idx] = batchError
            }
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        let attemptedCount = countAttemptedSFTPBatchCommands(stdout: outcome.stdout, commandPrefix: "get")
        if attemptedCount > 0 && attemptedCount < items.count {
            let abortedIdx = attemptedCount - 1
            if !succeeded.contains(abortedIdx) {
                try? fm.removeItem(at: items[abortedIdx].localURL)
                failed[abortedIdx] = perPathErrors[abortedIdx] ?? batchError
            }
            let remainingIndices = Array(attemptedCount..<items.count).filter { !succeeded.contains($0) && failed[$0] == nil }
            if !remainingIndices.isEmpty {
                return retryRemainingSFTPBatchItems(
                    items: items,
                    remainingIndices: remainingIndices,
                    succeeded: succeeded,
                    failed: failed,
                    onItemCompleted: onItemCompleted
                ) { tailItems, remappedOnItemCompleted in
                    downloadSFTPBatchPerItem(
                        items: tailItems,
                        config: config,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        bandwidthLimitKBps: bandwidthLimitKBps,
                        executableURL: executableURL,
                        isCancelled: isCancelled,
                        onAskpassCreated: onAskpassCreated,
                        onProgress: nil,
                        onItemCompleted: remappedOnItemCompleted,
                        onProcessCreated: onProcessCreated
                    )
                }
            }
        }

        for (idx, err) in perPathErrors where !succeeded.contains(idx) {
            try? fm.removeItem(at: items[idx].localURL)
            failed[idx] = err
        }

        let unresolvedIndices = items.indices.filter { !succeeded.contains($0) && failed[$0] == nil }
        for idx in unresolvedIndices {
            if isCancelled?() == true {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            try? fm.removeItem(at: items[idx].localURL)
            let singleResult = downloadSFTPBatchPerItem(
                items: [items[idx]],
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                bandwidthLimitKBps: bandwidthLimitKBps,
                executableURL: executableURL,
                isCancelled: isCancelled,
                onAskpassCreated: onAskpassCreated,
                onProgress: nil,
                onItemCompleted: nil,
                onProcessCreated: onProcessCreated
            )
            if singleResult.cancelled {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            if singleResult.succeededIndices.contains(0) {
                succeeded.insert(idx)
                onItemCompleted?(idx)
            } else {
                failed[idx] = singleResult.failedErrors[0] ?? batchError
            }
        }

        return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
    }

    public struct SFTPUploadItem: Sendable, Hashable {
        public let localURL: URL
        public let remotePath: String
        public let byteSize: Int64

        public init(localURL: URL, remotePath: String, byteSize: Int64? = nil) {
            self.localURL = localURL
            self.remotePath = remotePath
            if let byteSize {
                self.byteSize = max(0, byteSize)
            } else {
                self.byteSize = max(0, FileService.totalByteSize(of: [localURL]))
            }
        }
    }

    internal struct SFTPBatchUploadPlan: Sendable {
        let commands: [String]
        let totalBytes: Int64
        let timeoutSeconds: TimeInterval
        let plannedItems: [SFTPUploadItem]
        let skippedCount: Int
    }

    internal static func buildSFTPBatchUploadPlan(
        items: [SFTPUploadItem],
        skipRules: [TransferSkipRule] = [],
        precomputedPlan: LocalDirectoryUploadPlanner.UploadPlan? = nil,
        metadataPolicy: TransferMetadataPolicy = .default,
        onItemSkipped: (() -> Void)? = nil
    ) -> Result<SFTPBatchUploadPlan, FileOpError> {
        var commands: [String] = []
        commands.reserveCapacity(items.count)
        var plannedItems: [SFTPUploadItem] = []
        plannedItems.reserveCapacity(items.count)
        var totalBytes: Int64 = 0
        var skippedCount = 0
        let unsafePathError = FileOpError(message: "SFTP 路径不安全或包含非法字符")
        let preserveMetadata = metadataPolicy.shouldPassSFTPPreserveFlag

        let fileOctal: String?
        if let fileMode = metadataPolicy.parsedUploadFileMode {
            switch validatedPOSIXMode(fileMode) {
            case .success(let octal): fileOctal = octal
            case .failure(let err): return .failure(err)
            }
        } else {
            fileOctal = nil
        }

        let folderOctal: String?
        if let folderMode = metadataPolicy.parsedUploadFolderMode {
            switch validatedPOSIXMode(folderMode) {
            case .success(let octal): folderOctal = octal
            case .failure(let err): return .failure(err)
            }
        } else {
            folderOctal = nil
        }

        func appendDirectoryPlan(_ dirPlan: LocalDirectoryUploadPlanner.UploadPlan, for item: SFTPUploadItem) -> FileOpError? {
            if dirPlan.skippedCount == 0 {
                guard case .success(let escLocal) = validatedSFTPPath(item.localURL.path),
                    case .success(let escRemote) = validatedSFTPPath(item.remotePath)
                else {
                    return unsafePathError
                }
                let plannedSize = max(0, dirPlan.totalBytes)
                commands.append(
                    buildSFTPTransferCommand(
                        verb: "put",
                        isDirectory: true,
                        preserveMetadata: preserveMetadata,
                        escapedSource: escLocal,
                        escapedDestination: escRemote
                    )
                )
                if let folderOctal {
                    let targetDirs = dirPlan.directories.isEmpty ? [item.remotePath] : dirPlan.directories
                    for dir in targetDirs {
                        guard case .success(let escDir) = validatedSFTPPath(dir) else {
                            return unsafePathError
                        }
                        commands.append("-chmod \(folderOctal) \(escDir)")
                    }
                }
                if let fileOctal {
                    for file in dirPlan.files {
                        guard case .success(let escFileRemote) = validatedSFTPPath(file.remotePath) else {
                            return unsafePathError
                        }
                        commands.append("-chmod \(fileOctal) \(escFileRemote)")
                    }
                }
                plannedItems.append(SFTPUploadItem(localURL: item.localURL, remotePath: item.remotePath, byteSize: plannedSize))
                totalBytes += plannedSize
                return nil
            }
            skippedCount += dirPlan.skippedCount
            for dir in dirPlan.directories {
                guard case .success(let escDir) = validatedSFTPPath(dir) else {
                    return unsafePathError
                }
                commands.append("-mkdir \(escDir)")
                if let folderOctal {
                    commands.append("-chmod \(folderOctal) \(escDir)")
                }
            }
            for file in dirPlan.files {
                guard case .success(let escLocal) = validatedSFTPPath(file.localURL.path),
                    case .success(let escRemote) = validatedSFTPPath(file.remotePath)
                else {
                    return unsafePathError
                }
                commands.append(
                    buildSFTPTransferCommand(
                        verb: "put",
                        isDirectory: false,
                        preserveMetadata: preserveMetadata,
                        escapedSource: escLocal,
                        escapedDestination: escRemote
                    )
                )
                if let fileOctal {
                    commands.append("-chmod \(fileOctal) \(escRemote)")
                }
                plannedItems.append(SFTPUploadItem(localURL: file.localURL, remotePath: file.remotePath, byteSize: file.size))
                totalBytes += max(0, file.size)
            }
            return nil
        }

        for item in items {
            if items.count == 1, let precomputedPlan {
                if let onItemSkipped, precomputedPlan.skippedCount > 0 {
                    for _ in 0..<precomputedPlan.skippedCount {
                        onItemSkipped()
                    }
                }
                if let err = appendDirectoryPlan(precomputedPlan, for: item) {
                    return .failure(err)
                }
                continue
            }
            if !skipRules.isEmpty {
                let candidate = TransferSkipCandidate(localURL: item.localURL, relativePath: item.remotePath)
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                    skippedCount += 1
                    onItemSkipped?()
                    continue
                }
                if FileService.isRealDirectory(item.localURL) {
                    switch LocalDirectoryUploadPlanner.plan(
                        localURL: item.localURL,
                        remoteRootPath: item.remotePath,
                        skipRules: skipRules,
                        onItemSkipped: onItemSkipped
                    ) {
                    case .success(let dirPlan):
                        if let err = appendDirectoryPlan(dirPlan, for: item) {
                            return .failure(err)
                        }
                        continue
                    case .failure(let err):
                        return .failure(err)
                    }
                }
            }
            guard case .success(let escLocal) = validatedSFTPPath(item.localURL.path),
                case .success(let escRemote) = validatedSFTPPath(item.remotePath)
            else {
                return .failure(unsafePathError)
            }
            commands.append(
                buildSFTPTransferCommand(
                    verb: "put",
                    isDirectory: true,
                    preserveMetadata: preserveMetadata,
                    escapedSource: escLocal,
                    escapedDestination: escRemote
                )
            )
            if metadataPolicy.hasCustomUploadModes {
                let isDir = FileService.isRealDirectory(item.localURL)
                switch buildSFTPPostUploadChmodCommands(
                    localURL: item.localURL,
                    remotePath: item.remotePath,
                    isDirectory: isDir,
                    metadataPolicy: metadataPolicy
                ) {
                case .success(let chmodCommands):
                    commands.append(contentsOf: chmodCommands)
                case .failure(let err):
                    return .failure(err)
                }
            }
            plannedItems.append(item)
            totalBytes += max(0, item.byteSize)
        }

        let perItemAllowance = Double(max(1, plannedItems.count)) * 10.0
        let byteTransferAllowance = Double(totalBytes) / (256.0 * 1024.0)
        let scaledTimeout = min(7200.0, max(300.0, 300.0 + perItemAllowance + byteTransferAllowance))
        return .success(
            SFTPBatchUploadPlan(
                commands: commands,
                totalBytes: totalBytes,
                timeoutSeconds: scaledTimeout,
                plannedItems: plannedItems,
                skippedCount: skippedCount
            ))
    }

    public static func uploadSFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        knownTotalBytes: Int64? = nil,
        metadataPolicy: TransferMetadataPolicy? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard case .success(let escLocal) = validatedSFTPPath(localURL.path),
            case .success(let escRemote) = validatedSFTPPath(remotePath)
        else {
            return .failure(FileOpError(message: "SFTP 路径不安全或包含非法字符"))
        }
        var isLocalDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isLocalDir) else {
            return .failure(FileOpError(message: "本地项目不存在：\(localURL.lastPathComponent)"))
        }
        let total: Int64
        if let knownTotalBytes {
            total = max(0, knownTotalBytes)
        } else if isLocalDir.boolValue {
            total = FileService.totalByteSize(of: [localURL])
        } else {
            total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        }
        let effectivePolicy = metadataPolicy ?? config.effectiveTransferMetadataPolicy()
        let preserveMetadata = effectivePolicy.shouldPassSFTPPreserveFlag
        let initialVerb = resumeExisting ? "reput" : "put"
        let initialCommand = buildSFTPTransferCommand(
            verb: initialVerb,
            isDirectory: isLocalDir.boolValue,
            preserveMetadata: preserveMetadata,
            escapedSource: escLocal,
            escapedDestination: escRemote
        )
        let resumeCommand = buildSFTPTransferCommand(
            verb: "reput",
            isDirectory: isLocalDir.boolValue,
            preserveMetadata: preserveMetadata,
            escapedSource: escLocal,
            escapedDestination: escRemote
        )
        let res = runSFTPTransferWithPTY(
            config: config,
            initialCommand: initialCommand,
            resumeCommand: resumeCommand,
            localURL: localURL,
            isUpload: true,
            knownTotalBytes: total,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
        if case .success = res {
            if effectivePolicy.hasCustomUploadModes,
                case .success(let chmodCommands) = buildSFTPPostUploadChmodCommands(
                    localURL: localURL,
                    remotePath: remotePath,
                    isDirectory: isLocalDir.boolValue,
                    metadataPolicy: effectivePolicy
                ),
                !chmodCommands.isEmpty
            {
                let chmodResult = runSFTPBatch(
                    config: config,
                    commands: chmodCommands,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
                if case .failure(let chmodErr) = chmodResult {
                    let hostLabel = config.port == 22 ? config.host : "\(config.host):\(config.port)"
                    let warning = String(
                        format: GotooL10n.text(
                            "sftp.transcript.postUploadChmodIgnored",
                            defaultValue: "Post-upload chmod was ignored by server for %@: %@"
                        ),
                        remotePath,
                        chmodErr.message
                    )
                    ProtocolTranscriptStore.shared.record(
                        protocolKind: .sftp,
                        direction: .response,
                        host: hostLabel,
                        message: warning
                    )
                }
            }
            onProgress?(1.0, total, total)
        }
        return res
    }

    public static func uploadSFTPBatch(
        items: [SFTPUploadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        taskItem: TaskQueue.TaskItem? = nil,
        skipRules: [TransferSkipRule]? = nil,
        precomputedPlan: LocalDirectoryUploadPlanner.UploadPlan? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        uploadSFTPBatch(
            items: items,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            executableURL: URL(fileURLWithPath: "/usr/bin/sftp"),
            isCancelled: isCancelled,
            taskItem: taskItem,
            skipRules: skipRules,
            precomputedPlan: precomputedPlan,
            onAskpassCreated: nil,
            onProgress: onProgress,
            onItemCompleted: onItemCompleted,
            onProcessCreated: onProcessCreated
        )
    }

    internal static func uploadSFTPBatch(
        items: [SFTPUploadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        executableURL: URL,
        isCancelled: (@Sendable () -> Bool)? = nil,
        taskItem: TaskQueue.TaskItem? = nil,
        skipRules: [TransferSkipRule]? = nil,
        precomputedPlan: LocalDirectoryUploadPlanner.UploadPlan? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard !items.isEmpty else {
            return .success(())
        }
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules(for: config)
        let effectiveMetadataPolicy = config.effectiveTransferMetadataPolicy()
        let plan: SFTPBatchUploadPlan
        switch buildSFTPBatchUploadPlan(
            items: items,
            skipRules: effectiveSkipRules,
            precomputedPlan: precomputedPlan,
            metadataPolicy: effectiveMetadataPolicy
        ) {
        case .success(let built): plan = built
        case .failure(let err): return .failure(err)
        }
        if plan.skippedCount > 0 {
            taskItem?.incrementSkippedCount(by: plan.skippedCount)
        }
        guard !plan.commands.isEmpty else {
            onProgress?(1.0, 0, 0)
            return .success(())
        }

        let tracker = SFTPBatchProgressTracker(
            itemSizes: plan.plannedItems.map { max(0, $0.byteSize) },
            commandPrefix: "put",
            transferPrefix: "Uploading",
            onProgress: onProgress,
            onItemCompleted: onItemCompleted
        )
        onProgress?(0.02, 0, plan.totalBytes)

        let effectiveLimitKBps = bandwidthLimitKBps ?? TaskQueue.currentUploadBandwidthLimitKBps
        let res = runSFTPBatch(
            config: config,
            commands: plan.commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
            timeoutSeconds: plan.timeoutSeconds,
            executableURL: executableURL,
            isCancelled: isCancelled,
            onStdoutLine: { line in
                tracker.consumeStdoutLine(line)
            },
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        ).map { _ in () }

        if case .success = res {
            tracker.finish()
        }
        return res
    }

    internal static func uploadSFTPBatchPerItem(
        items: [SFTPUploadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> SFTPBatchItemResults {
        guard !items.isEmpty else {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: false)
        }
        if isCancelled?() == true {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }
        let effectiveMetadataPolicy = config.effectiveTransferMetadataPolicy()
        let plan: SFTPBatchUploadPlan
        switch buildSFTPBatchUploadPlan(items: items, metadataPolicy: effectiveMetadataPolicy) {
        case .success(let built): plan = built
        case .failure(let err):
            var failed: [Int: FileOpError] = [:]
            for idx in items.indices { failed[idx] = err }
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        let tracker = SFTPBatchProgressTracker(
            itemSizes: items.map { max(0, $0.byteSize) },
            commandPrefix: "put",
            transferPrefix: "Uploading",
            onProgress: onProgress,
            onItemCompleted: onItemCompleted
        )
        onProgress?(0.02, 0, plan.totalBytes)

        let effectiveLimitKBps = bandwidthLimitKBps ?? TaskQueue.currentUploadBandwidthLimitKBps
        let outcome = runSFTPBatchDetailed(
            config: config,
            commands: plan.commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
            timeoutSeconds: plan.timeoutSeconds,
            executableURL: executableURL,
            isCancelled: isCancelled,
            onStdoutLine: { line in
                tracker.consumeStdoutLine(line)
            },
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        )

        if outcome.cancelled {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }
        if outcome.error == nil {
            tracker.finish()
            return SFTPBatchItemResults(
                succeededIndices: Set(items.indices),
                failedErrors: [:],
                cancelled: false
            )
        }

        let batchError = outcome.error!
        var perPathErrors = extractPerPathErrors(stderr: outcome.stderr, paths: items.map(\.remotePath))
        if perPathErrors.isEmpty {
            perPathErrors = extractPerPathErrors(stderr: outcome.stderr, paths: items.map { $0.localURL.path })
        }

        if items.count == 1 {
            return SFTPBatchItemResults(
                succeededIndices: [],
                failedErrors: [0: perPathErrors[0] ?? batchError],
                cancelled: false
            )
        }

        let attemptedCount = countAttemptedSFTPBatchCommands(stdout: outcome.stdout, commandPrefix: "put")
        if attemptedCount == 0 && isGlobalSFTPConnectionError(outcome.stderr) {
            var failed: [Int: FileOpError] = [:]
            for idx in items.indices { failed[idx] = batchError }
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        var succeeded = Set<Int>()
        var failed: [Int: FileOpError] = [:]

        if attemptedCount > 0 && attemptedCount < items.count {
            let abortedIdx = attemptedCount - 1
            for idx in 0..<abortedIdx {
                if let err = perPathErrors[idx] {
                    failed[idx] = err
                } else {
                    succeeded.insert(idx)
                }
            }
            failed[abortedIdx] = perPathErrors[abortedIdx] ?? batchError
            let remainingIndices = Array(attemptedCount..<items.count)
            return retryRemainingSFTPBatchItems(
                items: items,
                remainingIndices: remainingIndices,
                succeeded: succeeded,
                failed: failed,
                onItemCompleted: onItemCompleted
            ) { tailItems, remappedOnItemCompleted in
                uploadSFTPBatchPerItem(
                    items: tailItems,
                    config: config,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    bandwidthLimitKBps: bandwidthLimitKBps,
                    executableURL: executableURL,
                    isCancelled: isCancelled,
                    onAskpassCreated: onAskpassCreated,
                    onProgress: nil,
                    onItemCompleted: remappedOnItemCompleted,
                    onProcessCreated: onProcessCreated
                )
            }
        }

        if !perPathErrors.isEmpty && (attemptedCount >= items.count || attemptedCount == 0) {
            for idx in items.indices {
                if let err = perPathErrors[idx] {
                    failed[idx] = err
                } else {
                    succeeded.insert(idx)
                }
            }
            return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
        }

        for idx in items.indices {
            if isCancelled?() == true {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            let single = uploadSFTPBatchPerItem(
                items: [items[idx]],
                config: config,
                password: password,
                tailscaleRoute: tailscaleRoute,
                bandwidthLimitKBps: bandwidthLimitKBps,
                executableURL: executableURL,
                isCancelled: isCancelled,
                onAskpassCreated: onAskpassCreated,
                onProgress: nil,
                onItemCompleted: nil,
                onProcessCreated: onProcessCreated
            )
            if single.cancelled {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            if single.succeededIndices.contains(0) {
                succeeded.insert(idx)
                onItemCompleted?(idx)
            } else {
                failed[idx] = single.failedErrors[0] ?? batchError
            }
        }
        return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
    }

    internal static func createSFTPDirectoriesBatch(
        config: ServerConnectionConfig,
        remotePaths: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 30,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard !remotePaths.isEmpty else {
            return .success(())
        }
        if isCancelled?() == true {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")
                )
            )
        }
        var commands: [String] = []
        commands.reserveCapacity(remotePaths.count)
        for path in remotePaths {
            switch validatedSFTPPath(path) {
            case .success(let escRemote):
                commands.append("-mkdir \(escRemote)")
            case .failure(let err):
                return .failure(err)
            }
        }
        let scaledTimeout = max(timeoutSeconds, 20.0 + Double(remotePaths.count) * 1.0)
        return runSFTPBatch(
            config: config,
            commands: commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: scaledTimeout,
            executableURL: executableURL,
            ignoreExitStatus: true,
            isCancelled: isCancelled,
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        ).map { _ in () }
    }

    public static func createSFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(
            config: config,
            commands: ["mkdir \(escRemote)"],
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func buildSFTPPostOrderDeleteCommands(
        rootPath: String,
        childrenProvider: (String) -> Result<[FileEntry], FileOpError>,
        isCancelled: () -> Bool = { false }
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []
        var visited: Set<String> = []

        func normalizePath(_ raw: String) -> String {
            var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.contains("//") {
                p = p.replacingOccurrences(of: "//", with: "/")
            }
            if p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p.isEmpty ? "/" : p
        }

        func walk(directoryPath: String) -> FileOpError? {
            if isCancelled() {
                return FileOpError(message: "SFTP 删除已取消")
            }
            let normalized = normalizePath(directoryPath)
            guard visited.insert(normalized).inserted else {
                return nil
            }
            guard case .success(let escDir) = validatedSFTPPath(normalized) else {
                return FileOpError(message: "SFTP 路径包含非法控制字符或换行符")
            }
            let children: [FileEntry]
            switch childrenProvider(normalized) {
            case .success(let list):
                children = list
            case .failure(let err):
                return err
            }
            for child in children {
                if isCancelled() {
                    return FileOpError(message: "SFTP 删除已取消")
                }
                if child.name == "." || child.name == ".." || child.name.isEmpty {
                    continue
                }
                let childPath: String
                if let parsed = RemoteLocationURL.parse(child.url) {
                    childPath = normalizePath(parsed.remotePath)
                } else if !child.url.path.isEmpty && child.url.path != "/" {
                    childPath = normalizePath(child.url.path)
                } else {
                    let prefix = normalized == "/" ? "" : normalized
                    childPath = normalizePath("\(prefix)/\(child.name)")
                }
                let expectedPrefix = normalized == "/" ? "/" : "\(normalized)/"
                guard childPath != "/", childPath != normalized, childPath.hasPrefix(expectedPrefix) else {
                    return FileOpError(message: "检测到越界或非法的 SFTP 子路径：\(child.name)")
                }
                if child.isDirectory && !child.isSymlink {
                    if let err = walk(directoryPath: childPath) {
                        return err
                    }
                } else {
                    guard case .success(let escChild) = validatedSFTPPath(childPath) else {
                        return FileOpError(message: "SFTP 路径包含非法控制字符或换行符")
                    }
                    commands.append("rm \(escChild)")
                }
            }
            commands.append("rmdir \(escDir)")
            return nil
        }

        guard normalizePath(rootPath) != "/" else {
            return .failure(FileOpError(message: "拒绝递归删除远程根目录"))
        }
        if let err = walk(directoryPath: rootPath) {
            return .failure(err)
        }
        return .success(commands)
    }

    public static func deleteSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        guard case .success(let escRemote) = validatedSFTPPath(remotePath) else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        if !isDirectory || isSymlink {
            return runSFTPBatch(
                config: config,
                commands: ["rm \(escRemote)"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { _ in () }
        }
        let commandsResult = buildSFTPPostOrderDeleteCommands(
            rootPath: remotePath,
            childrenProvider: { dirPath in
                listSFTP(
                    config: config,
                    remotePath: dirPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            },
            isCancelled: isCancelled
        )
        switch commandsResult {
        case .failure(let err):
            return .failure(err)
        case .success(let commands):
            guard !commands.isEmpty else {
                return .success(())
            }
            if isCancelled() {
                return .failure(FileOpError(message: "SFTP 删除已取消"))
            }
            return runSFTPBatch(
                config: config,
                commands: commands,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: 120
            ).map { _ in () }
        }
    }

    internal static func deleteSFTPBatchPerItem(
        config: ServerConnectionConfig,
        remotePaths: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        isCancelled: (@Sendable () -> Bool)? = nil,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> SFTPBatchItemResults {
        guard !remotePaths.isEmpty else {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: false)
        }
        if isCancelled?() == true {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }

        var commands: [String] = []
        commands.reserveCapacity(remotePaths.count)
        for path in remotePaths {
            switch validatedSFTPPath(path) {
            case .success(let escRemote):
                commands.append("rm \(escRemote)")
            case .failure(let err):
                var failed: [Int: FileOpError] = [:]
                for idx in remotePaths.indices { failed[idx] = err }
                return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
            }
        }

        let tracker = SFTPBatchProgressTracker(
            itemSizes: Array(repeating: 0, count: remotePaths.count),
            commandPrefix: "rm",
            transferPrefix: "Removing",
            onProgress: nil,
            onItemCompleted: onItemCompleted
        )
        let scaledTimeout = max(60.0, 25.0 + Double(remotePaths.count) * 2.0)
        let outcome = runSFTPBatchDetailed(
            config: config,
            commands: commands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: scaledTimeout,
            executableURL: executableURL,
            isCancelled: isCancelled,
            onStdoutLine: { line in
                tracker.consumeStdoutLine(line)
            },
            onAskpassCreated: onAskpassCreated,
            onProcessCreated: onProcessCreated
        )

        if outcome.cancelled {
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: [:], cancelled: true)
        }
        if outcome.error == nil {
            tracker.finish()
            return SFTPBatchItemResults(
                succeededIndices: Set(remotePaths.indices),
                failedErrors: [:],
                cancelled: false
            )
        }

        let batchError = outcome.error!
        let perPathErrors = extractPerPathErrors(stderr: outcome.stderr, paths: remotePaths)
        if remotePaths.count == 1 {
            return SFTPBatchItemResults(
                succeededIndices: [],
                failedErrors: [0: perPathErrors[0] ?? batchError],
                cancelled: false
            )
        }

        let attemptedCount = countAttemptedSFTPBatchCommands(stdout: outcome.stdout, commandPrefix: "rm")
        if attemptedCount == 0 && isGlobalSFTPConnectionError(outcome.stderr) {
            var failed: [Int: FileOpError] = [:]
            for idx in remotePaths.indices { failed[idx] = batchError }
            return SFTPBatchItemResults(succeededIndices: [], failedErrors: failed, cancelled: false)
        }

        var succeeded = Set<Int>()
        var failed: [Int: FileOpError] = [:]

        if attemptedCount > 0 && attemptedCount < remotePaths.count {
            let abortedIdx = attemptedCount - 1
            for idx in 0..<abortedIdx {
                if let err = perPathErrors[idx] {
                    failed[idx] = err
                } else {
                    succeeded.insert(idx)
                }
            }
            failed[abortedIdx] = perPathErrors[abortedIdx] ?? batchError
            let remainingIndices = Array(attemptedCount..<remotePaths.count)
            return retryRemainingSFTPBatchItems(
                items: remotePaths,
                remainingIndices: remainingIndices,
                succeeded: succeeded,
                failed: failed,
                onItemCompleted: onItemCompleted
            ) { tailPaths, remappedOnItemCompleted in
                deleteSFTPBatchPerItem(
                    config: config,
                    remotePaths: tailPaths,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    executableURL: executableURL,
                    isCancelled: isCancelled,
                    onAskpassCreated: onAskpassCreated,
                    onItemCompleted: remappedOnItemCompleted,
                    onProcessCreated: onProcessCreated
                )
            }
        }

        if !perPathErrors.isEmpty && (attemptedCount >= remotePaths.count || attemptedCount == 0) {
            for idx in remotePaths.indices {
                if let err = perPathErrors[idx] {
                    failed[idx] = err
                } else {
                    succeeded.insert(idx)
                }
            }
            return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
        }

        for idx in remotePaths.indices {
            if isCancelled?() == true {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            let single = deleteSFTPBatchPerItem(
                config: config,
                remotePaths: [remotePaths[idx]],
                password: password,
                tailscaleRoute: tailscaleRoute,
                executableURL: executableURL,
                isCancelled: isCancelled,
                onAskpassCreated: onAskpassCreated,
                onItemCompleted: nil,
                onProcessCreated: onProcessCreated
            )
            if single.cancelled {
                return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: true)
            }
            if single.succeededIndices.contains(0) {
                succeeded.insert(idx)
                onItemCompleted?(idx)
            } else {
                failed[idx] = single.failedErrors[0] ?? batchError
            }
        }
        return SFTPBatchItemResults(succeededIndices: succeeded, failedErrors: failed, cancelled: false)
    }

    internal static func countAttemptedSFTPBatchCommands(stdout: String, commandPrefix: String) -> Int {
        let prefixWithSpace = "\(commandPrefix) "
        let nonFatalPrefixWithSpace = "-\(commandPrefix) "
        var count = 0
        for rawLine in stdout.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("sftp>") else { continue }
            let remainder = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix(prefixWithSpace) || remainder.hasPrefix(nonFatalPrefixWithSpace) {
                count += 1
            }
        }
        return count
    }

    internal static func extractPerPathErrors(stderr: String, paths: [String]) -> [Int: FileOpError] {
        guard !stderr.isEmpty, !paths.isEmpty else { return [:] }
        let orderedCandidates = paths.enumerated()
            .filter { !$0.element.isEmpty && $0.element != "/" }
            .sorted { $0.element.count > $1.element.count }
        guard !orderedCandidates.isEmpty else { return [:] }

        var errors: [Int: FileOpError] = [:]
        for rawLine in stderr.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for (idx, candidate) in orderedCandidates {
                if trimmed.contains(candidate) {
                    if errors[idx] == nil {
                        errors[idx] = FileOpError(
                            message: friendlySSHErrorMessage(from: trimmed, fallback: trimmed)
                        )
                    }
                    break
                }
            }
        }
        return errors
    }

    internal static func isGlobalSFTPConnectionError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        let markers = [
            "connection refused",
            "could not resolve hostname",
            "nodename nor servname provided",
            "operation timed out",
            "connection timed out",
            "host key verification failed",
            "unprotected private key file",
            "authentication failed",
            "connection closed",
            "broken pipe",
            "ssh_exchange_identification",
        ]
        return markers.contains { lower.contains($0) }
    }

    public static func renameSFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let escFrom) = validatedSFTPPath(fromPath),
            case .success(let escTo) = validatedSFTPPath(toPath)
        else {
            return .failure(FileOpError(message: "SFTP 路径包含非法控制字符或换行符"))
        }
        return runSFTPBatch(
            config: config,
            commands: ["rename \(escFrom) \(escTo)"],
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func effectiveDirectoryMode(from mode: Int, addDirectoryExecuteBit: Bool) -> Int {
        guard addDirectoryExecuteBit else {
            return mode
        }
        var dirMode = mode
        if (dirMode & 0o400) != 0 {
            dirMode |= 0o100
        }
        if (dirMode & 0o040) != 0 {
            dirMode |= 0o010
        }
        if (dirMode & 0o004) != 0 {
            dirMode |= 0o001
        }
        return dirMode
    }

    public static func buildSFTPRecursiveChmodCommands(
        rootPath: String,
        mode: Int,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        childrenProvider: (String) -> Result<[FileEntry], FileOpError>,
        isCancelled: () -> Bool = { false }
    ) -> Result<[String], FileOpError> {
        let fileOctalMode: String
        switch validatedPOSIXMode(mode) {
        case .success(let octal): fileOctalMode = octal
        case .failure(let err): return .failure(err)
        }
        let dirMode = effectiveDirectoryMode(from: mode, addDirectoryExecuteBit: addDirectoryExecuteBit)
        let dirOctalMode: String
        switch validatedPOSIXMode(dirMode) {
        case .success(let octal): dirOctalMode = octal
        case .failure(let err): return .failure(err)
        }

        var commands: [String] = []
        var visited: Set<String> = []

        func normalizePath(_ raw: String) -> String {
            var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.contains("//") {
                p = p.replacingOccurrences(of: "//", with: "/")
            }
            if p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p.isEmpty ? "/" : p
        }

        func walk(directoryPath: String) -> FileOpError? {
            if isCancelled() {
                return FileOpError(message: GotooL10n.text("sftp.error.chmodCancelled", defaultValue: "SFTP permission update was cancelled"))
            }
            let normalized = normalizePath(directoryPath)
            guard visited.insert(normalized).inserted else {
                return nil
            }
            let escDir: String
            switch validatedSFTPPath(normalized) {
            case .success(let escaped): escDir = escaped
            case .failure(let err): return err
            }
            if scope == .all || scope == .directoriesOnly {
                commands.append("chmod \(dirOctalMode) \(escDir)")
            }

            let children: [FileEntry]
            switch childrenProvider(normalized) {
            case .success(let list):
                children = list
            case .failure(let err):
                return err
            }
            for child in children {
                if isCancelled() {
                    return FileOpError(message: GotooL10n.text("sftp.error.chmodCancelled", defaultValue: "SFTP permission update was cancelled"))
                }
                if child.name == "." || child.name == ".." || child.name.isEmpty {
                    continue
                }
                if child.isSymlink {
                    continue
                }
                let childPath: String
                if let parsed = RemoteLocationURL.parse(child.url) {
                    childPath = normalizePath(parsed.remotePath)
                } else if !child.url.path.isEmpty && child.url.path != "/" {
                    childPath = normalizePath(child.url.path)
                } else {
                    let prefix = normalized == "/" ? "" : normalized
                    childPath = normalizePath("\(prefix)/\(child.name)")
                }
                let expectedPrefix = normalized == "/" ? "/" : "\(normalized)/"
                guard childPath != "/", childPath != normalized, childPath.hasPrefix(expectedPrefix) else {
                    return FileOpError(
                        message: String(
                            format: GotooL10n.text("sftp.error.outOfBoundsChild", defaultValue: "Detected out-of-bounds or invalid SFTP child path: %@"),
                            child.name
                        )
                    )
                }
                if child.isDirectory {
                    if let err = walk(directoryPath: childPath) {
                        return err
                    }
                } else if scope == .all || scope == .filesOnly {
                    switch validatedSFTPPath(childPath) {
                    case .success(let escChild):
                        commands.append("chmod \(fileOctalMode) \(escChild)")
                    case .failure(let err):
                        return err
                    }
                }
            }
            return nil
        }

        guard normalizePath(rootPath) != "/" else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.refuseRecursiveRootChmod",
                        defaultValue: "Refusing to recursively change permissions on remote root '/'"
                    )
                )
            )
        }
        if let err = walk(directoryPath: rootPath) {
            return .failure(err)
        }
        return .success(commands)
    }

    public static func chmodSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        mode: Int,
        recursive: Bool = false,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        let octalMode: String
        switch validatedPOSIXMode(mode) {
        case .success(let octal): octalMode = octal
        case .failure(let err): return .failure(err)
        }
        let escRemote: String
        switch validatedSFTPPath(remotePath) {
        case .success(let escaped): escRemote = escaped
        case .failure(let err): return .failure(err)
        }
        if !recursive {
            return runSFTPBatch(
                config: config,
                commands: ["chmod \(octalMode) \(escRemote)"],
                password: password,
                tailscaleRoute: tailscaleRoute
            ).map { _ in () }
        }
        let commandsResult = buildSFTPRecursiveChmodCommands(
            rootPath: remotePath,
            mode: mode,
            scope: scope,
            addDirectoryExecuteBit: addDirectoryExecuteBit,
            childrenProvider: { dirPath in
                listSFTP(
                    config: config,
                    remotePath: dirPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            },
            isCancelled: isCancelled
        )
        switch commandsResult {
        case .failure(let err):
            return .failure(err)
        case .success(let commands):
            guard !commands.isEmpty else {
                return .success(())
            }
            if isCancelled() {
                return .failure(
                    FileOpError(message: GotooL10n.text("sftp.error.chmodCancelled", defaultValue: "SFTP permission update was cancelled"))
                )
            }
            return runSFTPBatch(
                config: config,
                commands: commands,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: 120
            ).map { _ in () }
        }
    }

    public struct RemoteOwnershipSpec: Sendable, Equatable {
        public let owner: String?
        public let group: String?

        public var numericUID: UInt32? {
            guard let owner, !owner.isEmpty, owner.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
            return UInt32(owner)
        }

        public var numericGID: UInt32? {
            guard let group, !group.isEmpty, group.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
            return UInt32(group)
        }

        public var isNumericOnly: Bool {
            (owner == nil || numericUID != nil) && (group == nil || numericGID != nil)
        }

        public var sshOwnershipArgument: String {
            switch (owner, group) {
            case (let owner?, let group?):
                return "\(owner):\(group)"
            case (let owner?, nil):
                return owner
            case (nil, let group?):
                return ":\(group)"
            case (nil, nil):
                return ""
            }
        }
    }

    private static func isValidOwnershipToken(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 64 else {
            return false
        }
        guard let first = token.unicodeScalars.first else {
            return false
        }
        let isFirstValid =
            (first.value >= 0x41 && first.value <= 0x5A)
            || (first.value >= 0x61 && first.value <= 0x7A)
            || (first.value >= 0x30 && first.value <= 0x39)
            || first.value == 0x5F
        guard isFirstValid else {
            return false
        }
        return token.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar.value == 0x5F
                || scalar.value == 0x2D
                || scalar.value == 0x2E
        }
    }

    public static func validatedRemoteOwnershipSpec(
        owner rawOwner: String?,
        group rawGroup: String?
    ) -> Result<RemoteOwnershipSpec, FileOpError> {
        let owner: String?
        if let rawOwner, !rawOwner.isEmpty {
            guard isValidOwnershipToken(rawOwner) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "sftp.error.invalidOwnershipSpec",
                            defaultValue: "Invalid owner or group name. Use letters, digits, '_', '.', or '-' without spaces, colons, or leading '-'."
                        )
                    )
                )
            }
            owner = rawOwner
        } else {
            owner = nil
        }

        let group: String?
        if let rawGroup, !rawGroup.isEmpty {
            guard isValidOwnershipToken(rawGroup) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "sftp.error.invalidOwnershipSpec",
                            defaultValue: "Invalid owner or group name. Use letters, digits, '_', '.', or '-' without spaces, colons, or leading '-'."
                        )
                    )
                )
            }
            group = rawGroup
        } else {
            group = nil
        }

        guard owner != nil || group != nil else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.emptyOwnershipSpec",
                        defaultValue: "Specify at least an owner or a group to update."
                    )
                )
            )
        }

        return .success(RemoteOwnershipSpec(owner: owner, group: group))
    }

    private static func normalizedRemoteChownPath(_ rawPath: String) -> Result<String, FileOpError> {
        if case .failure(let err) = validatedSFTPPath(rawPath) {
            return .failure(err)
        }
        var p = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while p.contains("//") {
            p = p.replacingOccurrences(of: "//", with: "/")
        }
        if p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return .success(p.isEmpty ? "/" : p)
    }

    public static func buildSSHChownCommand(
        remotePath: String,
        owner: String?,
        group: String?,
        recursive: Bool,
        scope: RemoteRecursiveScope = .all
    ) -> Result<String, FileOpError> {
        let spec: RemoteOwnershipSpec
        switch validatedRemoteOwnershipSpec(owner: owner, group: group) {
        case .success(let valid): spec = valid
        case .failure(let err): return .failure(err)
        }

        let normalizedPath: String
        switch normalizedRemoteChownPath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        if recursive && normalizedPath == "/" {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.refuseRecursiveRootChown",
                        defaultValue: "Refusing to recursively change ownership on remote root '/'"
                    )
                )
            )
        }

        let quotedSpec = QuickLaunchService.shellQuote(spec.sshOwnershipArgument)
        let quotedPath = QuickLaunchService.shellQuote(normalizedPath)
        if !recursive {
            return .success("chown -h -- \(quotedSpec) \(quotedPath)")
        }

        switch scope {
        case .all:
            return .success("find \(quotedPath) ! -type l -exec chown -- \(quotedSpec) {} +")
        case .filesOnly:
            return .success("find \(quotedPath) -type f -exec chown -- \(quotedSpec) {} +")
        case .directoriesOnly:
            return .success("find \(quotedPath) -type d -exec chown -- \(quotedSpec) {} +")
        }
    }

    public static func buildSFTPRecursiveChownCommands(
        rootPath: String,
        owner: String?,
        group: String?,
        recursive: Bool,
        scope: RemoteRecursiveScope = .all,
        childrenProvider: (String) -> Result<[FileEntry], FileOpError>,
        isCancelled: () -> Bool = { false }
    ) -> Result<[String], FileOpError> {
        let spec: RemoteOwnershipSpec
        switch validatedRemoteOwnershipSpec(owner: owner, group: group) {
        case .success(let valid): spec = valid
        case .failure(let err): return .failure(err)
        }
        guard spec.isNumericOnly else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.chownNumericRequired",
                        defaultValue: "SSH shell access is unavailable on this server. Use numeric UID/GID values to change ownership over SFTP."
                    )
                )
            )
        }

        let normalizedRoot: String
        switch normalizedRemoteChownPath(rootPath) {
        case .success(let valid): normalizedRoot = valid
        case .failure(let err): return .failure(err)
        }

        var commands: [String] = []

        func appendOwnershipCommands(forEscapedPath escPath: String) {
            if let uid = spec.numericUID {
                commands.append("chown \(uid) \(escPath)")
            }
            if let gid = spec.numericGID {
                commands.append("chgrp \(gid) \(escPath)")
            }
        }

        if !recursive {
            switch validatedSFTPPath(normalizedRoot) {
            case .success(let escRoot):
                appendOwnershipCommands(forEscapedPath: escRoot)
                return .success(commands)
            case .failure(let err):
                return .failure(err)
            }
        }

        guard normalizedRoot != "/" else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.refuseRecursiveRootChown",
                        defaultValue: "Refusing to recursively change ownership on remote root '/'"
                    )
                )
            )
        }

        var visited: Set<String> = []

        func normalizePath(_ raw: String) -> String {
            var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.contains("//") {
                p = p.replacingOccurrences(of: "//", with: "/")
            }
            if p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p.isEmpty ? "/" : p
        }

        func walk(directoryPath: String) -> FileOpError? {
            if isCancelled() {
                return FileOpError(message: GotooL10n.text("sftp.error.chownCancelled", defaultValue: "SFTP ownership update was cancelled"))
            }
            let normalized = normalizePath(directoryPath)
            guard visited.insert(normalized).inserted else {
                return nil
            }
            let escDir: String
            switch validatedSFTPPath(normalized) {
            case .success(let escaped): escDir = escaped
            case .failure(let err): return err
            }
            if scope == .all || scope == .directoriesOnly {
                appendOwnershipCommands(forEscapedPath: escDir)
            }

            let children: [FileEntry]
            switch childrenProvider(normalized) {
            case .success(let list):
                children = list
            case .failure(let err):
                return err
            }
            for child in children {
                if isCancelled() {
                    return FileOpError(message: GotooL10n.text("sftp.error.chownCancelled", defaultValue: "SFTP ownership update was cancelled"))
                }
                if child.name == "." || child.name == ".." || child.name.isEmpty {
                    continue
                }
                if child.isSymlink {
                    continue
                }
                let childPath: String
                if let parsed = RemoteLocationURL.parse(child.url) {
                    childPath = normalizePath(parsed.remotePath)
                } else if !child.url.path.isEmpty && child.url.path != "/" {
                    childPath = normalizePath(child.url.path)
                } else {
                    let prefix = normalized == "/" ? "" : normalized
                    childPath = normalizePath("\(prefix)/\(child.name)")
                }
                let expectedPrefix = normalized == "/" ? "/" : "\(normalized)/"
                guard childPath != "/", childPath != normalized, childPath.hasPrefix(expectedPrefix) else {
                    return FileOpError(
                        message: String(
                            format: GotooL10n.text("sftp.error.outOfBoundsChild", defaultValue: "Detected out-of-bounds or invalid SFTP child path: %@"),
                            child.name
                        )
                    )
                }
                if child.isDirectory {
                    if let err = walk(directoryPath: childPath) {
                        return err
                    }
                } else if scope == .all || scope == .filesOnly {
                    switch validatedSFTPPath(childPath) {
                    case .success(let escChild):
                        appendOwnershipCommands(forEscapedPath: escChild)
                    case .failure(let err):
                        return err
                    }
                }
            }
            return nil
        }

        if let err = walk(directoryPath: normalizedRoot) {
            return .failure(err)
        }
        return .success(commands)
    }

    internal static func shouldFallbackToSFTPChown(sshErrorMessage: String) -> Bool {
        if isSSHShellUnavailableError(stderr: sshErrorMessage) {
            return true
        }
        let localizedUnavailable = GotooL10n.text(
            "remoteArchive.error.sshShellUnavailable",
            defaultValue: "SSH shell access is unavailable on this server. Remote archive commands require SSH command execution."
        )
        if sshErrorMessage == localizedUnavailable {
            return true
        }
        return sshErrorMessage.lowercased().contains("ssh shell access is unavailable")
    }

    internal static func chownSFTPWithExecutors(
        remotePath: String,
        owner: String?,
        group: String?,
        recursive: Bool = false,
        scope: RemoteRecursiveScope = .all,
        runSSH: @escaping @Sendable (String) async -> Result<String, FileOpError>,
        listDirectory: @escaping @Sendable (String) -> Result<[FileEntry], FileOpError>,
        runSFTPBatchCommands: @escaping @Sendable ([String]) async -> OpResult,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> OpResult {
        if isCancelled() || Task.isCancelled {
            return .failure(
                FileOpError(message: GotooL10n.text("sftp.error.chownCancelled", defaultValue: "SFTP ownership update was cancelled"))
            )
        }
        let spec: RemoteOwnershipSpec
        switch validatedRemoteOwnershipSpec(owner: owner, group: group) {
        case .success(let valid): spec = valid
        case .failure(let err): return .failure(err)
        }

        let sshCommand: String
        switch buildSSHChownCommand(
            remotePath: remotePath,
            owner: spec.owner,
            group: spec.group,
            recursive: recursive,
            scope: scope
        ) {
        case .success(let cmd): sshCommand = cmd
        case .failure(let err): return .failure(err)
        }

        let sshResult = await runSSH(sshCommand)
        if isCancelled() || Task.isCancelled {
            return .failure(
                FileOpError(message: GotooL10n.text("sftp.error.chownCancelled", defaultValue: "SFTP ownership update was cancelled"))
            )
        }
        switch sshResult {
        case .success:
            return .success(())
        case .failure(let sshErr):
            guard shouldFallbackToSFTPChown(sshErrorMessage: sshErr.message) else {
                return .failure(sshErr)
            }
            guard spec.isNumericOnly else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "sftp.error.chownNumericRequired",
                            defaultValue: "SSH shell access is unavailable on this server. Use numeric UID/GID values to change ownership over SFTP."
                        )
                    )
                )
            }
            let batchResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                buildSFTPRecursiveChownCommands(
                    rootPath: remotePath,
                    owner: spec.owner,
                    group: spec.group,
                    recursive: recursive,
                    scope: scope,
                    childrenProvider: listDirectory,
                    isCancelled: isCancelled
                )
            }
            switch batchResult {
            case .failure(let err):
                return .failure(err)
            case .success(let commands):
                guard !commands.isEmpty else {
                    return .success(())
                }
                if isCancelled() || Task.isCancelled {
                    return .failure(
                        FileOpError(message: GotooL10n.text("sftp.error.chownCancelled", defaultValue: "SFTP ownership update was cancelled"))
                    )
                }
                return await runSFTPBatchCommands(commands)
            }
        }
    }

    public static func chownSFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        owner: String?,
        group: String?,
        recursive: Bool = false,
        scope: RemoteRecursiveScope = .all,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> OpResult {
        await chownSFTPWithExecutors(
            remotePath: remotePath,
            owner: owner,
            group: group,
            recursive: recursive,
            scope: scope,
            runSSH: { command in
                await runSSHCommand(
                    config: config,
                    remoteCommand: command,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: recursive ? 120 : 30
                )
            },
            listDirectory: { dirPath in
                listSFTP(
                    config: config,
                    remotePath: dirPath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            },
            runSFTPBatchCommands: { commands in
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    runSFTPBatch(
                        config: config,
                        commands: commands,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        timeoutSeconds: recursive ? 120 : 25,
                        isCancelled: isCancelled
                    ).map { _ in () }
                }
            },
            isCancelled: isCancelled
        )
    }

    public static func buildSFTPSymlinkCommand(targetPath: String, linkPath: String) -> Result<String, FileOpError> {
        let escTarget: String
        switch validatedSFTPSymlinkTarget(targetPath) {
        case .success(let escaped): escTarget = escaped
        case .failure(let err): return .failure(err)
        }
        let escLink: String
        switch validatedSFTPPath(linkPath) {
        case .success(let escaped): escLink = escaped
        case .failure(let err): return .failure(err)
        }
        return .success("ln -s \(escTarget) \(escLink)")
    }

    public static func createSFTPSymlink(
        config: ServerConnectionConfig,
        targetPath: String,
        linkPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        let command: String
        switch buildSFTPSymlinkCommand(targetPath: targetPath, linkPath: linkPath) {
        case .success(let cmd): command = cmd
        case .failure(let err): return .failure(err)
        }
        return runSFTPBatch(
            config: config,
            commands: [command],
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    // MARK: - 远程归档操作（基于非交互式 /usr/bin/ssh）

    public enum RemoteArchiveFormat: String, Sendable, CaseIterable {
        case tarGz = "tar.gz"
        case zip = "zip"
    }

    public enum RemoteExtractFormat: String, Sendable, Equatable {
        case tar
        case tarGz
        case zip
    }

    public static func detectRemoteArchiveFormat(for filename: String) -> RemoteExtractFormat? {
        let lower = filename.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") {
            return .tarGz
        }
        if lower.hasSuffix(".tar") {
            return .tar
        }
        if lower.hasSuffix(".zip") {
            return .zip
        }
        return nil
    }

    public static func isSupportedRemoteArchive(name: String) -> Bool {
        detectRemoteArchiveFormat(for: name) != nil
    }

    public static func validateRemoteShellPath(_ path: String) -> Result<String, FileOpError> {
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.invalidControlChars",
                        defaultValue: "Remote path contains illegal control characters or newlines"
                    )
                )
            )
        }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.emptyPath", defaultValue: "Remote path cannot be empty"))
            )
        }
        if trimmed.split(separator: "/").contains("..") {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.pathTraversal", defaultValue: "Remote path cannot contain '..' segments"))
            )
        }
        return .success(trimmed)
    }

    private static func validateRemoteShellFilename(_ name: String) -> Result<String, FileOpError> {
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sftp.error.invalidControlChars",
                        defaultValue: "Remote path contains illegal control characters or newlines"
                    )
                )
            )
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed != ".",
            trimmed != "..",
            !trimmed.contains("/")
        else {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.invalidItemName", defaultValue: "Invalid remote filename"))
            )
        }
        return .success(trimmed)
    }

    public static func buildRemoteCompressCommand(
        directoryPath: String,
        itemNames: [String],
        archiveName: String,
        format: RemoteArchiveFormat
    ) -> Result<String, FileOpError> {
        guard !itemNames.isEmpty else {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.noItemsSelected", defaultValue: "No remote items selected to compress"))
            )
        }
        let validDir: String
        switch validateRemoteShellPath(directoryPath) {
        case .success(let dir): validDir = dir
        case .failure(let err): return .failure(err)
        }
        let validArchive: String
        switch validateRemoteShellFilename(archiveName) {
        case .success(let name): validArchive = name
        case .failure(let err): return .failure(err)
        }
        var quotedItems: [String] = []
        quotedItems.reserveCapacity(itemNames.count)
        for item in itemNames {
            switch validateRemoteShellFilename(item) {
            case .success(let validName):
                quotedItems.append(QuickLaunchService.shellQuote(validName))
            case .failure(let err):
                return .failure(err)
            }
        }
        let quotedDir = QuickLaunchService.shellQuote(validDir)
        let quotedArchive = QuickLaunchService.shellQuote(validArchive)
        let joinedItems = quotedItems.joined(separator: " ")
        switch format {
        case .tarGz:
            return .success("cd \(quotedDir) && tar -czf \(quotedArchive) -- \(joinedItems)")
        case .zip:
            return .success("cd \(quotedDir) && zip -r \(quotedArchive) -- \(joinedItems)")
        }
    }

    public static func buildRemoteExtractCommand(
        archivePath: String,
        destinationDirectory: String
    ) -> Result<String, FileOpError> {
        let validArchive: String
        switch validateRemoteShellPath(archivePath) {
        case .success(let path): validArchive = path
        case .failure(let err): return .failure(err)
        }
        let validDest: String
        switch validateRemoteShellPath(destinationDirectory) {
        case .success(let dir): validDest = dir
        case .failure(let err): return .failure(err)
        }
        let filename = (validArchive as NSString).lastPathComponent
        guard let format = detectRemoteArchiveFormat(for: filename) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteArchive.error.unsupportedFormat",
                        defaultValue: "Unsupported remote archive format. Supported formats: .tar, .tar.gz, .tgz, .zip."
                    )
                )
            )
        }
        let quotedArchive = QuickLaunchService.shellQuote(validArchive)
        let quotedDest = QuickLaunchService.shellQuote(validDest)
        switch format {
        case .tarGz:
            return .success("tar -xzf \(quotedArchive) -C \(quotedDest)")
        case .tar:
            return .success("tar -xf \(quotedArchive) -C \(quotedDest)")
        case .zip:
            return .success("unzip -o \(quotedArchive) -d \(quotedDest)")
        }
    }

    public static func isRemotePathSelfOrDescendant(source: String, destination: String) -> Bool {
        let normalizedSource = normalizeRemoteCopyComparisonPath(source)
        let normalizedDest = normalizeRemoteCopyComparisonPath(destination)
        guard !normalizedSource.isEmpty, !normalizedDest.isEmpty else {
            return false
        }
        if normalizedDest == normalizedSource {
            return true
        }
        if normalizedSource == "/" {
            return normalizedDest.hasPrefix("/")
        }
        return normalizedDest.hasPrefix(normalizedSource + "/")
    }

    private static func normalizeRemoteCopyComparisonPath(_ path: String) -> String {
        var normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    public static func buildRemoteCopyCommand(
        fromPath: String,
        toPath: String,
        overwrite: Bool = false
    ) -> Result<String, FileOpError> {
        let validFrom: String
        switch validateRemoteShellPath(fromPath) {
        case .success(let path): validFrom = path
        case .failure(let err): return .failure(err)
        }
        let validTo: String
        switch validateRemoteShellPath(toPath) {
        case .success(let path): validTo = path
        case .failure(let err): return .failure(err)
        }
        let normalizedFrom = normalizeRemoteCopyComparisonPath(validFrom)
        let normalizedTo = normalizeRemoteCopyComparisonPath(validTo)
        if normalizedFrom == "/" || normalizedTo == "/" || normalizedFrom == "~" || normalizedTo == "~" {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteCopy.error.invalidCopyTarget",
                        defaultValue: "Invalid remote copy source or destination path"
                    )
                )
            )
        }
        if isRemotePathSelfOrDescendant(source: validFrom, destination: validTo) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteCopy.error.cannotCopyIntoSelf",
                        defaultValue: "Cannot copy an item into itself or one of its subfolders"
                    )
                )
            )
        }
        let quotedFrom = QuickLaunchService.shellQuote(validFrom)
        let quotedTo = QuickLaunchService.shellQuote(validTo)
        if overwrite {
            return .success("rm -rf -- \(quotedTo) && cp -Rp -- \(quotedFrom) \(quotedTo)")
        }
        return .success("cp -Rp -- \(quotedFrom) \(quotedTo)")
    }

    public static func buildRemoteReadPrefixCommand(
        remotePath: String,
        maxBytes: Int
    ) -> Result<String, FileOpError> {
        guard maxBytes > 0 else {
            return .failure(FileOpError(message: "Remote prefix byte limit must be positive"))
        }
        let validPath: String
        switch validateRemoteShellPath(remotePath) {
        case .success(let path): validPath = path
        case .failure(let err): return .failure(err)
        }
        let quotedPath = QuickLaunchService.shellQuote(validPath)
        return .success("head -c \(maxBytes) -- \(quotedPath)")
    }

    public static func buildSSHCommandArguments(
        for config: ServerConnectionConfig,
        remoteCommand: String,
        usePasswordAuth: Bool = false,
        tailscaleRoute: TailscaleDialRoute? = nil,
        controlSocketPath: String? = nil
    ) -> Result<[String], FileOpError> {
        let built = SSHConnectionService.buildLaunchSpec(
            for: .savedServer(config),
            initialRemotePath: nil,
            tailscaleCLIPath: nil,
            fallbackUsername: NSUserName(),
            tailscaleDialRoute: tailscaleRoute
        )
        let spec: SSHProcessSpec
        switch built {
        case .success(let s): spec = s
        case .failure(let err): return .failure(err)
        }

        var args: [String] = [
            "-T",
            "-o", "ConnectTimeout=10",
        ]
        if usePasswordAuth {
            args.append(contentsOf: [
                "-o", "PreferredAuthentications=publickey,keyboard-interactive,password",
                "-o", "NumberOfPasswordPrompts=1",
            ])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }
        if let controlSocketPath, !controlSocketPath.isEmpty {
            let persistSeconds = config.effectiveControlPersistSeconds ?? SSHControlMasterPool.defaultControlPersistSeconds
            args.append(
                contentsOf: SSHControlMasterPool.controlMasterArguments(
                    socketPath: controlSocketPath,
                    persistSeconds: persistSeconds
                )
            )
        }
        args.append(contentsOf: spec.arguments)
        args.append(remoteCommand)
        return .success(args)
    }

    public enum SFTPPrefixReadError: Error, Sendable, Equatable {
        case shellUnavailable(String)
        case cancelled
        case failed(String)

        public var message: String {
            switch self {
            case .shellUnavailable(let msg), .failed(let msg):
                return msg
            case .cancelled:
                return GotooL10n.text("remoteArchive.error.cancelled", defaultValue: "Remote archive operation was cancelled")
            }
        }
    }

    public static func isSSHShellUnavailableError(
        stderr rawStderr: String,
        stdout: String = ""
    ) -> Bool {
        let combined = [rawStderr, stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let lower = combined.lowercased()
        return lower.contains("allows sftp connections only")
            || lower.contains("sftp only")
            || lower.contains("sftp-only")
            || lower.contains("shell access is not enabled")
            || lower.contains("shell access is disabled")
            || lower.contains("shell is disabled")
            || lower.contains("shell not allowed")
            || lower.contains("restricted shell")
            || lower.contains("rssh")
            || lower.contains("scponly")
            || lower.contains("no shell")
            || lower.contains("nologin")
            || lower.contains("/bin/false")
            || lower.contains("command not allowed")
            || lower.contains("exec not allowed")
            || lower.contains("exec request failed")
            || lower.contains("subsystem request failed")
            || lower.contains("interactive shell")
            || lower.contains("pty allocation request failed")
    }

    public static func isRemoteCopySSHUnsupportedError(
        stderr rawStderr: String,
        stdout: String = "",
        exitCode: Int32 = 1
    ) -> Bool {
        if isSSHShellUnavailableError(stderr: rawStderr, stdout: stdout) {
            return true
        }
        let combined = [rawStderr, stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let lower = combined.lowercased()
        return exitCode == 127
            || lower.contains("cp: command not found")
            || lower.contains("cp: not found")
    }

    public static func friendlySSHRemoteCommandError(
        from rawStderr: String,
        stdout: String = "",
        exitCode: Int32 = 1
    ) -> String {
        let combined = [rawStderr, stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let lower = combined.lowercased()
        if isSSHShellUnavailableError(stderr: rawStderr, stdout: stdout) {
            return GotooL10n.text(
                "remoteArchive.error.sshShellUnavailable",
                defaultValue: "SSH shell access is unavailable on this server. Remote archive commands require SSH command execution."
            )
        }
        if exitCode == 127
            || lower.contains("zip: command not found")
            || lower.contains("unzip: command not found")
            || lower.contains("tar: command not found")
            || lower.contains("command not found")
        {
            return GotooL10n.text(
                "remoteArchive.error.remoteToolMissing",
                defaultValue: "The required archive tool (tar/zip/unzip) is not installed on the remote server."
            )
        }
        let fallback = GotooL10n.text("remoteArchive.error.commandFailed", defaultValue: "Remote SSH command failed")
        return friendlySSHErrorMessage(from: combined, fallback: fallback)
    }

    public static func runSSHCommand(
        config: ServerConnectionConfig,
        remoteCommand: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true
    ) async -> Result<String, FileOpError> {
        await runSSHCommandUsingExecutable(
            config: config,
            remoteCommand: remoteCommand,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            retryOnStaleSocket: retryOnStaleSocket,
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh")
        )
    }

    internal static func runSSHCommandUsingExecutable(
        config: ServerConnectionConfig,
        remoteCommand: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true,
        executableURL: URL
    ) async -> Result<String, FileOpError> {
        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(err)
        }
        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let hasPassword = (password?.isEmpty == false)
        let args: [String]
        switch buildSSHCommandArguments(
            for: config,
            remoteCommand: remoteCommand,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(err)
        }

        let (env, askpassDir) = makeAskpassEnvironment(password: password)
        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let result = await AsyncProcessRunner.run(
            executableURL: executableURL,
            arguments: args,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            timeoutSeconds: max(5.0, timeoutSeconds),
            terminationGraceSeconds: 0.8
        )
        if let error = result.launchError {
            return .failure(FileOpError.from(error, action: GotooL10n.text("remoteArchive.action.sshCommand", defaultValue: "Run remote SSH command")))
        }
        if result.timedOut {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.timeout", defaultValue: "Remote archive command timed out"))
            )
        }
        if result.cancelled {
            return .failure(
                FileOpError(message: GotooL10n.text("remoteArchive.error.cancelled", defaultValue: "Remote archive operation was cancelled"))
            )
        }
        let outText = String(data: result.stdout, encoding: .utf8) ?? ""
        let errText = String(data: result.stderr, encoding: .utf8) ?? ""
        if result.terminationStatus != 0 {
            if let controlSocketPath, retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errText) {
                SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                return await runSSHCommandUsingExecutable(
                    config: config,
                    remoteCommand: remoteCommand,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeoutSeconds,
                    retryOnStaleSocket: false,
                    executableURL: executableURL
                )
            }
            return .failure(
                FileOpError(
                    message: friendlySSHRemoteCommandError(
                        from: errText,
                        stdout: outText,
                        exitCode: result.terminationStatus
                    )
                )
            )
        }
        return .success(outText)
    }

    /// Streams up to `maxBytes` of a remote SFTP file directly into memory via `head -c` over the shared
    /// `SSHControlMasterPool` socket without writing temporary payload files or calling `FileQuarantine`.
    public static func readSFTPPrefix(
        config: ServerConnectionConfig,
        remotePath: String,
        maxBytes: Int,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 15,
        retryOnStaleSocket: Bool = true,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Data, SFTPPrefixReadError> {
        await readSFTPPrefixUsingExecutable(
            config: config,
            remotePath: remotePath,
            maxBytes: maxBytes,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            retryOnStaleSocket: retryOnStaleSocket,
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            isCancelled: isCancelled
        )
    }

    internal static func readSFTPPrefixUsingExecutable(
        config: ServerConnectionConfig,
        remotePath: String,
        maxBytes: Int,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 15,
        retryOnStaleSocket: Bool = true,
        executableURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Data, SFTPPrefixReadError> {
        guard maxBytes > 0 else {
            return .success(Data())
        }
        guard !isCancelled(), !Task.isCancelled else {
            return .failure(.cancelled)
        }

        let remoteCommand: String
        switch buildRemoteReadPrefixCommand(remotePath: remotePath, maxBytes: maxBytes) {
        case .success(let cmd): remoteCommand = cmd
        case .failure(let err): return .failure(.failed(err.message))
        }

        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(.failed(err.message))
        }

        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let hasPassword = (password?.isEmpty == false)
        let args: [String]
        switch buildSSHCommandArguments(
            for: config,
            remoteCommand: remoteCommand,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(.failed(err.message))
        }

        let (env, askpassDir) = makeAskpassEnvironment(password: password)
        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let result = await AsyncProcessRunner.runCancellable(
            executableURL: executableURL,
            arguments: args,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            maxStdoutBytes: maxBytes,
            timeoutSeconds: max(0.05, timeoutSeconds),
            terminationGraceSeconds: 0.5,
            isCancelled: isCancelled
        )

        if let error = result.launchError {
            let opErr = FileOpError.from(
                error,
                action: GotooL10n.text("remoteArchive.action.sshCommand", defaultValue: "Run remote SSH command")
            )
            return .failure(.failed(opErr.message))
        }
        if result.cancelled || isCancelled() || Task.isCancelled {
            return .failure(.cancelled)
        }
        if result.truncatedStdout {
            let bounded = result.stdout.count > maxBytes ? Data(result.stdout.prefix(maxBytes)) : result.stdout
            return .success(bounded)
        }
        if result.timedOut {
            return .failure(
                .failed(GotooL10n.text("remoteArchive.error.timeout", defaultValue: "Remote archive command timed out"))
            )
        }
        if result.terminationStatus != 0 {
            let outText = String(data: result.stdout, encoding: .utf8) ?? ""
            let errText = String(data: result.stderr, encoding: .utf8) ?? ""
            if let controlSocketPath,
                retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errText),
                !isCancelled(),
                !Task.isCancelled
            {
                SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                return await readSFTPPrefixUsingExecutable(
                    config: config,
                    remotePath: remotePath,
                    maxBytes: maxBytes,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeoutSeconds,
                    retryOnStaleSocket: false,
                    executableURL: executableURL,
                    isCancelled: isCancelled
                )
            }
            let message = friendlySSHRemoteCommandError(
                from: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            )
            if isSSHShellUnavailableError(stderr: errText, stdout: outText) {
                return .failure(.shellUnavailable(message))
            }
            return .failure(.failed(message))
        }
        let bounded = result.stdout.count > maxBytes ? Data(result.stdout.prefix(maxBytes)) : result.stdout
        return .success(bounded)
    }

    // MARK: - POSIX SSH Remote Search (find / grep)

    public static let remoteSearchMaxStdoutBytes: Int = 2 * 1024 * 1024

    public enum RemoteSSHSearchError: Error, Sendable, Equatable {
        case shellUnavailable(String)
        case cancelled
        case failed(String)

        public var message: String {
            switch self {
            case .shellUnavailable(let msg), .failed(let msg):
                return msg
            case .cancelled:
                return GotooL10n.text("remoteSearch.error.cancelled", defaultValue: "Remote search was cancelled")
            }
        }
    }

    public struct RemoteSSHSearchCommandOutput: Sendable, Equatable {
        public let stdout: Data
        public let truncatedStdout: Bool
        public let exitCode: Int32

        public init(stdout: Data, truncatedStdout: Bool = false, exitCode: Int32 = 0) {
            self.stdout = stdout
            self.truncatedStdout = truncatedStdout
            self.exitCode = exitCode
        }
    }

    public struct RemoteGrepMatch: Sendable, Equatable {
        public let remotePath: String
        public let lineNumber: Int
        public let lineText: String

        public init(remotePath: String, lineNumber: Int, lineText: String) {
            self.remotePath = remotePath
            self.lineNumber = lineNumber
            self.lineText = lineText
        }
    }

    public static func isRemoteSearchSSHUnsupportedError(
        stderr rawStderr: String,
        stdout: String = "",
        exitCode: Int32 = 1
    ) -> Bool {
        if isSSHShellUnavailableError(stderr: rawStderr, stdout: stdout) {
            return true
        }
        if exitCode == 127 {
            return true
        }
        let combined = [rawStderr, stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let lower = combined.lowercased()
        return lower.contains("command not found")
            || lower.contains("find: not found")
            || lower.contains("grep: not found")
            || lower.contains("xargs: not found")
            || lower.contains("sh: not found")
            || lower.contains("find: illegal option")
            || lower.contains("find: unrecognized option")
            || lower.contains("grep: invalid option")
            || lower.contains("grep: illegal option")
    }

    private static func validateRemoteSearchTerm(_ term: String) -> Result<String, FileOpError> {
        if term.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidTerm",
                        defaultValue: "Remote search term contains illegal control characters or newlines"
                    )
                )
            )
        }
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.emptyTerms",
                        defaultValue: "Remote search requires at least one non-empty search term"
                    )
                )
            )
        }
        return .success(term)
    }

    public static func buildRemoteFindSearchCommand(
        rootPath: String,
        maxDepth: Int,
        limit: Int,
        namePatterns: [String] = [],
        directoriesOnly: Bool = false
    ) -> Result<String, FileOpError> {
        guard limit > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidLimit",
                        defaultValue: "Remote search limit must be positive"
                    )
                )
            )
        }
        guard maxDepth >= 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidDepth",
                        defaultValue: "Remote search depth cannot be negative"
                    )
                )
            )
        }
        let validRoot: String
        switch validateRemoteShellPath(rootPath) {
        case .success(let path): validRoot = path
        case .failure(let err): return .failure(err)
        }

        var validatedPatterns: [String] = []
        validatedPatterns.reserveCapacity(namePatterns.count)
        for pattern in namePatterns {
            if pattern.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "remoteSearch.error.invalidTerm",
                            defaultValue: "Remote search term contains illegal control characters or newlines"
                        )
                    )
                )
            }
            if !pattern.isEmpty {
                validatedPatterns.append(pattern)
            }
        }

        let quotedRoot = QuickLaunchService.shellQuote(validRoot)
        let findMaxDepth = maxDepth + 1
        let recordLimit = limit + 1

        var predicateParts: [String] = []
        if directoriesOnly {
            predicateParts.append("-type d")
        }
        if validatedPatterns.count == 1 {
            predicateParts.append("-iname \(QuickLaunchService.shellQuote(validatedPatterns[0]))")
        } else if validatedPatterns.count > 1 {
            let clauses = validatedPatterns.map { "-iname \(QuickLaunchService.shellQuote($0))" }.joined(separator: " -o ")
            predicateParts.append("\\( \(clauses) \\)")
        }
        let predicateSegment = predicateParts.isEmpty ? "" : " " + predicateParts.joined(separator: " ")

        let prefixCheck =
            "command -v find >/dev/null 2>&1 || { printf 'find: command not found\\n' >&2; exit 127; }; "
            + "[ -d \(quotedRoot) ] || { printf 'find: %s: No such file or directory\\n' \(quotedRoot) >&2; exit 1; }; "
        let gnuFind =
            "LC_ALL=C find -- \(quotedRoot) -mindepth 1 -maxdepth \(findMaxDepth)\(predicateSegment) -printf '%y\\t%s\\t%T@\\t%p\\n'"
        let posixFind =
            "LC_ALL=C find -- \(quotedRoot) -mindepth 1 -maxdepth \(findMaxDepth)\(predicateSegment) -exec ls -ld -- {} +"
        let command =
            "\(prefixCheck)(if LC_ALL=C find /dev/null -maxdepth 0 -printf '' >/dev/null 2>&1; then \(gnuFind); else \(posixFind); fi) | head -n \(recordLimit)"
        return .success(command)
    }

    public static func buildRemoteGrepSearchCommand(
        rootPath: String,
        terms: [String],
        maxDepth: Int,
        maxFileSizeBytes: Int64 = SearchService.remoteContentSearchMaxFileSizeBytes,
        limit: Int
    ) -> Result<String, FileOpError> {
        guard limit > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidLimit",
                        defaultValue: "Remote search limit must be positive"
                    )
                )
            )
        }
        guard maxDepth >= 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidDepth",
                        defaultValue: "Remote search depth cannot be negative"
                    )
                )
            )
        }
        guard maxFileSizeBytes > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.invalidLimit",
                        defaultValue: "Remote search limit must be positive"
                    )
                )
            )
        }
        guard !terms.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSearch.error.emptyTerms",
                        defaultValue: "Remote search requires at least one non-empty search term"
                    )
                )
            )
        }
        let validRoot: String
        switch validateRemoteShellPath(rootPath) {
        case .success(let path): validRoot = path
        case .failure(let err): return .failure(err)
        }

        var validatedTerms: [String] = []
        validatedTerms.reserveCapacity(terms.count)
        for term in terms {
            switch validateRemoteSearchTerm(term) {
            case .success(let valid):
                validatedTerms.append(valid)
            case .failure(let err):
                return .failure(err)
            }
        }

        let quotedRoot = QuickLaunchService.shellQuote(validRoot)
        let findMaxDepth = maxDepth + 1
        let sizeCeiling = maxFileSizeBytes + 1
        let maxMatchesPerFile = validatedTerms.count == 1 ? 1 : min(validatedTerms.count + 2, 10)
        let lineLimit = (limit + 1) * maxMatchesPerFile
        let patternArgs = validatedTerms.map { "-e \(QuickLaunchService.shellQuote($0))" }.joined(separator: " ")

        let prefixCheck =
            "command -v find >/dev/null 2>&1 && command -v grep >/dev/null 2>&1 || { printf 'grep: command not found\\n' >&2; exit 127; }; "
            + "[ -d \(quotedRoot) ] || { printf 'find: %s: No such file or directory\\n' \(quotedRoot) >&2; exit 1; }; "
        let grepWithMaxCount =
            "LC_ALL=C find -- \(quotedRoot) -mindepth 1 -maxdepth \(findMaxDepth) -type f -size -\(sizeCeiling)c"
            + " -exec grep -F -i -n -I -m \(maxMatchesPerFile) \(patternArgs) -- /dev/null {} +"
        let grepPortable =
            "LC_ALL=C find -- \(quotedRoot) -mindepth 1 -maxdepth \(findMaxDepth) -type f -size -\(sizeCeiling)c"
            + " -exec grep -F -i -n -I \(patternArgs) -- /dev/null {} +"
        let command =
            "\(prefixCheck)(if printf 'x\\n' | LC_ALL=C grep -m 1 -F -e 'x' >/dev/null 2>&1; then \(grepWithMaxCount); else \(grepPortable); fi)"
            + " | head -n \(lineLimit)"
        return .success(command)
    }

    public static func runSSHRemoteSearch(
        config: ServerConnectionConfig,
        remoteCommand: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxStdoutBytes: Int = remoteSearchMaxStdoutBytes,
        timeoutSeconds: TimeInterval = 30,
        retryOnStaleSocket: Bool = true,
        allowGrepNoMatchExitCode: Bool = false,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<RemoteSSHSearchCommandOutput, RemoteSSHSearchError> {
        await runSSHRemoteSearchUsingExecutable(
            config: config,
            remoteCommand: remoteCommand,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds,
            retryOnStaleSocket: retryOnStaleSocket,
            allowGrepNoMatchExitCode: allowGrepNoMatchExitCode,
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            isCancelled: isCancelled
        )
    }

    internal static func runSSHRemoteSearchUsingExecutable(
        config: ServerConnectionConfig,
        remoteCommand: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxStdoutBytes: Int = remoteSearchMaxStdoutBytes,
        timeoutSeconds: TimeInterval = 30,
        retryOnStaleSocket: Bool = true,
        allowGrepNoMatchExitCode: Bool = false,
        executableURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<RemoteSSHSearchCommandOutput, RemoteSSHSearchError> {
        guard maxStdoutBytes > 0 else {
            return .success(RemoteSSHSearchCommandOutput(stdout: Data(), truncatedStdout: false, exitCode: 0))
        }
        guard !isCancelled(), !Task.isCancelled else {
            return .failure(.cancelled)
        }

        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(.failed(err.message))
        }

        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let hasPassword = (password?.isEmpty == false)
        let args: [String]
        switch buildSSHCommandArguments(
            for: config,
            remoteCommand: remoteCommand,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(.failed(err.message))
        }

        let (env, askpassDir) = makeAskpassEnvironment(password: password)
        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let result = await AsyncProcessRunner.runCancellable(
            executableURL: executableURL,
            arguments: args,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: max(0.05, timeoutSeconds),
            terminationGraceSeconds: 0.5,
            isCancelled: isCancelled
        )

        if let error = result.launchError {
            let opErr = FileOpError.from(
                error,
                action: GotooL10n.text("remoteArchive.action.sshCommand", defaultValue: "Run remote SSH command")
            )
            return .failure(.failed(opErr.message))
        }
        if result.cancelled || isCancelled() || Task.isCancelled {
            return .failure(.cancelled)
        }
        if result.truncatedStdout {
            let bounded = result.stdout.count > maxStdoutBytes ? Data(result.stdout.prefix(maxStdoutBytes)) : result.stdout
            return .success(
                RemoteSSHSearchCommandOutput(
                    stdout: bounded,
                    truncatedStdout: true,
                    exitCode: result.terminationStatus
                )
            )
        }
        if result.timedOut {
            return .failure(
                .failed(GotooL10n.text("remoteSearch.error.timeout", defaultValue: "Remote search command timed out"))
            )
        }

        let outText = String(data: result.stdout, encoding: .utf8) ?? ""
        let errText = String(data: result.stderr, encoding: .utf8) ?? ""

        if result.terminationStatus != 0 {
            if let controlSocketPath,
                retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errText),
                !isCancelled(),
                !Task.isCancelled
            {
                SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                return await runSSHRemoteSearchUsingExecutable(
                    config: config,
                    remoteCommand: remoteCommand,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    maxStdoutBytes: maxStdoutBytes,
                    timeoutSeconds: timeoutSeconds,
                    retryOnStaleSocket: false,
                    allowGrepNoMatchExitCode: allowGrepNoMatchExitCode,
                    executableURL: executableURL,
                    isCancelled: isCancelled
                )
            }
            if isRemoteSearchSSHUnsupportedError(
                stderr: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            ) {
                let message = friendlySSHRemoteCommandError(
                    from: errText,
                    stdout: outText,
                    exitCode: result.terminationStatus
                )
                return .failure(.shellUnavailable(message))
            }
            if allowGrepNoMatchExitCode
                && (result.terminationStatus == 1 || result.terminationStatus == 123)
                && result.stdout.isEmpty
                && errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return .success(
                    RemoteSSHSearchCommandOutput(
                        stdout: Data(),
                        truncatedStdout: false,
                        exitCode: result.terminationStatus
                    )
                )
            }
            if !result.stdout.isEmpty
                && (result.terminationStatus == 1 || result.terminationStatus == 123 || result.terminationStatus == 141)
            {
                let bounded = result.stdout.count > maxStdoutBytes ? Data(result.stdout.prefix(maxStdoutBytes)) : result.stdout
                return .success(
                    RemoteSSHSearchCommandOutput(
                        stdout: bounded,
                        truncatedStdout: false,
                        exitCode: result.terminationStatus
                    )
                )
            }
            let message = friendlySSHRemoteCommandError(
                from: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            )
            return .failure(.failed(message))
        }

        if result.stdout.isEmpty && isRemoteSearchSSHUnsupportedError(stderr: errText, stdout: outText, exitCode: 0) {
            let message = friendlySSHRemoteCommandError(
                from: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            )
            return .failure(.shellUnavailable(message))
        }

        let bounded = result.stdout.count > maxStdoutBytes ? Data(result.stdout.prefix(maxStdoutBytes)) : result.stdout
        return .success(
            RemoteSSHSearchCommandOutput(
                stdout: bounded,
                truncatedStdout: false,
                exitCode: result.terminationStatus
            )
        )
    }

    private static let isoDateSecondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let isoDateMinutesFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func normalizeRemoteSearchResultPath(_ rawPath: String, rootPath: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        if path.hasPrefix("./") {
            let base = rootPath == "/" ? "" : (rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath)
            path = "\(base)/\(path.dropFirst(2))"
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~") {
            let base = rootPath == "/" ? "" : (rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath)
            path = "\(base)/\(path)"
        }
        return path
    }

    private static func splitSymlinkTarget(from rawPath: String, isSymlink: Bool) -> (path: String, target: String?) {
        guard isSymlink, let arrowRange = rawPath.range(of: " -> ") else {
            return (rawPath, nil)
        }
        let pathPart = String(rawPath[..<arrowRange.lowerBound])
        let targetPart = String(rawPath[arrowRange.upperBound...])
        return (pathPart, targetPart.isEmpty ? nil : targetPart)
    }

    private static func parseRemoteFindLongListingLine(
        _ line: String,
        config: ServerConnectionConfig,
        normalizedRoot: String
    ) -> FileEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Handle GNU/BSD `find -ls` (leading inode and block count columns before permissions).
        let tokensForPrefixCheck = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        let listingBody: String
        if tokensForPrefixCheck.count >= 3,
            tokensForPrefixCheck[0].allSatisfy(\.isNumber),
            tokensForPrefixCheck[1].allSatisfy(\.isNumber),
            let firstPermChar = tokensForPrefixCheck[2].first,
            firstPermChar == "d" || firstPermChar == "-" || firstPermChar == "l"
        {
            let permStart = tokensForPrefixCheck[2].startIndex
            listingBody = String(trimmed[permStart...])
        } else {
            listingBody = trimmed
        }

        guard listingBody.hasPrefix("d") || listingBody.hasPrefix("-") || listingBody.hasPrefix("l") else {
            return nil
        }

        // Check ISO date format (`ls -ld --full-time` / BusyBox ISO):
        // perms links owner group size YYYY-MM-DD HH:MM:SS[.frac] [±ZZZZ] path
        let isoParts = listingBody.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        if isoParts.count >= 8, isoParts[5].count == 10, isoParts[5].contains("-") {
            let permStr = String(isoParts[0])
            let ownerName = String(isoParts[2])
            let groupName = String(isoParts[3])
            let sizeVal = Int64(isoParts[4])
            let datePart = String(isoParts[5])
            let rawTimePart = String(isoParts[6])
            let timeCore = rawTimePart.split(separator: ".").first.map(String.init) ?? rawTimePart
            let modDate =
                isoDateSecondsFormatter.date(from: "\(datePart) \(timeCore)")
                ?? isoDateMinutesFormatter.date(from: "\(datePart) \(timeCore)")

            let rawPath: String
            if isoParts.count >= 9,
                (isoParts[7].hasPrefix("+") || isoParts[7].hasPrefix("-") || isoParts[7] == "UTC" || isoParts[7] == "GMT")
            {
                rawPath = String(isoParts[8])
            } else {
                rawPath = String(listingBody[isoParts[7].startIndex...])
            }
            return makeRemoteSearchFileEntry(
                rawPath: rawPath,
                isDirectory: permStr.hasPrefix("d"),
                isSymlink: permStr.hasPrefix("l"),
                fileSize: permStr.hasPrefix("d") ? nil : sizeVal,
                modificationDate: modDate,
                posixPermissions: FileService.parsePOSIXPermissionString(permStr),
                ownerName: ownerName.isEmpty ? nil : ownerName,
                groupName: groupName.isEmpty ? nil : groupName,
                config: config,
                normalizedRoot: normalizedRoot
            )
        }

        // Standard POSIX / BSD / GNU / BusyBox `ls -ld`:
        // perms links owner group size Month Day TimeOrYear path...
        let parts = listingBody.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 9 else { return nil }
        let permStr = String(parts[0])
        let ownerName = String(parts[2])
        let groupName = String(parts[3])
        let sizeVal = Int64(parts[4])
        let modDate = parseSFTPDate(month: String(parts[5]), day: String(parts[6]), timeOrYear: String(parts[7]))
        let rawPath = String(parts[8])

        return makeRemoteSearchFileEntry(
            rawPath: rawPath,
            isDirectory: permStr.hasPrefix("d"),
            isSymlink: permStr.hasPrefix("l"),
            fileSize: permStr.hasPrefix("d") ? nil : sizeVal,
            modificationDate: modDate,
            posixPermissions: FileService.parsePOSIXPermissionString(permStr),
            ownerName: ownerName.isEmpty ? nil : ownerName,
            groupName: groupName.isEmpty ? nil : groupName,
            config: config,
            normalizedRoot: normalizedRoot
        )
    }

    private static func makeRemoteSearchFileEntry(
        rawPath: String,
        isDirectory: Bool,
        isSymlink: Bool,
        fileSize: Int64?,
        modificationDate: Date?,
        posixPermissions: Int?,
        ownerName: String?,
        groupName: String?,
        config: ServerConnectionConfig,
        normalizedRoot: String
    ) -> FileEntry? {
        let (cleanRawPath, symlinkTarget) = splitSymlinkTarget(from: rawPath, isSymlink: isSymlink)
        let fullPath = normalizeRemoteSearchResultPath(cleanRawPath, rootPath: normalizedRoot)
        guard !fullPath.isEmpty, fullPath != normalizedRoot else { return nil }
        let name = (fullPath as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else { return nil }
        let url = RemoteLocationURL.make(serverID: config.id, remotePath: fullPath)
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            isHidden: name.hasPrefix("."),
            fileSize: isDirectory ? nil : fileSize,
            modificationDate: modificationDate,
            isRemote: true,
            posixPermissions: posixPermissions,
            ownerName: ownerName,
            groupName: groupName,
            symlinkTarget: symlinkTarget
        )
    }

    /// Parses GNU (`-printf`), BSD (`-ls` / `ls -ld`), and BusyBox (`ls -ld` / plain path) `find` output
    /// into `FileEntry` values anchored to `RemoteLocationURL`.
    public static func parseRemoteFindSearchOutput(
        _ output: String,
        config: ServerConnectionConfig,
        rootPath: String
    ) -> [FileEntry] {
        let normalizedRoot = normalizeRemoteSearchResultPath(rootPath, rootPath: rootPath)
        var entries: [FileEntry] = []
        var seenPaths = Set<String>()

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }

            let parsedEntry: FileEntry?
            let tabParts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            if tabParts.count == 4, tabParts[0].count == 1 {
                let typeFlag = tabParts[0]
                let isDir = typeFlag == "d"
                let isSymlink = typeFlag == "l"
                let sizeVal = Int64(tabParts[1])
                let modDate = Double(tabParts[2]).map { Date(timeIntervalSince1970: $0) }
                let rawPath = String(tabParts[3])
                parsedEntry = makeRemoteSearchFileEntry(
                    rawPath: rawPath,
                    isDirectory: isDir,
                    isSymlink: isSymlink,
                    fileSize: isDir ? nil : sizeVal,
                    modificationDate: modDate,
                    posixPermissions: nil,
                    ownerName: nil,
                    groupName: nil,
                    config: config,
                    normalizedRoot: normalizedRoot
                )
            } else if let longEntry = parseRemoteFindLongListingLine(line, config: config, normalizedRoot: normalizedRoot) {
                parsedEntry = longEntry
            } else if line.hasPrefix("/") || line.hasPrefix("./") || line.hasPrefix("~/") {
                parsedEntry = makeRemoteSearchFileEntry(
                    rawPath: line,
                    isDirectory: false,
                    isSymlink: false,
                    fileSize: nil,
                    modificationDate: nil,
                    posixPermissions: nil,
                    ownerName: nil,
                    groupName: nil,
                    config: config,
                    normalizedRoot: normalizedRoot
                )
            } else {
                parsedEntry = nil
            }

            if let entry = parsedEntry {
                let dedupeKey = RemoteLocationURL.parse(entry.url)?.remotePath ?? entry.url.absoluteString
                if seenPaths.insert(dedupeKey).inserted {
                    entries.append(entry)
                }
            }
        }
        return entries
    }

    /// Parses GNU, BSD, and BusyBox `grep -F -i -n -I` output (`path:lineNumber:lineText`),
    /// preserving colons and spaces in both file paths and matched line content.
    public static func parseRemoteGrepSearchOutput(
        _ output: String,
        rootPath: String
    ) -> [RemoteGrepMatch] {
        let normalizedRoot = normalizeRemoteSearchResultPath(rootPath, rootPath: rootPath)
        var matches: [RemoteGrepMatch] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.isEmpty else { continue }
            guard let parsed = parseSingleRemoteGrepLine(line, normalizedRoot: normalizedRoot) else {
                continue
            }
            matches.append(parsed)
        }
        return matches
    }

    private static func parseSingleRemoteGrepLine(
        _ line: String,
        normalizedRoot: String
    ) -> RemoteGrepMatch? {
        var searchStart = line.startIndex
        while let firstColon = line[searchStart...].firstIndex(of: ":") {
            let afterFirst = line.index(after: firstColon)
            guard afterFirst < line.endIndex else { break }
            guard let secondColon = line[afterFirst...].firstIndex(of: ":") else { break }
            let numberSlice = line[afterFirst..<secondColon]
            if !numberSlice.isEmpty,
                numberSlice.count <= 9,
                numberSlice.allSatisfy(\.isASCII),
                numberSlice.allSatisfy(\.isNumber),
                let lineNumber = Int(numberSlice),
                lineNumber > 0
            {
                let rawPath = String(line[..<firstColon])
                let normalizedPath = normalizeRemoteSearchResultPath(rawPath, rootPath: normalizedRoot)
                if !normalizedPath.isEmpty && normalizedPath != "/dev/null" {
                    let afterSecond = line.index(after: secondColon)
                    let lineText = afterSecond <= line.endIndex ? String(line[afterSecond...]) : ""
                    return RemoteGrepMatch(
                        remotePath: normalizedPath,
                        lineNumber: lineNumber,
                        lineText: lineText
                    )
                }
            }
            searchStart = afterFirst
        }
        return nil
    }

    public static func compressRemoteSFTP(
        config: ServerConnectionConfig,
        directoryPath: String,
        itemNames: [String],
        archiveName: String,
        format: RemoteArchiveFormat,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let cmd: String
        switch buildRemoteCompressCommand(
            directoryPath: directoryPath,
            itemNames: itemNames,
            archiveName: archiveName,
            format: format
        ) {
        case .success(let built): cmd = built
        case .failure(let err): return .failure(err)
        }
        return await runSSHCommand(
            config: config,
            remoteCommand: cmd,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func extractRemoteSFTP(
        config: ServerConnectionConfig,
        archivePath: String,
        destinationDirectory: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let cmd: String
        switch buildRemoteExtractCommand(
            archivePath: archivePath,
            destinationDirectory: destinationDirectory
        ) {
        case .success(let built): cmd = built
        case .failure(let err): return .failure(err)
        }
        return await runSSHCommand(
            config: config,
            remoteCommand: cmd,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).map { _ in () }
    }

    public static func copyRemoteSFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        overwrite: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Void, RemoteServerCopyError> {
        await copyRemoteSFTPUsingExecutable(
            config: config,
            fromPath: fromPath,
            toPath: toPath,
            overwrite: overwrite,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            retryOnStaleSocket: retryOnStaleSocket,
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            isCancelled: isCancelled
        )
    }

    internal static func copyRemoteSFTPUsingExecutable(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        overwrite: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true,
        executableURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Void, RemoteServerCopyError> {
        guard !isCancelled(), !Task.isCancelled else {
            return .failure(.cancelled)
        }

        let remoteCommand: String
        switch buildRemoteCopyCommand(fromPath: fromPath, toPath: toPath, overwrite: overwrite) {
        case .success(let cmd): remoteCommand = cmd
        case .failure(let err): return .failure(.failed(err))
        }

        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec): targetSpec = spec
        case .failure(let err): return .failure(.failed(err))
        }

        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let hasPassword = (password?.isEmpty == false)
        let args: [String]
        switch buildSSHCommandArguments(
            for: config,
            remoteCommand: remoteCommand,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(.failed(err))
        }

        let (env, askpassDir) = makeAskpassEnvironment(password: password)
        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let result = await AsyncProcessRunner.runCancellable(
            executableURL: executableURL,
            arguments: args,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            timeoutSeconds: max(5.0, timeoutSeconds),
            terminationGraceSeconds: 0.8,
            isCancelled: isCancelled
        )

        if let error = result.launchError {
            return .failure(
                .failed(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("remoteCopy.action.sshCopy", defaultValue: "Run remote SSH copy")
                    )
                )
            )
        }
        if result.cancelled || isCancelled() || Task.isCancelled {
            return .failure(.cancelled)
        }
        if result.timedOut {
            return .failure(
                .failed(
                    FileOpError(
                        message: GotooL10n.text("remoteCopy.error.sshTimeout", defaultValue: "Remote SSH copy timed out")
                    )
                )
            )
        }
        if result.terminationStatus != 0 {
            let outText = String(data: result.stdout, encoding: .utf8) ?? ""
            let errText = String(data: result.stderr, encoding: .utf8) ?? ""
            if let controlSocketPath,
                retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errText),
                !isCancelled(),
                !Task.isCancelled
            {
                SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                return await copyRemoteSFTPUsingExecutable(
                    config: config,
                    fromPath: fromPath,
                    toPath: toPath,
                    overwrite: overwrite,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeoutSeconds,
                    retryOnStaleSocket: false,
                    executableURL: executableURL,
                    isCancelled: isCancelled
                )
            }
            if isRemoteCopySSHUnsupportedError(
                stderr: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            ) {
                return .failure(
                    .unsupported(
                        GotooL10n.text(
                            "remoteCopy.error.sshShellUnavailable",
                            defaultValue: "SSH shell access is unavailable on this server for server-side copy"
                        )
                    )
                )
            }
            let message = friendlySSHRemoteCommandError(
                from: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            )
            return .failure(.failed(FileOpError(message: message)))
        }
        return .success(())
    }

    public struct SFTPCopyTarget: Sendable, Equatable {
        public let fromPath: String
        public let toPath: String
        public let overwrite: Bool

        public init(fromPath: String, toPath: String, overwrite: Bool = false) {
            self.fromPath = fromPath
            self.toPath = toPath
            self.overwrite = overwrite
        }
    }

    public struct SFTPCopyBatchFailure: Sendable, Equatable {
        public let index: Int
        public let error: FileOpError

        public init(index: Int, error: FileOpError) {
            self.index = index
            self.error = error
        }

        public static func == (lhs: SFTPCopyBatchFailure, rhs: SFTPCopyBatchFailure) -> Bool {
            lhs.index == rhs.index
                && lhs.error.message == rhs.error.message
                && lhs.error.recoverySuggestion == rhs.error.recoverySuggestion
                && lhs.error.technicalDetail == rhs.error.technicalDetail
                && lhs.error.archiveErrorKind == rhs.error.archiveErrorKind
        }
    }

    public struct SFTPCopyBatchResult: Sendable, Equatable {
        public let succeededIndices: [Int]
        public let failures: [SFTPCopyBatchFailure]
        public let unsupportedIndices: [Int]
        public let unsupportedMessage: String?
        public let wasCancelled: Bool

        public init(
            succeededIndices: [Int],
            failures: [SFTPCopyBatchFailure],
            unsupportedIndices: [Int],
            unsupportedMessage: String? = nil,
            wasCancelled: Bool
        ) {
            self.succeededIndices = succeededIndices
            self.failures = failures
            self.unsupportedIndices = unsupportedIndices
            self.unsupportedMessage = unsupportedMessage
            self.wasCancelled = wasCancelled
        }
    }

    public static let defaultRemoteCopyBatchMaxItemsPerChunk = 25
    public static let defaultRemoteCopyBatchMaxCommandBytes = 32_768
    public static let remoteCopyBatchMarkerPrefix = "__GOTOO_REMOTE_COPY_ITEM__"

    private enum RemoteCopyBatchMarkerStatus: Equatable {
        case ok
        case failed(exitCode: Int32)
    }

    private struct ValidatedSFTPCopyItem {
        let index: Int
        let target: SFTPCopyTarget
        let command: String
    }

    private static func remoteCopyBatchItemSnippet(
        index: Int,
        command: String,
        quotedMarker: String
    ) -> String {
        "if ( \(command) ); then printf '%s:%d:OK\\n' \(quotedMarker) \(index); "
            + "else __rc=$?; printf '%s:%d:ERR:%d\\n' \(quotedMarker) \(index) \"$__rc\"; fi"
    }

    public static func buildRemoteCopyBatchCommand(
        items: [(index: Int, target: SFTPCopyTarget)],
        markerPrefix: String = remoteCopyBatchMarkerPrefix
    ) -> Result<String, FileOpError> {
        guard !items.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteCopy.error.invalidCopyTarget",
                        defaultValue: "Invalid remote copy source or destination path"
                    )
                )
            )
        }
        let quotedMarker = QuickLaunchService.shellQuote(markerPrefix)
        var statements: [String] = []
        statements.reserveCapacity(items.count)
        for item in items {
            let singleCmd: String
            switch buildRemoteCopyCommand(
                fromPath: item.target.fromPath,
                toPath: item.target.toPath,
                overwrite: item.target.overwrite
            ) {
            case .success(let cmd):
                singleCmd = cmd
            case .failure(let err):
                return .failure(err)
            }
            statements.append(
                remoteCopyBatchItemSnippet(
                    index: item.index,
                    command: singleCmd,
                    quotedMarker: quotedMarker
                )
            )
        }
        return .success(statements.joined(separator: "; "))
    }

    private static func chunkValidatedRemoteCopyItems(
        _ items: [ValidatedSFTPCopyItem],
        markerPrefix: String,
        maxItemsPerChunk: Int,
        maxCommandBytes: Int
    ) -> [[ValidatedSFTPCopyItem]] {
        let effectiveMaxItems = max(1, maxItemsPerChunk)
        let effectiveMaxBytes = max(1, maxCommandBytes)
        let quotedMarker = QuickLaunchService.shellQuote(markerPrefix)
        var chunks: [[ValidatedSFTPCopyItem]] = []
        var current: [ValidatedSFTPCopyItem] = []
        var currentBytes = 0

        for item in items {
            let snippet = remoteCopyBatchItemSnippet(
                index: item.index,
                command: item.command,
                quotedMarker: quotedMarker
            )
            let itemBytes = snippet.utf8.count + (current.isEmpty ? 0 : 2)
            if !current.isEmpty && (current.count >= effectiveMaxItems || currentBytes + itemBytes > effectiveMaxBytes) {
                chunks.append(current)
                current = [item]
                currentBytes = snippet.utf8.count
            } else {
                current.append(item)
                currentBytes += itemBytes
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func parseRemoteCopyBatchMarkers(
        from stdout: String,
        markerPrefix: String
    ) -> [Int: RemoteCopyBatchMarkerStatus] {
        var statuses: [Int: RemoteCopyBatchMarkerStatus] = [:]
        let prefixWithColon = "\(markerPrefix):"
        for rawLine in stdout.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(prefixWithColon) else { continue }
            let remainder = line.dropFirst(prefixWithColon.count)
            let parts = remainder.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 2, let idx = Int(parts[0]) else { continue }
            if parts[1] == "OK" {
                statuses[idx] = .ok
            } else if parts[1] == "ERR" {
                let code = parts.count >= 3 ? (Int32(parts[2]) ?? 1) : 1
                statuses[idx] = .failed(exitCode: code)
            }
        }
        return statuses
    }

    public static func copyRemoteSFTPBatch(
        config: ServerConnectionConfig,
        targets: [SFTPCopyTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true,
        maxItemsPerChunk: Int = defaultRemoteCopyBatchMaxItemsPerChunk,
        maxCommandBytes: Int = defaultRemoteCopyBatchMaxCommandBytes,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        waitIfPaused: (@Sendable () async -> Bool)? = nil,
        onChunkSucceeded: (@Sendable (Int) -> Void)? = nil
    ) async -> SFTPCopyBatchResult {
        await copyRemoteSFTPBatchUsingExecutable(
            config: config,
            targets: targets,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            retryOnStaleSocket: retryOnStaleSocket,
            maxItemsPerChunk: maxItemsPerChunk,
            maxCommandBytes: maxCommandBytes,
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            isCancelled: isCancelled,
            waitIfPaused: waitIfPaused,
            onChunkSucceeded: onChunkSucceeded
        )
    }

    internal static func copyRemoteSFTPBatchUsingExecutable(
        config: ServerConnectionConfig,
        targets: [SFTPCopyTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 180,
        retryOnStaleSocket: Bool = true,
        maxItemsPerChunk: Int = defaultRemoteCopyBatchMaxItemsPerChunk,
        maxCommandBytes: Int = defaultRemoteCopyBatchMaxCommandBytes,
        executableURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        waitIfPaused: (@Sendable () async -> Bool)? = nil,
        onChunkSucceeded: (@Sendable (Int) -> Void)? = nil
    ) async -> SFTPCopyBatchResult {
        guard !targets.isEmpty else {
            return SFTPCopyBatchResult(
                succeededIndices: [],
                failures: [],
                unsupportedIndices: [],
                unsupportedMessage: nil,
                wasCancelled: false
            )
        }
        guard !isCancelled(), !Task.isCancelled else {
            return SFTPCopyBatchResult(
                succeededIndices: [],
                failures: [],
                unsupportedIndices: [],
                unsupportedMessage: nil,
                wasCancelled: true
            )
        }

        var validItems: [ValidatedSFTPCopyItem] = []
        validItems.reserveCapacity(targets.count)
        var failures: [SFTPCopyBatchFailure] = []
        for (idx, target) in targets.enumerated() {
            switch buildRemoteCopyCommand(
                fromPath: target.fromPath,
                toPath: target.toPath,
                overwrite: target.overwrite
            ) {
            case .success(let cmd):
                validItems.append(ValidatedSFTPCopyItem(index: idx, target: target, command: cmd))
            case .failure(let err):
                failures.append(SFTPCopyBatchFailure(index: idx, error: err))
            }
        }

        guard !validItems.isEmpty else {
            failures.sort { $0.index < $1.index }
            return SFTPCopyBatchResult(
                succeededIndices: [],
                failures: failures,
                unsupportedIndices: [],
                unsupportedMessage: nil,
                wasCancelled: false
            )
        }

        let targetSpec: String
        switch validateSSHHostAndUser(config: config) {
        case .success(let spec):
            targetSpec = spec
        case .failure(let err):
            for item in validItems {
                failures.append(SFTPCopyBatchFailure(index: item.index, error: err))
            }
            failures.sort { $0.index < $1.index }
            return SFTPCopyBatchResult(
                succeededIndices: [],
                failures: failures,
                unsupportedIndices: [],
                unsupportedMessage: nil,
                wasCancelled: false
            )
        }

        let markerPrefix = remoteCopyBatchMarkerPrefix
        let chunks = chunkValidatedRemoteCopyItems(
            validItems,
            markerPrefix: markerPrefix,
            maxItemsPerChunk: maxItemsPerChunk,
            maxCommandBytes: maxCommandBytes
        )
        let hasPassword = (password?.isEmpty == false)
        var succeededIndices: [Int] = []
        succeededIndices.reserveCapacity(validItems.count)
        var unsupportedIndices: [Int] = []
        var unsupportedMessage: String?

        for (chunkOffset, chunk) in chunks.enumerated() {
            if let waitIfPaused {
                let canContinue = await waitIfPaused()
                if !canContinue {
                    succeededIndices.sort()
                    return SFTPCopyBatchResult(
                        succeededIndices: succeededIndices,
                        failures: [],
                        unsupportedIndices: [],
                        unsupportedMessage: nil,
                        wasCancelled: true
                    )
                }
            }
            if isCancelled() || Task.isCancelled {
                succeededIndices.sort()
                return SFTPCopyBatchResult(
                    succeededIndices: succeededIndices,
                    failures: [],
                    unsupportedIndices: [],
                    unsupportedMessage: nil,
                    wasCancelled: true
                )
            }

            let quotedMarker = QuickLaunchService.shellQuote(markerPrefix)
            let remoteCommand = chunk.map {
                remoteCopyBatchItemSnippet(index: $0.index, command: $0.command, quotedMarker: quotedMarker)
            }.joined(separator: "; ")

            let chunkOutcome = await runRemoteCopySFTPChunk(
                config: config,
                targetSpec: targetSpec,
                remoteCommand: remoteCommand,
                hasPassword: hasPassword,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeoutSeconds,
                retryOnStaleSocket: retryOnStaleSocket,
                executableURL: executableURL,
                markerPrefix: markerPrefix,
                isCancelled: isCancelled
            )

            switch chunkOutcome {
            case .cancelled:
                succeededIndices.sort()
                return SFTPCopyBatchResult(
                    succeededIndices: succeededIndices,
                    failures: [],
                    unsupportedIndices: [],
                    unsupportedMessage: nil,
                    wasCancelled: true
                )
            case .chunkFailure(let err):
                for item in chunk {
                    failures.append(SFTPCopyBatchFailure(index: item.index, error: err))
                }
            case .unsupported(let message):
                unsupportedMessage = message
                for remainingChunk in chunks[chunkOffset...] {
                    for item in remainingChunk {
                        unsupportedIndices.append(item.index)
                    }
                }
                succeededIndices.sort()
                failures.sort { $0.index < $1.index }
                unsupportedIndices.sort()
                return SFTPCopyBatchResult(
                    succeededIndices: succeededIndices,
                    failures: failures,
                    unsupportedIndices: unsupportedIndices,
                    unsupportedMessage: unsupportedMessage,
                    wasCancelled: false
                )
            case .completed(let markers, let stderrText, let stdoutText, let exitCode):
                var chunkSucceededCount = 0
                var triggeredUnsupported = false
                for (itemPos, item) in chunk.enumerated() {
                    if let status = markers[item.index] {
                        switch status {
                        case .ok:
                            succeededIndices.append(item.index)
                            chunkSucceededCount += 1
                        case .failed(let itemExitCode):
                            if isRemoteCopySSHUnsupportedError(
                                stderr: stderrText,
                                stdout: "",
                                exitCode: itemExitCode
                            ) {
                                unsupportedMessage = GotooL10n.text(
                                    "remoteCopy.error.sshShellUnavailable",
                                    defaultValue: "SSH shell access is unavailable on this server for server-side copy"
                                )
                                for remainingItem in chunk[itemPos...] {
                                    if markers[remainingItem.index] != .ok {
                                        unsupportedIndices.append(remainingItem.index)
                                    }
                                }
                                for remainingChunk in chunks[(chunkOffset + 1)...] {
                                    for remainingItem in remainingChunk {
                                        unsupportedIndices.append(remainingItem.index)
                                    }
                                }
                                triggeredUnsupported = true
                            } else {
                                let msg = friendlySSHRemoteCommandError(
                                    from: stderrText,
                                    stdout: "",
                                    exitCode: itemExitCode
                                )
                                failures.append(SFTPCopyBatchFailure(index: item.index, error: FileOpError(message: msg)))
                            }
                        }
                    } else if isRemoteCopySSHUnsupportedError(
                        stderr: stderrText,
                        stdout: stdoutText,
                        exitCode: exitCode
                    ) {
                        unsupportedMessage = GotooL10n.text(
                            "remoteCopy.error.sshShellUnavailable",
                            defaultValue: "SSH shell access is unavailable on this server for server-side copy"
                        )
                        for remainingItem in chunk[itemPos...] {
                            if markers[remainingItem.index] != .ok {
                                unsupportedIndices.append(remainingItem.index)
                            }
                        }
                        for remainingChunk in chunks[(chunkOffset + 1)...] {
                            for remainingItem in remainingChunk {
                                unsupportedIndices.append(remainingItem.index)
                            }
                        }
                        triggeredUnsupported = true
                    } else {
                        let msg = friendlySSHRemoteCommandError(
                            from: stderrText,
                            stdout: "",
                            exitCode: exitCode == 0 ? 1 : exitCode
                        )
                        failures.append(SFTPCopyBatchFailure(index: item.index, error: FileOpError(message: msg)))
                    }
                    if triggeredUnsupported {
                        break
                    }
                }
                if chunkSucceededCount > 0 {
                    onChunkSucceeded?(chunkSucceededCount)
                }
                if triggeredUnsupported {
                    succeededIndices.sort()
                    failures.sort { $0.index < $1.index }
                    unsupportedIndices.sort()
                    return SFTPCopyBatchResult(
                        succeededIndices: succeededIndices,
                        failures: failures,
                        unsupportedIndices: unsupportedIndices,
                        unsupportedMessage: unsupportedMessage,
                        wasCancelled: false
                    )
                }
            }
        }

        succeededIndices.sort()
        failures.sort { $0.index < $1.index }
        unsupportedIndices.sort()
        return SFTPCopyBatchResult(
            succeededIndices: succeededIndices,
            failures: failures,
            unsupportedIndices: unsupportedIndices,
            unsupportedMessage: unsupportedMessage,
            wasCancelled: false
        )
    }

    private enum SFTPCopyChunkRunOutcome {
        case cancelled
        case chunkFailure(FileOpError)
        case unsupported(String)
        case completed(
            markers: [Int: RemoteCopyBatchMarkerStatus],
            stderrText: String,
            stdoutText: String,
            exitCode: Int32
        )
    }

    private static func runRemoteCopySFTPChunk(
        config: ServerConnectionConfig,
        targetSpec: String,
        remoteCommand: String,
        hasPassword: Bool,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutSeconds: TimeInterval,
        retryOnStaleSocket: Bool,
        executableURL: URL,
        markerPrefix: String,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> SFTPCopyChunkRunOutcome {
        let controlSocketPath = SSHControlMasterPool.shared.controlSocketPath(
            for: config,
            targetSpec: targetSpec,
            tailscaleRoute: tailscaleRoute
        )
        let args: [String]
        switch buildSSHCommandArguments(
            for: config,
            remoteCommand: remoteCommand,
            usePasswordAuth: hasPassword,
            tailscaleRoute: tailscaleRoute,
            controlSocketPath: controlSocketPath
        ) {
        case .success(let built):
            args = built
        case .failure(let err):
            return .chunkFailure(err)
        }

        let (env, askpassDir) = makeAskpassEnvironment(password: password)
        defer {
            if let askpassDir {
                try? FileManager.default.removeItem(at: askpassDir)
            }
        }

        let result = await AsyncProcessRunner.runCancellable(
            executableURL: executableURL,
            arguments: args,
            environment: env,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            timeoutSeconds: max(5.0, timeoutSeconds),
            terminationGraceSeconds: 0.8,
            isCancelled: isCancelled
        )

        if let error = result.launchError {
            return .chunkFailure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("remoteCopy.action.sshCopy", defaultValue: "Run remote SSH copy")
                )
            )
        }
        if result.cancelled || isCancelled() || Task.isCancelled {
            return .cancelled
        }
        if result.timedOut {
            return .chunkFailure(
                FileOpError(
                    message: GotooL10n.text("remoteCopy.error.sshTimeout", defaultValue: "Remote SSH copy timed out")
                )
            )
        }

        let outText = String(data: result.stdout, encoding: .utf8) ?? ""
        let errText = String(data: result.stderr, encoding: .utf8) ?? ""
        let markers = parseRemoteCopyBatchMarkers(from: outText, markerPrefix: markerPrefix)

        if markers.isEmpty && result.terminationStatus != 0 {
            if let controlSocketPath,
                retryOnStaleSocket && SSHControlMasterPool.isStaleControlSocketError(errText),
                !isCancelled(),
                !Task.isCancelled
            {
                SSHControlMasterPool.shared.evictStaleSocket(at: controlSocketPath)
                return await runRemoteCopySFTPChunk(
                    config: config,
                    targetSpec: targetSpec,
                    remoteCommand: remoteCommand,
                    hasPassword: hasPassword,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeoutSeconds,
                    retryOnStaleSocket: false,
                    executableURL: executableURL,
                    markerPrefix: markerPrefix,
                    isCancelled: isCancelled
                )
            }
            if isRemoteCopySSHUnsupportedError(
                stderr: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            ) {
                return .unsupported(
                    GotooL10n.text(
                        "remoteCopy.error.sshShellUnavailable",
                        defaultValue: "SSH shell access is unavailable on this server for server-side copy"
                    )
                )
            }
            let message = friendlySSHRemoteCommandError(
                from: errText,
                stdout: outText,
                exitCode: result.terminationStatus
            )
            return .chunkFailure(FileOpError(message: message))
        }

        return .completed(
            markers: markers,
            stderrText: errText,
            stdoutText: outText,
            exitCode: result.terminationStatus
        )
    }

    // MARK: - On-Demand Remote Directory Size Calculation

    public struct RemoteDirectorySizeResult: Sendable, Equatable {
        public let bytes: Int64
        public let itemCount: Int?
        public let usedShellDU: Bool
        public let reachedDepthLimit: Bool

        public init(
            bytes: Int64,
            itemCount: Int? = nil,
            usedShellDU: Bool = false,
            reachedDepthLimit: Bool = false
        ) {
            self.bytes = bytes
            self.itemCount = itemCount
            self.usedShellDU = usedShellDU
            self.reachedDepthLimit = reachedDepthLimit
        }
    }

    public static func normalizeRemoteSizePath(_ remotePath: String) -> String {
        var normalized = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty {
            return "/"
        }
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        if normalized != "/" && normalized.hasSuffix("/") {
            normalized = String(normalized.dropLast())
        }
        if !normalized.hasPrefix("/") && !normalized.hasPrefix("~") {
            normalized = "/\(normalized)"
        }
        return normalized.isEmpty ? "/" : normalized
    }

    public static func buildRemoteDirectorySizeCommand(remotePath: String) -> String {
        let normalized = normalizeRemoteSizePath(remotePath)
        return "du -sk \(QuickLaunchService.shellQuote(normalized))"
    }

    /// Parses kilobyte output from `du -sk <path>` into bytes.
    public static func parseRemoteDUOutput(_ output: String) -> Int64? {
        let lines =
            output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var parsedBytes: Int64?
        for line in lines {
            let tokens = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = tokens.first, let kilobytes = Int64(first), kilobytes >= 0 else {
                continue
            }
            let (bytes, overflow) = kilobytes.multipliedReportingOverflow(by: 1024)
            parsedBytes = overflow ? Int64.max : bytes
        }
        return parsedBytes
    }

    /// Returns protocol-aware bounded worker limits for concurrent remote directory size traversal.
    public static func defaultRemoteDirectorySizeConcurrency(for kind: ServerProtocolKind) -> Int {
        switch kind {
        case .webdav:
            return SearchService.defaultRemoteSearchConcurrency(for: .webdav)
        case .s3:
            return SearchService.defaultRemoteSearchConcurrency(for: .s3)
        case .sftp, .ssh:
            return SearchService.defaultRemoteSearchConcurrency(for: .sftp)
        case .ftp:
            return SearchService.defaultRemoteSearchConcurrency(for: .ftp)
        case .smb:
            return 1
        }
    }

    private struct DirectorySizeListingOutcome: Sendable {
        let normalizedPath: String
        let depth: Int
        let result: Result<[FileEntry], FileOpError>
    }

    private static func remoteSizeCancelledError() -> FileOpError {
        FileOpError(
            message: GotooL10n.text(
                "remoteSize.error.cancelled",
                defaultValue: "Remote folder size calculation was cancelled"
            )
        )
    }

    public static func calculateDirectorySizeByTraversal(
        rootPath: String,
        maxDepth: Int = 32,
        maxConcurrency: Int = 1,
        listDirectory: @escaping @Sendable (String) async -> Result<[FileEntry], FileOpError>
    ) async -> Result<RemoteDirectorySizeResult, FileOpError> {
        if Task.isCancelled {
            return .failure(remoteSizeCancelledError())
        }

        let effectiveMaxDepth = max(0, maxDepth)
        let workerLimit = max(1, maxConcurrency)
        let normalizedRoot = normalizeRemoteSizePath(rootPath)
        var visitedPaths: Set<String> = [normalizedRoot]
        var dirQueue: [(path: String, depth: Int)] = []
        var queueHeadIndex = 0
        var totalBytes: Int64 = 0
        var itemCount = 0
        var reachedDepthLimit = false

        func processEntries(_ entries: [FileEntry], normalizedDir: String, depth: Int) -> FileOpError? {
            for item in entries {
                if Task.isCancelled {
                    return remoteSizeCancelledError()
                }
                if item.name == "." || item.name == ".." {
                    continue
                }
                itemCount += 1
                if item.isSymlink {
                    if let fileSize = item.fileSize, fileSize > 0 {
                        let (sum, overflow) = totalBytes.addingReportingOverflow(fileSize)
                        totalBytes = overflow ? Int64.max : sum
                    }
                    continue
                }
                if item.isDirectory {
                    let rawChildPath =
                        item.url.path.isEmpty
                        ? (normalizedDir == "/" ? "/\(item.name)" : "\(normalizedDir)/\(item.name)")
                        : item.url.path
                    let normalizedChild = normalizeRemoteSizePath(rawChildPath)
                    guard visitedPaths.insert(normalizedChild).inserted else {
                        continue
                    }
                    if depth + 1 > effectiveMaxDepth {
                        reachedDepthLimit = true
                        continue
                    }
                    dirQueue.append((path: normalizedChild, depth: depth + 1))
                } else if let fileSize = item.fileSize, fileSize > 0 {
                    let (sum, overflow) = totalBytes.addingReportingOverflow(fileSize)
                    totalBytes = overflow ? Int64.max : sum
                }
            }
            return nil
        }

        // List depth 0 first so root errors fail immediately and SFTP ControlMaster warms up before fan-out.
        let rootListing = await listDirectory(normalizedRoot)
        if Task.isCancelled {
            return .failure(remoteSizeCancelledError())
        }
        switch rootListing {
        case .failure(let err):
            return .failure(err)
        case .success(let entries):
            if let err = processEntries(entries, normalizedDir: normalizedRoot, depth: 0) {
                return .failure(err)
            }
        }

        if queueHeadIndex < dirQueue.count {
            let traversalError: FileOpError? = await withTaskGroup(of: DirectorySizeListingOutcome.self) { group in
                var inFlight = 0

                while true {
                    if Task.isCancelled {
                        group.cancelAll()
                        return remoteSizeCancelledError()
                    }

                    while inFlight < workerLimit, queueHeadIndex < dirQueue.count, !Task.isCancelled {
                        let nextDir = dirQueue[queueHeadIndex]
                        queueHeadIndex += 1
                        if queueHeadIndex >= 256 && queueHeadIndex * 2 >= dirQueue.count {
                            dirQueue.removeFirst(queueHeadIndex)
                            queueHeadIndex = 0
                        }
                        inFlight += 1
                        group.addTask {
                            if Task.isCancelled {
                                return DirectorySizeListingOutcome(
                                    normalizedPath: nextDir.path,
                                    depth: nextDir.depth,
                                    result: .failure(remoteSizeCancelledError())
                                )
                            }
                            let listing = await listDirectory(nextDir.path)
                            return DirectorySizeListingOutcome(
                                normalizedPath: nextDir.path,
                                depth: nextDir.depth,
                                result: listing
                            )
                        }
                    }

                    if Task.isCancelled {
                        group.cancelAll()
                        return remoteSizeCancelledError()
                    }

                    guard let outcome = await group.next() else {
                        break
                    }
                    inFlight -= 1

                    if Task.isCancelled {
                        group.cancelAll()
                        return remoteSizeCancelledError()
                    }

                    switch outcome.result {
                    case .failure(let err):
                        group.cancelAll()
                        return err
                    case .success(let entries):
                        if let err = processEntries(entries, normalizedDir: outcome.normalizedPath, depth: outcome.depth) {
                            group.cancelAll()
                            return err
                        }
                    }
                }

                return Task.isCancelled ? remoteSizeCancelledError() : nil
            }

            if let err = traversalError {
                return .failure(err)
            }
        }

        return .success(
            RemoteDirectorySizeResult(
                bytes: totalBytes,
                itemCount: itemCount,
                usedShellDU: false,
                reachedDepthLimit: reachedDepthLimit
            )
        )
    }

    internal static func calculateSFTPDirectorySize(
        remotePath: String,
        maxDepth: Int = 32,
        maxConcurrency: Int = defaultRemoteDirectorySizeConcurrency(for: .sftp),
        runShellDU: @escaping @Sendable (String) async -> Result<String, FileOpError>,
        listDirectory: @escaping @Sendable (String) async -> Result<[FileEntry], FileOpError>
    ) async -> Result<RemoteDirectorySizeResult, FileOpError> {
        if Task.isCancelled {
            return .failure(remoteSizeCancelledError())
        }

        let command = buildRemoteDirectorySizeCommand(remotePath: remotePath)
        let shellResult = await runShellDU(command)
        if Task.isCancelled {
            return .failure(remoteSizeCancelledError())
        }

        if case .success(let output) = shellResult, let bytes = parseRemoteDUOutput(output) {
            return .success(
                RemoteDirectorySizeResult(
                    bytes: bytes,
                    itemCount: nil,
                    usedShellDU: true,
                    reachedDepthLimit: false
                )
            )
        }

        // Fall back to bounded concurrent SFTP listing when SSH shell execution is unavailable or rejected.
        return await calculateDirectorySizeByTraversal(
            rootPath: remotePath,
            maxDepth: maxDepth,
            maxConcurrency: maxConcurrency,
            listDirectory: listDirectory
        )
    }

    public static func calculateRemoteDirectorySize(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        s3SessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 32
    ) async -> Result<RemoteDirectorySizeResult, FileOpError> {
        let workerLimit = defaultRemoteDirectorySizeConcurrency(for: config.kind)
        switch config.kind {
        case .sftp, .ssh:
            return await calculateSFTPDirectorySize(
                remotePath: remotePath,
                maxDepth: maxDepth,
                maxConcurrency: workerLimit,
                runShellDU: { command in
                    await runSSHCommand(
                        config: config,
                        remoteCommand: command,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        timeoutSeconds: 60
                    )
                },
                listDirectory: { path in
                    await BlockingIOExecutor.run(qos: .userInitiated) {
                        listSFTP(
                            config: config,
                            remotePath: path,
                            password: password,
                            tailscaleRoute: tailscaleRoute
                        )
                    }
                }
            )
        case .webdav:
            return await calculateDirectorySizeByTraversal(
                rootPath: remotePath,
                maxDepth: maxDepth,
                maxConcurrency: workerLimit,
                listDirectory: { path in
                    await listWebDAV(
                        config: config,
                        remotePath: path,
                        password: password,
                        tailscaleRoute: tailscaleRoute
                    )
                }
            )
        case .ftp:
            return await FTPService.calculateFTPDirectorySize(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute,
                maxDepth: maxDepth,
                maxConcurrency: workerLimit
            )
        case .s3:
            return await calculateDirectorySizeByTraversal(
                rootPath: remotePath,
                maxDepth: maxDepth,
                maxConcurrency: workerLimit,
                listDirectory: { path in
                    await listS3(
                        config: config,
                        remotePath: path,
                        password: password,
                        sessionToken: s3SessionToken,
                        tailscaleRoute: tailscaleRoute
                    )
                }
            )
        case .smb:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "remoteSize.error.unsupportedProtocol",
                        defaultValue: "Remote folder size calculation is not supported for this protocol."
                    )
                )
            )
        }
    }

    public static func parseSFTPLongListing(
        _ output: String,
        config: ServerConnectionConfig,
        parentPath: String,
        directorySymlinkNames: Set<String> = []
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
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                trimmed.hasPrefix("d") || trimmed.hasPrefix("-") || trimmed.hasPrefix("l")
            else { continue }
            let parts = trimmed.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 9 else { continue }
            let rawName = String(parts[8])
            let isSymlink = trimmed.hasPrefix("l")
            let name: String
            let symlinkTarget: String?
            if isSymlink, let arrowRange = rawName.range(of: " -> ") {
                name = String(rawName[..<arrowRange.lowerBound])
                let target = String(rawName[arrowRange.upperBound...])
                symlinkTarget = target.isEmpty ? nil : target
            } else {
                name = rawName
                symlinkTarget = nil
            }
            if name == "." || name == ".." || name.isEmpty { continue }
            let isDir = trimmed.hasPrefix("d") || (isSymlink && directorySymlinkNames.contains(name))
            let posixPermissions = FileService.parsePOSIXPermissionString(String(parts[0]))
            let ownerName = String(parts[2])
            let groupName = String(parts[3])
            let sizeVal = Int64(parts[4])
            let modDate = parseSFTPDate(month: String(parts[5]), day: String(parts[6]), timeOrYear: String(parts[7]))
            let fullRemote = "\(base)/\(name)"
            if let url = buildSFTPURL(config: config, remotePath: fullRemote) {
                entries.append(
                    FileEntry(
                        url: url,
                        name: name,
                        isDirectory: isDir,
                        isSymlink: isSymlink,
                        fileSize: isDir ? nil : sizeVal,
                        modificationDate: modDate,
                        isRemote: true,
                        posixPermissions: posixPermissions,
                        ownerName: ownerName.isEmpty ? nil : ownerName,
                        groupName: groupName.isEmpty ? nil : groupName,
                        symlinkTarget: symlinkTarget
                    ))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static let sftpDateWithTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d HH:mm"
        return f
    }()

    private static let sftpDateWithYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d"
        return f
    }()

    private static func parseSFTPDate(month: String, day: String, timeOrYear: String) -> Date? {
        if timeOrYear.contains(":") {
            let year = Calendar.current.component(.year, from: Date())
            return sftpDateWithTimeFormatter.date(from: "\(year) \(month) \(day) \(timeOrYear)")
        }
        return sftpDateWithYearFormatter.date(from: "\(timeOrYear) \(month) \(day)")
    }

    // MARK: - 应用内 FTP / FTPS（基于 /usr/bin/curl）

    public static func buildFTPURL(
        config: ServerConnectionConfig,
        remotePath: String,
        ensureTrailingSlash: Bool = false
    ) -> URL? {
        FTPService.buildFTPURL(config: config, remotePath: remotePath, ensureTrailingSlash: ensureTrailingSlash)
    }

    public static func listFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[FileEntry], FileOpError> {
        FTPService.listFTP(config: config, remotePath: remotePath, password: password, tailscaleRoute: tailscaleRoute)
    }

    public static func readFTPPrefix(
        config: ServerConnectionConfig,
        remotePath: String,
        maxBytes: Int,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 15,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Data, FileOpError> {
        await FTPService.readFTPPrefix(
            config: config,
            remotePath: remotePath,
            maxBytes: maxBytes,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            isCancelled: isCancelled
        )
    }

    public static func downloadFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        FTPService.downloadFTP(
            config: config,
            remotePath: remotePath,
            to: localURL,
            password: password,
            tailscaleRoute: tailscaleRoute,
            resumeExisting: resumeExisting,
            bandwidthLimitKBps: bandwidthLimitKBps,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
    }

    public static func downloadFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        to destinationDir: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        isPaused: @escaping @Sendable () -> Bool = { false },
        waitIfPaused: @escaping @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) async -> OpResult {
        await FTPService.downloadFTPDirectory(
            config: config,
            remotePath: remotePath,
            to: destinationDir,
            password: password,
            tailscaleRoute: tailscaleRoute,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
    }

    public static func uploadFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        FTPService.uploadFTP(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            resumeExisting: resumeExisting,
            bandwidthLimitKBps: bandwidthLimitKBps,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
    }

    public static func createFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = false
    ) -> OpResult {
        FTPService.createFTPDirectory(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            allowExisting: allowExisting
        )
    }

    public static func renameFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        FTPService.renameFTP(
            config: config,
            fromPath: fromPath,
            toPath: toPath,
            password: password,
            tailscaleRoute: tailscaleRoute
        )
    }

    public static func renameFTPBatch(
        config: ServerConnectionConfig,
        targets: [FTPService.FTPRenameTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        chunkSize: Int = FTPService.defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        onChunkCompleted: (@Sendable (Int) -> Void)? = nil
    ) -> FTPService.FTPBatchRenameResult {
        FTPService.renameFTPBatch(
            config: config,
            targets: targets,
            password: password,
            tailscaleRoute: tailscaleRoute,
            chunkSize: chunkSize,
            isCancelled: isCancelled,
            onProcessCreated: onProcessCreated,
            onChunkCompleted: onChunkCompleted
        )
    }

    public static func chmodFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        mode: Int,
        recursive: Bool = false,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        FTPService.chmodFTP(
            config: config,
            remotePath: remotePath,
            mode: mode,
            recursive: recursive,
            scope: scope,
            addDirectoryExecuteBit: addDirectoryExecuteBit,
            password: password,
            tailscaleRoute: tailscaleRoute,
            isCancelled: isCancelled
        )
    }

    public static func createFTPDirectoriesBatch(
        config: ServerConnectionConfig,
        remotePaths: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = true,
        chunkSize: Int = FTPService.defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        FTPService.createFTPDirectoriesBatch(
            config: config,
            remotePaths: remotePaths,
            password: password,
            tailscaleRoute: tailscaleRoute,
            allowExisting: allowExisting,
            chunkSize: chunkSize,
            isCancelled: isCancelled
        )
    }

    public static func renameFTPBatch(
        config: ServerConnectionConfig,
        pairs: [FTPService.FTPRenamePair],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        ignoreErrors: Bool = false,
        chunkSize: Int = FTPService.defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onChunkCompleted: (@Sendable (Int) -> Void)? = nil
    ) -> FTPService.FTPBatchRenameResult {
        FTPService.renameFTPBatch(
            config: config,
            pairs: pairs,
            password: password,
            tailscaleRoute: tailscaleRoute,
            ignoreErrors: ignoreErrors,
            chunkSize: chunkSize,
            isCancelled: isCancelled,
            onChunkCompleted: onChunkCompleted
        )
    }

    public static func uploadFTPBatch(
        items: [FTPService.FTPUploadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        maxConcurrency: Int = FTPService.defaultMaxConcurrency,
        chunkSize: Int = FTPService.defaultTransferBatchSize,
        inactivityTimeout: TimeInterval = 60,
        taskItem: TaskQueue.TaskItem? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> FTPService.FTPBatchUploadResult {
        await FTPService.uploadFTPBatch(
            items: items,
            config: config,
            password: password,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            maxConcurrency: maxConcurrency,
            chunkSize: chunkSize,
            inactivityTimeout: inactivityTimeout,
            taskItem: taskItem,
            onProgress: onProgress
        )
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
        FTPService.deleteFTP(
            config: config,
            remotePath: remotePath,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            password: password,
            tailscaleRoute: tailscaleRoute,
            isCancelled: isCancelled
        )
    }

    public static func deleteFTPBatch(
        config: ServerConnectionConfig,
        targets: [FTPService.FTPDeleteTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = FTPService.defaultMaxConcurrency,
        listBatchSize: Int = FTPService.defaultListBatchSize,
        quoteChunkSize: Int = FTPService.defaultQuoteChunkSize,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> FTPService.FTPBatchDeleteResult {
        await FTPService.deleteFTPBatch(
            config: config,
            targets: targets,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxConcurrency: maxConcurrency,
            listBatchSize: listBatchSize,
            quoteChunkSize: quoteChunkSize,
            isCancelled: isCancelled
        )
    }

    // MARK: - SMB 挂载与连接测试

    public static func openNativeMount(config: ServerConnectionConfig) -> OpResult {
        var comps = URLComponents()
        comps.scheme = config.kind == .smb ? "smb" : (config.kind == .ftp ? "ftp" : (config.kind == .sftp ? "sftp" : (config.useTLS ? "https" : "http")))
        comps.host = config.host
        let isDefaultSMB = (config.kind == .smb && config.port == 445)
        comps.port = isDefaultSMB ? nil : config.port
        if !config.username.isEmpty { comps.user = config.username }
        let p = config.basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty && p != "/" {
            comps.path = p.hasPrefix("/") ? p : "/\(p)"
        }
        guard let url = comps.url ?? URL(string: config.displayURL) else {
            return .failure(FileOpError(message: "无法构造服务器 URL"))
        }
        if NSWorkspace.shared.open(url) {
            return .success(())
        }
        if config.kind == .ftp {
            return .failure(FileOpError(message: "当前 macOS 访达不支持直接挂载 FTP，请改用 SFTP 或 WebDAV"))
        }
        return .failure(FileOpError(message: "系统无法打开连接：\(config.displayURL)"))
    }

    public static func testConnection(
        config: ServerConnectionConfig,
        password: String?,
        s3SessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        localIdentity: LocalMachineIdentitySnapshot? = nil
    ) async -> Result<String, FileOpError> {
        let identity = localIdentity ?? LocalHostIdentity.current()
        if case .local(let reason) = identity.classify(serverConfig: config),
            (config.kind == .ssh || config.kind == .sftp || config.kind == .smb)
        {
            return .success("检测到本机地址（\(reason.displayDescription)），将直接打开本地目录或终端")
        }

        switch config.kind {
        case .webdav:
            let res = await listWebDAV(config: config, remotePath: config.basePath, password: password, tailscaleRoute: tailscaleRoute)
            return res.map { "WebDAV 连接成功 · 找到 \($0.count) 项" }

        case .sftp:
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                let res = listSFTPWithResolvedPath(
                    config: config,
                    remotePath: config.basePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
                return res.map { "SFTP 连接成功 · 目录 \($0.resolvedPath)（\($0.entries.count) 项）" }
            }

        case .ssh:
            return await testSSHConnection(config: config, tailscaleRoute: tailscaleRoute)

        case .ftp:
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                let res = listFTP(
                    config: config,
                    remotePath: config.basePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
                return res.map { "FTP 连接成功 · 找到 \($0.count) 项" }
            }

        case .s3:
            return await testS3Connection(
                config: config,
                password: password,
                sessionToken: s3SessionToken,
                tailscaleRoute: tailscaleRoute
            )

        case .smb:
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                testTCPReachability(host: config.host, port: config.port, timeoutSeconds: 5.0)
                    .map { "\(config.kind.rawValue) 端口 \(config.port) 可达，可以挂载连接" }
            }
        }
    }

    private static func testSSHConnection(
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?
    ) async -> Result<String, FileOpError> {
        let target = SSHLaunchTarget.savedServer(config)
        let built = SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: nil,
            tailscaleCLIPath: nil,
            fallbackUsername: "",
            tailscaleDialRoute: tailscaleRoute,
            promptOnUnknownHostKey: SSHHostKeyService.isPromptOnUnknownHostKeyEnabled,
            nonInteractiveProbe: true
        )
        guard case .success(let spec) = built else {
            if case .failure(let err) = built { return .failure(err) }
            return .failure(FileOpError(message: "无法构建 SSH 连接参数"))
        }

        if spec.executable != "/usr/bin/ssh" {
            return .success("将使用 Tailscale SSH 连接 \(config.host)")
        }

        let hostLabel = config.port == 22 ? config.host : "\(config.host):\(config.port)"
        var probeArgs = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=6",
        ]
        probeArgs.append(contentsOf: spec.arguments)
        probeArgs.append("exit")

        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .command,
            host: hostLabel,
            message: "ssh \(probeArgs.joined(separator: " "))"
        )

        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            arguments: probeArgs,
            captureStdout: false,
            captureStderr: true,
            timeoutSeconds: 8.0,
            terminationGraceSeconds: 0.5
        )
        if let error = result.launchError {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .error,
                host: hostLabel,
                message: error.localizedDescription
            )
            return .failure(FileOpError.from(error, action: "测试远程连接"))
        }
        if result.timedOut {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .error,
                host: hostLabel,
                message: "SSH connection test timed out"
            )
            return .failure(FileOpError(message: "SSH 连接测试超时"))
        }
        if result.cancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let errText = String(data: result.stderr, encoding: .utf8) ?? ""
        if result.terminationStatus == 0 {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .response,
                host: hostLabel,
                message: "SSH connection ready (exit 0)"
            )
            return .success("SSH 免密连接就绪")
        }
        if errText.localizedCaseInsensitiveContains("permission denied") {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .response,
                host: hostLabel,
                message: "SSH host reachable (interactive authentication required)"
            )
            return .success("SSH 主机可达（连接时将提示输入密码或私钥口令）")
        }
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .error,
            host: hostLabel,
            message: errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "SSH connection test failed (exit \(result.terminationStatus))"
                : errText
        )
        return .failure(
            makeSSHError(
                from: errText,
                fallback: "SSH 连接测试失败",
                host: config.host,
                port: config.port
            ))
    }

    public static func testTCPReachability(host: String, port: Int, timeoutSeconds: TimeInterval = 5.0) -> Result<Void, FileOpError> {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty, (1...65535).contains(port) else {
            return .failure(FileOpError(message: "主机地址或端口无效"))
        }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultList: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(cleanHost, "\(port)", &hints, &resultList)
        guard gai == 0, let head = resultList else {
            let msg = String(cString: gai_strerror(gai))
            return .failure(FileOpError(message: "无法解析地址 \(cleanHost)：\(msg)"))
        }
        defer { freeaddrinfo(head) }

        var lastErrno: Int32 = ETIMEDOUT
        var ptr: UnsafeMutablePointer<addrinfo>? = head
        while let info = ptr {
            defer { ptr = info.pointee.ai_next }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else {
                lastErrno = errno
                continue
            }
            defer { Darwin.close(fd) }

            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            let conn = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if conn == 0 {
                return .success(())
            }
            if errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, Int32(max(1, Int(timeoutSeconds * 1000))))
                if ready > 0 {
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
                    if soErr == 0 {
                        return .success(())
                    }
                    lastErrno = soErr
                } else if ready == 0 {
                    lastErrno = ETIMEDOUT
                } else {
                    lastErrno = errno
                }
            } else {
                lastErrno = errno
            }
        }
        return .failure(FileOpError(message: "连接 \(cleanHost):\(port) 失败：\(String(cString: strerror(lastErrno)))"))
    }
}

internal struct WebDAVSessionPoolKey: Hashable, Sendable {
    let host: String
    let port: Int
    let useTLS: Bool
    let allowInsecureTLS: Bool
    let proxyMode: ServerProxyMode
    let httpProxyHost: String?
    let httpProxyPort: Int?
    let proxyUsername: String?
    let proxyPassword: String?
    let connectTimeoutSeconds: Int?
    let maxConcurrentTransfers: Int?

    init(
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?,
        proxyPassword: String? = nil
    ) {
        self.host = config.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.port = config.port
        self.useTLS = config.useTLS
        self.allowInsecureTLS = config.useTLS && config.allowInsecureTLS
        self.connectTimeoutSeconds = config.connectTimeoutSeconds
        self.maxConcurrentTransfers = config.effectiveMaxConcurrentTransfers
        if let route = tailscaleRoute,
            let proxyHost = route.httpProxyHost,
            let proxyPort = route.httpProxyPort
        {
            self.proxyMode = .http
            self.httpProxyHost = proxyHost.lowercased()
            self.httpProxyPort = proxyPort
            self.proxyUsername = route.proxyUsername
            self.proxyPassword = route.proxyPassword
        } else if let customProxy = config.activeCustomProxy,
            case .success(let validProxy) = customProxy.validated()
        {
            self.proxyMode = validProxy.mode
            self.httpProxyHost = validProxy.host.lowercased()
            self.httpProxyPort = validProxy.port
            self.proxyUsername = validProxy.username
            self.proxyPassword = proxyPassword
        } else {
            self.proxyMode = .none
            self.httpProxyHost = nil
            self.httpProxyPort = nil
            self.proxyUsername = nil
            self.proxyPassword = nil
        }
    }
}

internal struct WebDAVSessionLease: @unchecked Sendable {
    let key: WebDAVSessionPoolKey
    let sessionID: ObjectIdentifier
    let session: URLSession
    let delegate: WebDAVSessionDelegate
}

internal final class WebDAVSessionPool: @unchecked Sendable {
    static let shared = WebDAVSessionPool()

    private struct Entry {
        let sessionID: ObjectIdentifier
        let session: URLSession
        let delegate: WebDAVSessionDelegate
        var activeTaskCount: Int
        var lastUsedAt: Date
    }

    private let lock = NSLock()
    private var entries: [WebDAVSessionPoolKey: Entry] = [:]
    private let idleTimeout: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let sessionFactory: @Sendable (ServerConnectionConfig, TailscaleDialRoute?, WebDAVSessionDelegate) -> URLSession

    init(
        idleTimeout: TimeInterval = 120,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        sessionFactory: (@Sendable (ServerConnectionConfig, TailscaleDialRoute?, WebDAVSessionDelegate) -> URLSession)? = nil
    ) {
        self.idleTimeout = max(0.05, idleTimeout)
        self.nowProvider = nowProvider
        self.sessionFactory =
            sessionFactory
            ?? { config, tailscaleRoute, delegate in
                let queue = OperationQueue()
                let effectiveOps = config.effectiveMaxConcurrentTransfers.map { max(1, min(4, $0)) } ?? 4
                queue.maxConcurrentOperationCount = effectiveOps
                let customProxyPassword =
                    (tailscaleRoute == nil && config.activeCustomProxy != nil)
                    ? KeychainHelper.loadProxyPassword(for: config.id)
                    : nil
                let cfg = NetworkService.makeWebDAVConfiguration(
                    config: config,
                    tailscaleRoute: tailscaleRoute,
                    timeoutInterval: 120,
                    maxConnectionsPerHost: 6,
                    proxyPassword: customProxyPassword
                )
                return URLSession(configuration: cfg, delegate: delegate, delegateQueue: queue)
            }
    }

    func acquire(config: ServerConnectionConfig, tailscaleRoute: TailscaleDialRoute?) -> WebDAVSessionLease {
        let customProxyPassword =
            (tailscaleRoute == nil && config.activeCustomProxy != nil)
            ? KeychainHelper.loadProxyPassword(for: config.id)
            : nil
        let key = WebDAVSessionPoolKey(
            config: config,
            tailscaleRoute: tailscaleRoute,
            proxyPassword: customProxyPassword
        )
        let currentTime = nowProvider()
        var evicted: [URLSession] = []

        let lease: WebDAVSessionLease = lock.withLock {
            evicted = collectIdleSessionsLocked(at: currentTime)
            if var existing = entries[key] {
                existing.activeTaskCount += 1
                existing.lastUsedAt = currentTime
                entries[key] = existing
                return WebDAVSessionLease(
                    key: key,
                    sessionID: existing.sessionID,
                    session: existing.session,
                    delegate: existing.delegate
                )
            }
            let delegate = WebDAVSessionDelegate(
                host: config.host,
                allowInsecureTLS: config.allowInsecureTLS,
                tailscaleRoute: tailscaleRoute,
                customProxy: tailscaleRoute == nil ? config.activeCustomProxy : nil,
                customProxyPassword: customProxyPassword
            )
            let session = sessionFactory(config, tailscaleRoute, delegate)
            let sessionID = ObjectIdentifier(session)
            entries[key] = Entry(
                sessionID: sessionID,
                session: session,
                delegate: delegate,
                activeTaskCount: 1,
                lastUsedAt: currentTime
            )
            return WebDAVSessionLease(
                key: key,
                sessionID: sessionID,
                session: session,
                delegate: delegate
            )
        }

        for session in evicted {
            session.finishTasksAndInvalidate()
        }
        return lease
    }

    func release(_ lease: WebDAVSessionLease) {
        let currentTime = nowProvider()
        let shouldScheduleSweep: Bool = lock.withLock {
            guard var entry = entries[lease.key], entry.sessionID == lease.sessionID else {
                return false
            }
            entry.activeTaskCount = max(0, entry.activeTaskCount - 1)
            entry.lastUsedAt = currentTime
            entries[lease.key] = entry
            return entry.activeTaskCount == 0
        }
        if shouldScheduleSweep {
            let delay = idleTimeout
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
                _ = self?.evictIdleSessions()
            }
        }
    }

    @discardableResult
    func evictIdleSessions(at date: Date? = nil) -> Int {
        let currentTime = date ?? nowProvider()
        let evicted = lock.withLock {
            collectIdleSessionsLocked(at: currentTime)
        }
        for session in evicted {
            session.finishTasksAndInvalidate()
        }
        return evicted.count
    }

    func invalidate(for config: ServerConnectionConfig) {
        let normalizedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let removed: [URLSession] = lock.withLock {
            let keysToRemove = entries.keys.filter { $0.host == normalizedHost }
            return keysToRemove.compactMap { entries.removeValue(forKey: $0)?.session }
        }
        for session in removed {
            session.finishTasksAndInvalidate()
        }
    }

    func invalidateProxySessions() {
        let removed: [URLSession] = lock.withLock {
            let keysToRemove = entries.keys.filter { $0.httpProxyHost != nil || $0.httpProxyPort != nil }
            return keysToRemove.compactMap { entries.removeValue(forKey: $0)?.session }
        }
        for session in removed {
            session.finishTasksAndInvalidate()
        }
    }

    func invalidateAll() {
        let removed: [URLSession] = lock.withLock {
            let sessions = entries.values.map(\.session)
            entries.removeAll()
            return sessions
        }
        for session in removed {
            session.finishTasksAndInvalidate()
        }
    }

    var pooledSessionCount: Int {
        lock.withLock { entries.count }
    }

    private func collectIdleSessionsLocked(at currentTime: Date) -> [URLSession] {
        var expiredKeys: [WebDAVSessionPoolKey] = []
        for (key, entry) in entries where entry.activeTaskCount == 0 {
            if currentTime.timeIntervalSince(entry.lastUsedAt) >= idleTimeout {
                expiredKeys.append(key)
            }
        }
        return expiredKeys.compactMap { entries.removeValue(forKey: $0)?.session }
    }
}

internal struct WebDAVSessionPolicy: Sendable {
    let host: String
    let allowInsecureTLS: Bool
    let proxyHost: String?
    let proxyPort: Int?
    let proxyUsername: String?
    let proxyPassword: String?

    init(
        host: String,
        allowInsecureTLS: Bool,
        tailscaleRoute: TailscaleDialRoute? = nil,
        customProxy: ServerProxyConfig? = nil,
        customProxyPassword: String? = nil
    ) {
        self.host = host
        self.allowInsecureTLS = allowInsecureTLS
        if let route = tailscaleRoute, route.httpProxyHost != nil {
            self.proxyHost = route.httpProxyHost
            self.proxyPort = route.httpProxyPort
            self.proxyUsername = route.proxyUsername
            self.proxyPassword = route.proxyPassword
        } else if let customProxy, customProxy.mode != .none,
            case .success(let validProxy) = customProxy.validated()
        {
            self.proxyHost = validProxy.host
            self.proxyPort = validProxy.port
            self.proxyUsername = validProxy.username
            self.proxyPassword = customProxyPassword
        } else {
            self.proxyHost = nil
            self.proxyPort = nil
            self.proxyUsername = nil
            self.proxyPassword = nil
        }
    }

    internal func proxyAuthenticationResponse(
        isProxy: Bool,
        host challengeHost: String,
        port challengePort: Int,
        authenticationMethod: String,
        previousFailureCount: Int
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?)? {
        guard isProxy,
            let proxyUsername, !proxyUsername.isEmpty,
            let proxyPassword, !proxyPassword.isEmpty,
            let proxyHost, !proxyHost.isEmpty,
            let proxyPort,
            challengeHost.caseInsensitiveCompare(proxyHost) == .orderedSame,
            challengePort == proxyPort
        else {
            return nil
        }
        guard authenticationMethod == NSURLAuthenticationMethodHTTPBasic || authenticationMethod == NSURLAuthenticationMethodDefault else {
            return nil
        }
        if previousFailureCount > 0 {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(user: proxyUsername, password: proxyPassword, persistence: .none))
    }

    func handleAuthenticationChallenge(
        _ challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            allowInsecureTLS,
            space.host.caseInsensitiveCompare(host) == .orderedSame,
            let trust = space.serverTrust
        {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if let (disposition, credential) = proxyAuthenticationResponse(
            isProxy: space.isProxy(),
            host: space.host,
            port: space.port,
            authenticationMethod: space.authenticationMethod,
            previousFailureCount: challenge.previousFailureCount
        ) {
            completionHandler(disposition, credential)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func handleRedirect(
        task: URLSessionTask, response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(
            HTTPRedirectPolicy.sanitizedRedirectRequest(
                originalRequest: task.originalRequest, responseURL: response.url, newRequest: request, preserveOriginalAuthorizationOnSameOrigin: true))
    }
}

internal final class WebDAVSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, URLSessionDataDelegate, URLSessionDownloadDelegate,
    @unchecked Sendable
{
    private final class TaskHandler: @unchecked Sendable {
        let destinationURL: URL?
        let preserveModificationDate: Bool
        let expectedUploadBytes: Int64
        let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
        let onComplete: @Sendable (OpResult) -> Void
        let makeUploadStream: (@Sendable () -> ThrottledUploadStream?)?
        let downloadThrottle = TransferThrottleController(direction: .download)
        let uploadThrottle = TransferThrottleController(direction: .upload)

        private let stateLock = NSLock()
        private var tempFileURL: URL?
        private var fileHandle: FileHandle?
        private var bytesWritten: Int64 = 0
        private var expectedDownloadBytes: Int64 = NSURLSessionTransferSizeUnknown
        private var writeError: FileOpError?
        private var activeUploadStream: ThrottledUploadStream?

        init(
            destinationURL: URL?,
            preserveModificationDate: Bool = false,
            expectedUploadBytes: Int64 = 0,
            uploadStream: ThrottledUploadStream? = nil,
            makeUploadStream: (@Sendable () -> ThrottledUploadStream?)? = nil,
            onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
            onComplete: @escaping @Sendable (OpResult) -> Void
        ) {
            self.destinationURL = destinationURL
            self.preserveModificationDate = preserveModificationDate
            self.expectedUploadBytes = max(0, expectedUploadBytes)
            self.activeUploadStream = uploadStream
            self.makeUploadStream = makeUploadStream
            self.onProgress = onProgress
            self.onComplete = onComplete
        }

        func prepareDownloadStream(expectedLength: Int64) -> FileOpError? {
            stateLock.withLock {
                expectedDownloadBytes = expectedLength
                if fileHandle != nil { return nil }
                return openTempFileLocked()
            }
        }

        func appendDownloadData(_ data: Data) -> Result<(Int64, Int64), FileOpError> {
            stateLock.withLock {
                if let existingError = writeError {
                    return .failure(existingError)
                }
                if fileHandle == nil, let openErr = openTempFileLocked() {
                    writeError = openErr
                    return .failure(openErr)
                }
                guard let handle = fileHandle else {
                    let err = FileOpError(message: GotooL10n.text("network.transfer.tempFileError", defaultValue: "Failed to open temporary download file"))
                    writeError = err
                    return .failure(err)
                }
                do {
                    try handle.write(contentsOf: data)
                    bytesWritten += Int64(data.count)
                    return .success((bytesWritten, expectedDownloadBytes))
                } catch {
                    let err = FileOpError.from(error)
                    writeError = err
                    return .failure(err)
                }
            }
        }

        func finishDownloadStreamForFinalization() -> (tempURL: URL?, writeError: FileOpError?) {
            downloadThrottle.cancel()
            return stateLock.withLock {
                if fileHandle == nil, tempFileURL == nil, writeError == nil {
                    _ = openTempFileLocked()
                }
                try? fileHandle?.close()
                fileHandle = nil
                return (tempFileURL, writeError)
            }
        }

        var hasActiveUploadStream: Bool {
            stateLock.withLock { activeUploadStream != nil }
        }

        func cleanupResources() {
            downloadThrottle.cancel()
            uploadThrottle.cancel()
            let (streamToCancel, urlToRemove): (ThrottledUploadStream?, URL?) = stateLock.withLock {
                try? fileHandle?.close()
                fileHandle = nil
                let temp = tempFileURL
                tempFileURL = nil
                let stream = activeUploadStream
                activeUploadStream = nil
                return (stream, temp)
            }
            streamToCancel?.cancel()
            if let urlToRemove {
                try? FileManager.default.removeItem(at: urlToRemove)
            }
        }

        func replaceUploadStream() -> InputStream? {
            let newStream = makeUploadStream?()
            let previous: ThrottledUploadStream? = stateLock.withLock {
                let old = activeUploadStream
                activeUploadStream = newStream
                return old
            }
            previous?.cancel()
            return newStream?.inputStream
        }

        private func openTempFileLocked() -> FileOpError? {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-webdav-dl-\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                return FileOpError(message: GotooL10n.text("network.transfer.tempFileError", defaultValue: "Failed to open temporary download file"))
            }
            do {
                fileHandle = try FileHandle(forWritingTo: url)
                tempFileURL = url
                return nil
            } catch {
                try? FileManager.default.removeItem(at: url)
                return FileOpError.from(error)
            }
        }
    }

    private let policy: WebDAVSessionPolicy
    private let handlersByTaskID = OSAllocatedUnfairLock(initialState: [Int: TaskHandler]())

    init(
        host: String,
        allowInsecureTLS: Bool,
        tailscaleRoute: TailscaleDialRoute? = nil,
        customProxy: ServerProxyConfig? = nil,
        customProxyPassword: String? = nil
    ) {
        self.policy = WebDAVSessionPolicy(
            host: host,
            allowInsecureTLS: allowInsecureTLS,
            tailscaleRoute: tailscaleRoute,
            customProxy: customProxy,
            customProxyPassword: customProxyPassword
        )
    }

    func registerDownloadTask(
        _ taskIdentifier: Int,
        destinationURL: URL?,
        preserveModificationDate: Bool = false,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onComplete: @escaping @Sendable (OpResult) -> Void
    ) {
        handlersByTaskID.withLock {
            $0[taskIdentifier] = TaskHandler(
                destinationURL: destinationURL,
                preserveModificationDate: preserveModificationDate,
                onProgress: onProgress,
                onComplete: onComplete
            )
        }
    }

    func registerUploadTask(
        _ taskIdentifier: Int,
        expectedBytes: Int64,
        uploadStream: ThrottledUploadStream?,
        makeUploadStream: (@Sendable () -> ThrottledUploadStream?)?,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onComplete: @escaping @Sendable (OpResult) -> Void
    ) {
        handlersByTaskID.withLock {
            $0[taskIdentifier] = TaskHandler(
                destinationURL: nil,
                expectedUploadBytes: expectedBytes,
                uploadStream: uploadStream,
                makeUploadStream: makeUploadStream,
                onProgress: onProgress,
                onComplete: onComplete
            )
        }
    }

    var activeHandlerCount: Int {
        handlersByTaskID.withLock { $0.count }
    }

    private func handler(for taskIdentifier: Int) -> TaskHandler? {
        handlersByTaskID.withLock { $0[taskIdentifier] }
    }

    private func takeHandler(for taskIdentifier: Int) -> TaskHandler? {
        handlersByTaskID.withLock { $0.removeValue(forKey: taskIdentifier) }
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        policy.handleAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        policy.handleRedirect(task: task, response: response, newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void
    ) {
        guard let handler = handler(for: task.taskIdentifier) else {
            completionHandler(nil)
            return
        }
        completionHandler(handler.replaceUploadStream())
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let handler = handler(for: dataTask.taskIdentifier), handler.destinationURL != nil else {
            completionHandler(.allow)
            return
        }
        if handler.prepareDownloadStream(expectedLength: response.expectedContentLength) != nil {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handler = handler(for: dataTask.taskIdentifier), handler.destinationURL != nil else { return }
        switch handler.appendDownloadData(data) {
        case .success(let (written, expected)):
            TransferDelegateHelpers.reportInFlightProgress(
                completedBytes: written,
                expectedBytes: expected,
                to: handler.onProgress
            )
            handler.downloadThrottle.pace(receivedBytes: data.count, for: dataTask)
        case .failure:
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let handler = handler(for: downloadTask.taskIdentifier) else { return }
        TransferDelegateHelpers.reportInFlightProgress(
            completedBytes: totalBytesWritten,
            expectedBytes: totalBytesExpectedToWrite,
            to: handler.onProgress
        )
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let handler = takeHandler(for: downloadTask.taskIdentifier) else { return }
        defer { handler.cleanupResources() }
        guard let dest = handler.destinationURL else {
            let statusResult = TransferDelegateHelpers.validateDownloadHTTPStatus(response: downloadTask.response).map(OpResult.failure) ?? .success(())
            handler.onComplete(statusResult)
            return
        }
        switch TransferDelegateHelpers.finalizeDownload(
            from: location, to: dest, response: downloadTask.response, currentRequest: downloadTask.currentRequest,
            originalRequest: downloadTask.originalRequest, preserveModificationDate: handler.preserveModificationDate)
        {
        case .success(let size):
            handler.onProgress?(1.0, size, size)
            handler.onComplete(.success(()))
        case .failure(let err):
            handler.onComplete(.failure(err))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let handler = handler(for: task.taskIdentifier) else { return }
        let expected = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : handler.expectedUploadBytes
        TransferDelegateHelpers.reportInFlightProgress(
            completedBytes: totalBytesSent,
            expectedBytes: expected,
            to: handler.onProgress
        )
        if !handler.hasActiveUploadStream, bytesSent > 0 {
            handler.uploadThrottle.pace(bytes: Int(min(bytesSent, Int64(Int.max))), for: task)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let handler = takeHandler(for: task.taskIdentifier) else { return }
        if let dest = handler.destinationURL {
            let (tempURL, writeError) = handler.finishDownloadStreamForFinalization()
            defer { handler.cleanupResources() }
            if let writeError {
                handler.onComplete(.failure(writeError))
                return
            }
            if let error {
                handler.onComplete(.failure(FileOpError.from(error, action: "传输文件")))
                return
            }
            guard let tempURL else {
                handler.onComplete(
                    .failure(FileOpError(message: GotooL10n.text("network.transfer.tempFileError", defaultValue: "Failed to open temporary download file")))
                )
                return
            }
            switch TransferDelegateHelpers.finalizeDownload(
                from: tempURL, to: dest, response: task.response, currentRequest: task.currentRequest,
                originalRequest: task.originalRequest, preserveModificationDate: handler.preserveModificationDate)
            {
            case .success(let size):
                handler.onProgress?(1.0, size, size)
                handler.onComplete(.success(()))
            case .failure(let err):
                handler.onComplete(.failure(err))
            }
            return
        }

        defer { handler.cleanupResources() }
        if let error {
            handler.onComplete(.failure(FileOpError.from(error, action: "传输文件")))
            return
        }
        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            handler.onComplete(.failure(FileOpError(message: "上传失败：HTTP \(http.statusCode)")))
            return
        }
        let sent = max(task.countOfBytesSent, handler.expectedUploadBytes)
        let expected = max(sent, max(task.countOfBytesExpectedToSend, handler.expectedUploadBytes))
        handler.onProgress?(1.0, sent, expected)
        handler.onComplete(.success(()))
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        let remaining: [TaskHandler] = handlersByTaskID.withLock { map in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        let opError: FileOpError
        if let error {
            opError = FileOpError.from(error, action: "传输文件")
        } else {
            opError = FileOpError(
                message: GotooL10n.text(
                    "network.transfer.sessionClosed",
                    defaultValue: "Transfer session closed"
                )
            )
        }
        for handler in remaining {
            handler.cleanupResources()
            handler.onComplete(.failure(opError))
        }
    }
}

private final class WebDAVXMLParser: NSObject, XMLParserDelegate {
    private let baseURL: URL
    private var entries: [FileEntry] = []

    private var inResponse = false
    private var currentText = ""
    private var href: String = ""
    private var displayName: String = ""
    private var contentLength: Int64?
    private var lastModified: Date?
    private var isCollection = false

    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func parse(data: Data) -> [FileEntry] {
        parseStrict(data: data) ?? []
    }

    func parseStrict(data: Data) -> [FileEntry]? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { return nil }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        currentText = ""
        if name == "response" {
            inResponse = true
            href = ""
            displayName = ""
            contentLength = nil
            lastModified = nil
            isCollection = false
        } else if inResponse && name == "collection" {
            isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inResponse else { return }
        let name = localName(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "href":
            href = text
        case "displayname":
            displayName = text
        case "getcontentlength":
            contentLength = Int64(text)
        case "getlastmodified":
            lastModified = Self.rfc1123Formatter.date(from: text) ?? LockedISO8601DateParser.parse(text)
        case "response":
            inResponse = false
            appendCurrentEntry()
        default:
            break
        }
    }

    private func appendCurrentEntry() {
        let encodedHref = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
        let resolvedURL =
            URL(string: href, relativeTo: baseURL)?.absoluteURL
            ?? URL(string: href)
            ?? URL(string: encodedHref, relativeTo: baseURL)?.absoluteURL
            ?? URL(string: encodedHref)
        guard let itemURL = resolvedURL else { return }
        // 跳过当前目录自身条目
        let normBase = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normItem = itemURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normBase == normItem { return }

        let fallbackName = itemURL.lastPathComponent.removingPercentEncoding ?? itemURL.lastPathComponent
        let title = displayName.isEmpty ? fallbackName : displayName
        guard !title.isEmpty else { return }

        entries.append(
            FileEntry(
                url: itemURL,
                name: title,
                isDirectory: isCollection,
                fileSize: isCollection ? nil : contentLength,
                modificationDate: lastModified,
                isRemote: true
            ))
    }
}

private final class LockedOneShotFlag: Sendable {
    private let available = OSAllocatedUnfairLock(initialState: true)

    func consumeIfAvailable() -> Bool {
        available.withLock { state in
            guard state else { return false }
            state = false
            return true
        }
    }
}

private final class LockedURLSessionTaskBox: Sendable {
    private struct State: Sendable {
        var task: URLSessionTask?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func bind(_ sessionTask: URLSessionTask) {
        let shouldCancel = state.withLock { state -> Bool in
            state.task = sessionTask
            return state.cancelled
        }
        if shouldCancel {
            sessionTask.cancel()
        }
    }

    func cancel() {
        let active = state.withLock { state -> URLSessionTask? in
            state.cancelled = true
            return state.task
        }
        active?.cancel()
    }
}

private final class LockedIntBox: Sendable {
    private let storage = OSAllocatedUnfairLock<Int?>(initialState: nil)

    var value: Int? {
        storage.withLock { $0 }
    }

    func set(_ newValue: Int) {
        storage.withLock { $0 = newValue }
    }
}

private final class LockedLineBuffer: Sendable {
    private let pending = OSAllocatedUnfairLock(initialState: Data())

    func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        return pending.withLock { state in
            state.append(chunk)
            var lines: [String] = []
            while let newlineIdx = state.firstIndex(of: 0x0A) {
                let lineData = state[..<newlineIdx]
                state.removeSubrange(...newlineIdx)
                let raw = String(data: lineData, encoding: .utf8) ?? ""
                let clean = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
                lines.append(clean)
            }
            return lines
        }
    }

    func flushRemaining() -> String? {
        pending.withLock { state in
            guard !state.isEmpty else { return nil }
            let data = state
            state.removeAll()
            let raw = String(data: data, encoding: .utf8) ?? ""
            let clean = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            return clean.isEmpty ? nil : clean
        }
    }
}

internal final class SFTPBatchProgressTracker: Sendable {
    private struct State: Sendable {
        var activeIndex: Int?
        var nextIndex: Int = 0
        var completedCount: Int = 0
        var completedBytes: Int64 = 0
        var usesPromptFraming: Bool = false
    }

    private let itemSizes: [Int64]
    private let commandPrefix: String
    private let transferPrefix: String
    private let totalBytes: Int64
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private let onItemCompleted: (@Sendable (Int) -> Void)?
    private let state = OSAllocatedUnfairLock(initialState: State())

    convenience init(
        items: [NetworkService.SFTPUploadItem],
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        self.init(
            itemSizes: items.map { max(0, $0.byteSize) },
            commandPrefix: "put",
            transferPrefix: "Uploading",
            onProgress: onProgress,
            onItemCompleted: nil
        )
    }

    init(
        itemSizes: [Int64],
        commandPrefix: String,
        transferPrefix: String,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil
    ) {
        self.itemSizes = itemSizes.map { max(0, $0) }
        self.commandPrefix = commandPrefix
        self.transferPrefix = transferPrefix
        self.totalBytes = itemSizes.reduce(Int64(0)) { $0 + max(0, $1) }
        self.onProgress = onProgress
        self.onItemCompleted = onItemCompleted
    }

    func consumeStdoutLine(_ rawLine: String) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let commandWithSpace = "\(commandPrefix) "
        let nonFatalCommandWithSpace = "-\(commandPrefix) "
        let transferWithSpace = "\(transferPrefix) "

        let completion: (Int, Double, Int64, Int64)? = state.withLock { state in
            if trimmed.hasPrefix("sftp>") {
                state.usesPromptFraming = true
                let update = completeActiveItemLocked(&state)
                let remainder = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if (remainder.hasPrefix(commandWithSpace) || remainder.hasPrefix(nonFatalCommandWithSpace))
                    && state.nextIndex < itemSizes.count
                {
                    state.activeIndex = state.nextIndex
                    state.nextIndex += 1
                }
                return update
            }
            if !state.usesPromptFraming && trimmed.hasPrefix(transferWithSpace) {
                let update = completeActiveItemLocked(&state)
                if state.nextIndex < itemSizes.count {
                    state.activeIndex = state.nextIndex
                    state.nextIndex += 1
                }
                return update
            }
            return nil
        }

        if let (completedIdx, ratio, done, total) = completion {
            onItemCompleted?(completedIdx)
            onProgress?(ratio, done, total)
        }
    }

    func finish() {
        let (remainingIdx, finalBytes): (Int?, Int64) = state.withLock { state in
            let pending = state.activeIndex
            state.activeIndex = nil
            state.completedCount = itemSizes.count
            state.completedBytes = totalBytes
            return (pending, totalBytes)
        }
        if let remainingIdx {
            onItemCompleted?(remainingIdx)
        }
        onProgress?(1.0, finalBytes, finalBytes)
    }

    private func completeActiveItemLocked(_ state: inout State) -> (Int, Double, Int64, Int64)? {
        guard let idx = state.activeIndex else { return nil }
        state.activeIndex = nil
        state.completedCount += 1
        state.completedBytes += itemSizes[idx]
        let ratio: Double
        if totalBytes > 0 {
            ratio = min(0.99, Double(state.completedBytes) / Double(totalBytes))
        } else {
            ratio = min(0.99, Double(state.completedCount) / Double(max(1, itemSizes.count)))
        }
        return (idx, ratio, state.completedBytes, totalBytes)
    }
}

// MARK: - S3 Object Storage Operations

public extension NetworkService {
    static let s3Client = S3Client()

    static func listS3(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> Result<[FileEntry], FileOpError> {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        do {
            let entries = try await s3Client.listDirectoryEntries(
                config: config,
                remotePath: remotePath,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            return .success(entries)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 List"))
        }
    }

    static func downloadS3(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        to destination: URL,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> OpResult {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        do {
            try await s3Client.downloadObject(
                config: config,
                remotePath: remotePath,
                to: destination,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute,
                onProgress: onProgress
            )
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Download"))
        }
    }

    static func uploadS3(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> OpResult {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        do {
            try await s3Client.uploadFile(
                config: config,
                localURL: localURL,
                remotePath: remotePath,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute,
                onProgress: onProgress
            )
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Upload"))
        }
    }

    static func createS3Directory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        do {
            try await s3Client.createFolder(
                config: config,
                remotePath: remotePath,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Create Folder"))
        }
    }

    static func deleteS3(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        let (bucketOpt, key) = S3Client.splitBucketAndKey(config: config, remotePath: remotePath)
        guard let bucket = bucketOpt, !bucket.isEmpty, !key.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("s3.error.missingBucketOrKey", defaultValue: "Missing S3 bucket or object key")))
        }
        do {
            try await s3Client.deleteObject(
                config: config,
                bucket: bucket,
                key: key,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Delete"))
        }
    }

    static func copyS3(
        config: ServerConnectionConfig,
        sourcePath: String,
        destinationPath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        let (srcBucketOpt, srcKey) = S3Client.splitBucketAndKey(config: config, remotePath: sourcePath)
        let (dstBucketOpt, dstKey) = S3Client.splitBucketAndKey(config: config, remotePath: destinationPath)
        guard let srcBucket = srcBucketOpt, !srcBucket.isEmpty, !srcKey.isEmpty,
            let dstBucket = dstBucketOpt, !dstBucket.isEmpty, !dstKey.isEmpty
        else {
            return .failure(FileOpError(message: GotooL10n.text("s3.error.missingBucketOrKey", defaultValue: "Missing S3 bucket or object key")))
        }
        do {
            try await s3Client.copyObject(
                config: config,
                sourceBucket: srcBucket,
                sourceKey: srcKey,
                destinationBucket: dstBucket,
                destinationKey: dstKey,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            return .success(())
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Copy"))
        }
    }

    static func renameS3(
        config: ServerConnectionConfig,
        sourcePath: String,
        destinationPath: String,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> OpResult {
        let copyResult = await copyS3(
            config: config,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            password: password,
            sessionToken: sessionToken,
            tailscaleRoute: tailscaleRoute
        )
        if case .failure(let err) = copyResult {
            return .failure(err)
        }
        return await deleteS3(
            config: config,
            remotePath: sourcePath,
            password: password,
            sessionToken: sessionToken,
            tailscaleRoute: tailscaleRoute
        )
    }

    static func testS3Connection(
        config: ServerConnectionConfig,
        password: String? = nil,
        sessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async -> Result<String, FileOpError> {
        let credentials = S3Client.loadCredentials(
            for: config,
            passwordOverride: password,
            sessionTokenOverride: sessionToken
        )
        do {
            let summary = try await s3Client.testConnection(
                config: config,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            return .success(summary)
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "S3 Test Connection"))
        }
    }
}
