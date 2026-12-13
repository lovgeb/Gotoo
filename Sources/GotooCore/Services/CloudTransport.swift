import Foundation
import Security

// MARK: - HTTP 传输抽象

public protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)

    func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError>
}

// MARK: - URLSession 实现（支持 308 重定向抑制与流式进度）

public final class URLSessionCloudTransport: CloudHTTPTransport, @unchecked Sendable {

    private let session: URLSession
    private let transferSession: URLSession
    private let transferDelegate: CloudTransferDelegateMultiplexer
    private let transferQueue: OperationQueue

    internal var sharedTransferSession: URLSession { transferSession }
    internal var activeTransferHandlerCount: Int { transferDelegate.activeHandlerCount }

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.session = URLSession(configuration: configuration)
        let transferConfig = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        let queue = OperationQueue()
        queue.name = "com.gotoo.cloud.transfer.delegate"
        queue.maxConcurrentOperationCount = 1
        let delegate = CloudTransferDelegateMultiplexer()
        self.transferQueue = queue
        self.transferDelegate = delegate
        self.transferSession = URLSession(
            configuration: transferConfig,
            delegate: delegate,
            delegateQueue: queue
        )
    }

    deinit {
        session.finishTasksAndInvalidate()
        transferSession.finishTasksAndInvalidate()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FileOpError(message: "无效的 HTTP 响应")
        }
        return (data, http)
    }

    public func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        let taskBox = LockedTaskBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = CloudDownloadTransferDelegate(
                    destinationURL: destination,
                    onProgress: onProgress
                ) { result in
                    continuation.resume(returning: result)
                }
                let task = transferSession.downloadTask(with: request)
                transferDelegate.registerDownload(delegate, for: task.taskIdentifier)
                taskBox.set(task)
                onTaskCreated(task)
                if Task.isCancelled {
                    task.cancel()
                }
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    public func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        if Task.isCancelled {
            return .failure(FileOpError(message: "任务已取消"))
        }
        if let fileURL, !FileManager.default.fileExists(atPath: fileURL.path) {
            return .failure(FileOpError(message: "待上传文件不存在：\(fileURL.lastPathComponent)"))
        }
        let taskBox = LockedTaskBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = CloudUploadTransferDelegate(onProgress: onProgress) { result in
                    continuation.resume(returning: result)
                }
                let task: URLSessionUploadTask
                if let fileURL {
                    task = transferSession.uploadTask(with: request, fromFile: fileURL)
                } else {
                    task = transferSession.uploadTask(with: request, from: bodyData ?? Data())
                }
                transferDelegate.registerUpload(delegate, for: task.taskIdentifier)
                taskBox.set(task)
                onTaskCreated(task)
                if Task.isCancelled {
                    task.cancel()
                }
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }
}

private final class CloudTransferDelegateMultiplexer: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var downloadHandlers: [Int: CloudDownloadTransferDelegate] = [:]
    private var uploadHandlers: [Int: CloudUploadTransferDelegate] = [:]

    var activeHandlerCount: Int {
        lock.withLock { downloadHandlers.count + uploadHandlers.count }
    }

    func registerDownload(_ handler: CloudDownloadTransferDelegate, for taskIdentifier: Int) {
        lock.withLock {
            downloadHandlers[taskIdentifier] = handler
        }
    }

    func registerUpload(_ handler: CloudUploadTransferDelegate, for taskIdentifier: Int) {
        lock.withLock {
            uploadHandlers[taskIdentifier] = handler
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let handler = lock.withLock { downloadHandlers[downloadTask.taskIdentifier] }
        handler?.urlSession(
            session,
            downloadTask: downloadTask,
            didWriteData: bytesWritten,
            totalBytesWritten: totalBytesWritten,
            totalBytesExpectedToWrite: totalBytesExpectedToWrite
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let handler = lock.withLock { downloadHandlers[downloadTask.taskIdentifier] }
        handler?.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let handler = lock.withLock { uploadHandlers[task.taskIdentifier] }
        if let handler {
            handler.urlSession(
                session,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: request,
                completionHandler: completionHandler
            )
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let handler = lock.withLock { uploadHandlers[task.taskIdentifier] }
        handler?.urlSession(
            session,
            task: task,
            didSendBodyData: bytesSent,
            totalBytesSent: totalBytesSent,
            totalBytesExpectedToSend: totalBytesExpectedToSend
        )
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let handler = lock.withLock { uploadHandlers[dataTask.taskIdentifier] }
        handler?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (downloadHandler, uploadHandler) = lock.withLock {
            (
                downloadHandlers.removeValue(forKey: task.taskIdentifier),
                uploadHandlers.removeValue(forKey: task.taskIdentifier)
            )
        }
        downloadHandler?.urlSession(session, task: task, didCompleteWithError: error)
        uploadHandler?.urlSession(session, task: task, didCompleteWithError: error)
    }
}

internal actor CloudTokenRefreshCoordinator {
    private var inFlight: [UUID: Task<CloudOAuthToken, Error>] = [:]

    func refresh(
        accountID: UUID,
        failedAccessToken: String? = nil,
        currentToken: @Sendable () -> CloudOAuthToken?,
        isStillValid: @Sendable (CloudOAuthToken) -> Bool,
        operation: @escaping @Sendable () async throws -> CloudOAuthToken
    ) async throws -> CloudOAuthToken {
        if let existing = inFlight[accountID] {
            return try await existing.value
        }
        if let failedAccessToken,
           let stored = currentToken(),
           stored.accessToken != failedAccessToken,
           isStillValid(stored) {
            return stored
        }
        let task = Task<CloudOAuthToken, Error> {
            try await operation()
        }
        inFlight[accountID] = task
        defer {
            inFlight.removeValue(forKey: accountID)
        }
        return try await task.value
    }
}

private final class LockedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        let shouldCancel: Bool = lock.withLock {
            self.task = task
            return cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let current: URLSessionTask? = lock.withLock {
            cancelled = true
            return task
        }
        current?.cancel()
    }
}

private final class CloudDownloadTransferDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let completion: @Sendable (OpResult) -> Void
    private let lock = NSLock()
    private var hasCompleted = false

    init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        completion: @escaping @Sendable (OpResult) -> Void
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        self.completion = completion
    }

    private func finish(_ result: OpResult) {
        let shouldInvoke: Bool = lock.withLock {
            if hasCompleted { return false }
            hasCompleted = true
            return true
        }
        guard shouldInvoke else { return }
        completion(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let ratio = totalBytesExpectedToWrite > 0
            ? min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            : 0
        onProgress(ratio, totalBytesWritten, max(0, totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errSnippet = (try? Data(contentsOf: location)).flatMap { data -> String? in
                let trimmed = String(data: data.prefix(512), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (trimmed?.isEmpty == false) ? trimmed : nil
            }
            if let errSnippet {
                finish(.failure(FileOpError(message: "下载失败：HTTP \(http.statusCode) · \(errSnippet)")))
            } else {
                finish(.failure(FileOpError(message: "下载失败：HTTP \(http.statusCode)")))
            }
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: location, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: location, to: destinationURL)
            }
            let finalSize = (try? fm.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0
            onProgress(1.0, finalSize, finalSize)
            finish(.success(()))
        } catch {
            finish(.failure(FileOpError(message: error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else {
            finish(.success(()))
            return
        }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled {
            finish(.failure(FileOpError(message: "任务已取消")))
        } else {
            finish(.failure(FileOpError(message: error.localizedDescription)))
        }
    }
}

public final class CloudUploadTransferDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let completion: @Sendable (Result<(Data, HTTPURLResponse), FileOpError>) -> Void
    private let lock = NSLock()
    private var accumulatedData = Data()
    private var hasCompleted = false

    public init(
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        completion: @escaping @Sendable (Result<(Data, HTTPURLResponse), FileOpError>) -> Void
    ) {
        self.onProgress = onProgress
        self.completion = completion
    }

    private func finish(_ result: Result<(Data, HTTPURLResponse), FileOpError>) {
        let shouldInvoke: Bool = lock.withLock {
            if hasCompleted { return false }
            hasCompleted = true
            return true
        }
        guard shouldInvoke else { return }
        completion(result)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Google Drive Resumable Upload 分块上传返回 308 Resume Incomplete，禁止 URLSession 自动跟随重定向。
        if response.statusCode == 308 {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let ratio = totalBytesExpectedToSend > 0
            ? min(0.99, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
            : 0
        onProgress(ratio, totalBytesSent, max(0, totalBytesExpectedToSend))
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            accumulatedData.append(data)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled {
                finish(.failure(FileOpError(message: "任务已取消")))
            } else {
                finish(.failure(FileOpError(message: error.localizedDescription)))
            }
            return
        }
        guard let http = task.response as? HTTPURLResponse else {
            finish(.failure(FileOpError(message: "无效的 HTTP 上传响应")))
            return
        }
        let body = lock.withLock { accumulatedData }
        finish(.success((body, http)))
    }
}

// MARK: - 云端凭据安全存储

public protocol CloudSecretStore: Sendable {
    @discardableResult
    func saveSecret(_ value: String, key: String) -> Bool
    func loadSecret(key: String) -> String?
    func deleteSecret(key: String)
}

public struct KeychainCloudSecretStore: CloudSecretStore, Sendable {
    public static let serviceName = "com.gotoo.app.cloud"

    public init() {}

    @discardableResult
    public func saveSecret(_ value: String, key: String) -> Bool {
        let data = Data(value.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: key,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(matchQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess {
            return true
        }
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    public func loadSecret(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func deleteSecret(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public final class InMemoryCloudSecretStore: CloudSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init(initialSecrets: [String: String] = [:]) {
        self.storage = initialSecrets
    }

    @discardableResult
    public func saveSecret(_ value: String, key: String) -> Bool {
        lock.withLock {
            storage[key] = value
        }
        return true
    }

    public func loadSecret(key: String) -> String? {
        lock.withLock {
            storage[key]
        }
    }

    public func deleteSecret(key: String) {
        _ = lock.withLock {
            storage.removeValue(forKey: key)
        }
    }
}

// MARK: - OAuth Token 模型

public struct CloudOAuthToken: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var tokenType: String

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        tokenType: String = "Bearer"
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
    }

    public func isExpiringSoon(within leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(leeway)
    }
}

// MARK: - 重试策略

public struct CloudRetryPolicy: Sendable, Equatable {
    public let maxAttempts: Int
    public let baseDelay: TimeInterval
    public let retryableStatusCodes: Set<Int>

    public init(
        maxAttempts: Int = 3,
        baseDelay: TimeInterval = 0.5,
        retryableStatusCodes: Set<Int> = [429, 500, 502, 503, 504]
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelay = max(0, baseDelay)
        self.retryableStatusCodes = retryableStatusCodes
    }

    public func shouldRetry(statusCode: Int) -> Bool {
        retryableStatusCodes.contains(statusCode)
    }

    public func delay(forAttempt attemptIndex: Int, response: HTTPURLResponse? = nil) -> TimeInterval {
        if let raw = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = TimeInterval(raw), seconds >= 0 {
            return min(seconds, 60)
        }
        guard baseDelay > 0 else { return 0 }
        let exp = baseDelay * pow(2.0, Double(max(0, attemptIndex)))
        let jitter = Double.random(in: 0...(baseDelay * 0.25))
        return min(exp + jitter, 60)
    }

    public func perform(
        _ operation: @Sendable () async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        var lastResult: (Data, HTTPURLResponse)?
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            let (data, response) = try await operation()
            lastResult = (data, response)
            if !shouldRetry(statusCode: response.statusCode) || attempt + 1 >= maxAttempts {
                return (data, response)
            }
            let wait = delay(forAttempt: attempt, response: response)
            if wait > 0 {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        if let lastResult {
            return lastResult
        }
        throw FileOpError(message: "请求未完成")
    }
}

// MARK: - 本地物化缓存管理器

public struct CloudCacheManager: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = cachesBase
                .appendingPathComponent("Gotoo", isDirectory: true)
                .appendingPathComponent("CloudCache", isDirectory: true)
        }
    }

    private func sanitizeComponent(_ raw: String, fallback: String) -> String {
        let replaced = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if replaced.isEmpty || replaced == "." || replaced == ".." {
            return fallback
        }
        return replaced
    }

    public func remoteDirectoryURL(accountID: UUID, remoteID: String) -> URL {
        rootDirectory
            .appendingPathComponent(accountID.uuidString, isDirectory: true)
            .appendingPathComponent(sanitizeComponent(remoteID, fallback: "root"), isDirectory: true)
    }

    public func cachedFileURL(accountID: UUID, remoteID: String, filename: String) -> URL {
        remoteDirectoryURL(accountID: accountID, remoteID: remoteID)
            .appendingPathComponent(sanitizeComponent(filename, fallback: "file"), isDirectory: false)
    }

    public func isMaterialized(accountID: UUID, remoteID: String, filename: String) -> Bool {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    public func cachedSizeOnDisk(accountID: UUID, remoteID: String, filename: String) -> Int64? {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        if let allocated = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize, allocated > 0 {
            return Int64(allocated)
        }
        if let logical = values?.fileSize {
            return Int64(logical)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            return size.int64Value
        }
        return nil
    }

    @discardableResult
    public func storeMaterializedData(
        _ data: Data,
        accountID: UUID,
        remoteID: String,
        filename: String
    ) throws -> URL {
        let url = cachedFileURL(accountID: accountID, remoteID: remoteID, filename: filename)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    public func evict(accountID: UUID, remoteID: String) throws {
        let dir = remoteDirectoryURL(accountID: accountID, remoteID: remoteID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    public func evictAll(accountID: UUID) throws {
        let accountDir = rootDirectory.appendingPathComponent(accountID.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: accountDir.path) {
            try FileManager.default.removeItem(at: accountDir)
        }
    }
}
