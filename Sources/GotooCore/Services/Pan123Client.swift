import CryptoKit
import Foundation
import os

// MARK: - 123云盘客户端（次平台，开放平台 Open API）

public final class Pan123Client: Sendable {

    public static let defaultBaseURL = "https://open-api.123pan.com"
    public static let allowedUploadDomainSuffixes: [String] = [
        ".123pan.com",
        ".123pan.cn",
        ".123684.com",
        ".123952.com",
    ]
    public static let allowedDownloadDomainSuffixes: [String] = [
        ".123pan.com",
        ".123pan.cn",
        ".123684.com",
        ".123952.com",
        ".123865.com",
        ".123912.com",
    ]
    public static let defaultSliceSize: Int64 = 16 * 1024 * 1024
    public static let defaultMaxConcurrentSlices: Int = 3
    public static let maxBatchFileIDCount: Int = 100
    private static let maxPaginationPages = 50
    private static let maxAsyncPollAttempts = 20
    private static let cancelledMessage = "任务已取消"

    public struct Credentials: Codable, Sendable, Equatable {
        public let clientID: String
        public let clientSecret: String

        public init(clientID: String, clientSecret: String) {
            self.clientID = clientID
            self.clientSecret = clientSecret
        }
    }

    public let transport: any CloudHTTPTransport
    public let secretStore: any CloudSecretStore
    public let retryPolicy: CloudRetryPolicy
    public let maxConcurrentSlices: Int
    private let tokenRefreshCoordinator = CloudTokenRefreshCoordinator()
    private let onFileHashForTesting: (@Sendable () -> Void)?
    private let onSliceReadForTesting: (@Sendable (Int) -> Void)?

    public convenience init(
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        retryPolicy: CloudRetryPolicy = CloudRetryPolicy(),
        maxConcurrentSlices: Int = Pan123Client.defaultMaxConcurrentSlices
    ) {
        self.init(
            transport: transport,
            secretStore: secretStore,
            retryPolicy: retryPolicy,
            maxConcurrentSlices: maxConcurrentSlices,
            onFileHashForTesting: nil,
            onSliceReadForTesting: nil
        )
    }

    internal init(
        transport: any CloudHTTPTransport,
        secretStore: any CloudSecretStore,
        retryPolicy: CloudRetryPolicy,
        maxConcurrentSlices: Int = Pan123Client.defaultMaxConcurrentSlices,
        onFileHashForTesting: (@Sendable () -> Void)?,
        onSliceReadForTesting: (@Sendable (Int) -> Void)?
    ) {
        self.transport = transport
        self.secretStore = secretStore
        self.retryPolicy = retryPolicy
        self.maxConcurrentSlices = max(1, maxConcurrentSlices)
        self.onFileHashForTesting = onFileHashForTesting
        self.onSliceReadForTesting = onSliceReadForTesting
    }

    // MARK: - Keychain 凭据存取

    public static func tokenSecretKey(accountID: UUID) -> String {
        "cloud-\(accountID.uuidString)-token"
    }

    public static func credentialsSecretKey(accountID: UUID) -> String {
        "cloud-\(accountID.uuidString)-123pan-creds"
    }

    @discardableResult
    public func saveToken(_ token: CloudOAuthToken, accountID: UUID) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(token),
            let json = String(data: data, encoding: .utf8)
        else {
            return false
        }
        return secretStore.saveSecret(json, key: Self.tokenSecretKey(accountID: accountID))
    }

    public func loadToken(accountID: UUID) -> CloudOAuthToken? {
        guard let json = secretStore.loadSecret(key: Self.tokenSecretKey(accountID: accountID)),
            let data = json.data(using: .utf8)
        else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudOAuthToken.self, from: data)
    }

    public func deleteToken(accountID: UUID) {
        secretStore.deleteSecret(key: Self.tokenSecretKey(accountID: accountID))
    }

    @discardableResult
    public func saveCredentials(clientID: String, clientSecret: String, accountID: UUID) -> Bool {
        let creds = Credentials(
            clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !creds.clientID.isEmpty, !creds.clientSecret.isEmpty,
            let data = try? JSONEncoder().encode(creds),
            let json = String(data: data, encoding: .utf8)
        else {
            return false
        }
        return secretStore.saveSecret(json, key: Self.credentialsSecretKey(accountID: accountID))
    }

    public func loadCredentials(accountID: UUID) -> Credentials? {
        guard let json = secretStore.loadSecret(key: Self.credentialsSecretKey(accountID: accountID)),
            let data = json.data(using: .utf8)
        else {
            return nil
        }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public func deleteCredentials(accountID: UUID) {
        secretStore.deleteSecret(key: Self.credentialsSecretKey(accountID: accountID))
    }

    // MARK: - 认证与刷新

    public func authenticateWithCredentials(
        account: CloudDriveAccount,
        clientID: String,
        clientSecret: String
    ) async throws -> CloudOAuthToken {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, !cleanSecret.isEmpty else {
            throw FileOpError(message: "123云盘 Client ID 和 Client Secret 不能为空")
        }
        let url = try makeAPIURL(account: account, path: "/api/v1/access_token")
        let payload = AccessTokenRequest(clientID: cleanID, clientSecret: cleanSecret)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("open_platform", forHTTPHeaderField: "Platform")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)

        let immutableRequest = request
        let (data, http) = try await retryPolicy.perform {
            try await self.transport.send(immutableRequest)
        }
        let header = try? JSONDecoder().decode(Pan123CodeHeader.self, from: data)
        if let header, header.code != 0 {
            let msg = (header.message?.isEmpty == false) ? header.message! : "123云盘认证失败 (code: \(header.code))"
            throw FileOpError(message: msg)
        }
        guard (200...299).contains(http.statusCode) else {
            throw FileOpError(message: "123云盘认证失败：HTTP \(http.statusCode)")
        }
        let envelope = try JSONDecoder().decode(Pan123Envelope<AccessTokenData>.self, from: data)
        guard envelope.code == 0, let tokenData = envelope.data, !tokenData.accessToken.isEmpty else {
            let msg = (envelope.message?.isEmpty == false) ? envelope.message! : "123云盘未返回有效的 accessToken"
            throw FileOpError(message: msg)
        }

        let token = CloudOAuthToken(
            accessToken: tokenData.accessToken,
            refreshToken: nil,
            expiresAt: Self.parseDate(tokenData.expiredAt),
            tokenType: "Bearer"
        )
        saveCredentials(clientID: cleanID, clientSecret: cleanSecret, accountID: account.id)
        saveToken(token, accountID: account.id)
        return token
    }

    private func refreshTokenSingleFlight(
        account: CloudDriveAccount,
        credentials: Credentials,
        failedAccessToken: String?
    ) async throws -> CloudOAuthToken {
        try await tokenRefreshCoordinator.refresh(
            accountID: account.id,
            failedAccessToken: failedAccessToken,
            currentToken: { self.loadToken(accountID: account.id) },
            isStillValid: { !$0.isExpiringSoon(within: 120) }
        ) {
            try await self.authenticateWithCredentials(
                account: account,
                clientID: credentials.clientID,
                clientSecret: credentials.clientSecret
            )
        }
    }

    private func resolveValidToken(for account: CloudDriveAccount) async throws -> CloudOAuthToken {
        if let token = loadToken(accountID: account.id) {
            if token.isExpiringSoon(within: 120), let creds = loadCredentials(accountID: account.id) {
                return try await refreshTokenSingleFlight(
                    account: account,
                    credentials: creds,
                    failedAccessToken: token.accessToken
                )
            }
            return token
        }
        if let creds = loadCredentials(accountID: account.id) {
            return try await refreshTokenSingleFlight(
                account: account,
                credentials: creds,
                failedAccessToken: nil
            )
        }
        throw FileOpError(message: "未找到 123云盘访问令牌或开发者凭据，请先连接账号")
    }

    private func refreshTokenForUpload(
        account: CloudDriveAccount,
        tokenHolder: UploadTokenHolder,
        failedAccessToken: String
    ) async throws -> CloudOAuthToken? {
        let current = tokenHolder.current
        if current.accessToken != failedAccessToken && !current.isExpiringSoon(within: 120) {
            return current
        }
        guard let creds = loadCredentials(accountID: account.id) else {
            return nil
        }
        let refreshed = try await refreshTokenSingleFlight(
            account: account,
            credentials: creds,
            failedAccessToken: failedAccessToken
        )
        tokenHolder.update(refreshed)
        return refreshed
    }

    // MARK: - 授权请求与信封解析

    private func sendAuthorizedAPI<T: Decodable>(
        account: CloudDriveAccount,
        tokenHolder: UploadTokenHolder? = nil,
        buildRequest: @Sendable (CloudOAuthToken) throws -> URLRequest
    ) async throws -> T {
        var token: CloudOAuthToken
        if let tokenHolder {
            let cached = tokenHolder.current
            if cached.isExpiringSoon(within: 120),
                let refreshed = try await refreshTokenForUpload(
                    account: account,
                    tokenHolder: tokenHolder,
                    failedAccessToken: cached.accessToken
                )
            {
                token = refreshed
            } else {
                token = cached
            }
        } else {
            token = try await resolveValidToken(for: account)
        }
        var refreshedOn401 = false
        var attempt = 0

        while attempt < retryPolicy.maxAttempts {
            try Task.checkCancellation()
            var req = try buildRequest(token)
            req.setValue("open_platform", forHTTPHeaderField: "Platform")
            req.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")

            let (data, http) = try await transport.send(req)

            if http.statusCode == 401 {
                if !refreshedOn401 {
                    if let tokenHolder {
                        if let refreshed = try await refreshTokenForUpload(
                            account: account,
                            tokenHolder: tokenHolder,
                            failedAccessToken: token.accessToken
                        ) {
                            refreshedOn401 = true
                            token = refreshed
                            continue
                        }
                    } else if let creds = loadCredentials(accountID: account.id) {
                        refreshedOn401 = true
                        token = try await refreshTokenSingleFlight(
                            account: account,
                            credentials: creds,
                            failedAccessToken: token.accessToken
                        )
                        continue
                    }
                }
                throw FileOpError(message: "123云盘认证已失效 (HTTP 401)，请重新连接账号")
            }

            if retryPolicy.shouldRetry(statusCode: http.statusCode) {
                if attempt + 1 < retryPolicy.maxAttempts {
                    let wait = retryPolicy.delay(forAttempt: attempt, response: http)
                    if wait > 0 {
                        try await Task.sleep(for: .seconds(wait))
                    }
                    attempt += 1
                    continue
                }
                throw FileOpError(message: "123云盘服务繁忙：HTTP \(http.statusCode)")
            }

            if let header = try? JSONDecoder().decode(Pan123CodeHeader.self, from: data) {
                if header.code == 401 {
                    if !refreshedOn401 {
                        if let tokenHolder {
                            if let refreshed = try await refreshTokenForUpload(
                                account: account,
                                tokenHolder: tokenHolder,
                                failedAccessToken: token.accessToken
                            ) {
                                refreshedOn401 = true
                                token = refreshed
                                continue
                            }
                        } else if let creds = loadCredentials(accountID: account.id) {
                            refreshedOn401 = true
                            token = try await refreshTokenSingleFlight(
                                account: account,
                                credentials: creds,
                                failedAccessToken: token.accessToken
                            )
                            continue
                        }
                    }
                    let msg = (header.message?.isEmpty == false) ? header.message! : "123云盘令牌已过期 (code: 401)"
                    throw FileOpError(message: msg)
                }
                if header.code == 429 {
                    if attempt + 1 < retryPolicy.maxAttempts {
                        let wait = retryPolicy.delay(forAttempt: attempt, response: http)
                        if wait > 0 {
                            try await Task.sleep(for: .seconds(wait))
                        }
                        attempt += 1
                        continue
                    }
                    let msg = (header.message?.isEmpty == false) ? header.message! : "123云盘请求过于频繁 (code: 429)"
                    throw FileOpError(message: msg)
                }
                if header.code != 0 {
                    let msg = (header.message?.isEmpty == false) ? header.message! : "123云盘接口错误 (code: \(header.code))"
                    throw FileOpError(message: msg)
                }
            } else if !(200...299).contains(http.statusCode) {
                throw FileOpError(message: "123云盘请求失败：HTTP \(http.statusCode)")
            }

            let envelope = try JSONDecoder().decode(Pan123Envelope<T>.self, from: data)
            if envelope.code != 0 {
                let msg = (envelope.message?.isEmpty == false) ? envelope.message! : "123云盘接口错误 (code: \(envelope.code))"
                throw FileOpError(message: msg)
            }
            if let decodedData = envelope.data {
                return decodedData
            }
            if let empty = Pan123EmptyData() as? T {
                return empty
            }
            throw FileOpError(message: "123云盘响应缺少 data 字段")
        }

        throw FileOpError(message: "123云盘请求重试次数已耗尽")
    }

    // MARK: - 用户配额

    public func fetchQuota(account: CloudDriveAccount) async throws -> CloudQuotaInfo {
        let url = try makeAPIURL(account: account, path: "/api/v1/user/info")
        let info: UserInfoData = try await sendAuthorizedAPI(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "GET"
            return req
        }
        let used = info.spaceUsed ?? 0
        let total: Int64?
        if info.spacePermanent != nil || info.spaceTemp != nil {
            total = (info.spacePermanent ?? 0) + (info.spaceTemp ?? 0)
        } else {
            total = nil
        }
        return CloudQuotaInfo(
            usedBytes: used,
            totalBytes: total,
            accountEmailOrName: info.nickname,
            updatedAt: Date()
        )
    }

    // MARK: - 目录列表与搜索

    public func listDirectory(
        account: CloudDriveAccount,
        parentID: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let resolvedParentID = parentID.isEmpty ? "0" : parentID
        return try await fetchFileList(
            account: account,
            parentID: resolvedParentID,
            searchData: nil,
            cacheManager: cacheManager
        )
    }

    public func search(
        account: CloudDriveAccount,
        query: String,
        parentID: String = "0",
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await fetchFileList(
            account: account,
            parentID: parentID.isEmpty ? "0" : parentID,
            searchData: trimmed,
            cacheManager: cacheManager
        )
    }

    private func fetchFileList(
        account: CloudDriveAccount,
        parentID: String,
        searchData: String?,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry] {
        var entries: [FileEntry] = []
        var lastFileId: Int64? = nil
        var pagesFetched = 0

        repeat {
            try Task.checkCancellation()
            var queryItems = [
                URLQueryItem(name: "parentFileId", value: parentID),
                URLQueryItem(name: "limit", value: "100"),
            ]
            if let lastFileId {
                queryItems.append(URLQueryItem(name: "lastFileId", value: "\(lastFileId)"))
            }
            if let searchData, !searchData.isEmpty {
                queryItems.append(URLQueryItem(name: "searchData", value: searchData))
            }
            let url = try makeAPIURL(account: account, path: "/api/v2/file/list", queryItems: queryItems)
            let data: FileListData = try await sendAuthorizedAPI(account: account) { _ in
                var req = URLRequest(url: url, timeoutInterval: 25)
                req.httpMethod = "GET"
                return req
            }

            let items = data.fileList ?? []
            for item in items where (item.trashed ?? 0) == 0 {
                entries.append(makeFileEntry(from: item, account: account, cacheManager: cacheManager))
            }

            let nextCursor = data.lastFileId ?? -1
            if nextCursor == -1 || nextCursor == lastFileId {
                break
            }
            lastFileId = nextCursor
            pagesFetched += 1
        } while pagesFetched < Self.maxPaginationPages

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - 新建文件夹

    public func createFolder(
        account: CloudDriveAccount,
        parentID: String,
        name: String
    ) async throws -> FileEntry {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileOpError(message: "文件夹名称不能为空")
        }
        let parentInt = Int64(parentID) ?? 0
        let url = try makeAPIURL(account: account, path: "/upload/v1/file/mkdir")
        let bodyData = try JSONEncoder().encode(MkdirRequest(name: trimmed, parentID: parentInt))
        let res: MkdirData = try await sendAuthorizedAPI(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
        let remoteID = String(res.dirID)
        return FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: account.id, remoteID: remoteID),
            name: trimmed,
            isDirectory: true,
            localizedKind: "文件夹",
            isRemote: true,
            remoteID: remoteID,
            cloudSyncState: .cloudOnly,
            sizeOnDisk: nil
        )
    }

    // MARK: - 上传（MD5 + 预创建 + 秒传 / FileHandle 分片上传 + 完成校验）

    public func uploadFile(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String? = nil,
        duplicate: Int = 1,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> Result<FileEntry, FileOpError> {
        do {
            let (md5Hex, fileSize) = try await runBlockingIOWithCancellation { isCancelled in
                guard FileManager.default.fileExists(atPath: localURL.path) else {
                    throw FileOpError(message: "待上传文件不存在：\(localURL.lastPathComponent)")
                }
                self.onFileHashForTesting?()
                return try Self.computeFileMD5AndSize(at: localURL, isCancelled: isCancelled)
            }
            let resolvedName = filename ?? localURL.lastPathComponent
            let parentInt = Int64(parentFolderID) ?? 0

            let initialToken = try await resolveValidToken(for: account)
            let tokenHolder = UploadTokenHolder(initialToken)

            let createURL = try makeAPIURL(account: account, path: "/upload/v2/file/create")
            let createReqBody = try JSONEncoder().encode(
                CreateFileRequest(
                    parentFileID: parentInt,
                    filename: resolvedName,
                    etag: md5Hex,
                    size: fileSize,
                    duplicate: duplicate
                ))

            let createData: CreateFileData = try await sendAuthorizedAPI(account: account, tokenHolder: tokenHolder) { _ in
                var req = URLRequest(url: createURL, timeoutInterval: 25)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = createReqBody
                return req
            }

            // 秒传命中
            if createData.reuse {
                onProgress(1.0, fileSize, fileSize)
                let idStr = createData.fileID.map(String.init) ?? "0"
                return .success(makeUploadedEntry(account: account, remoteID: idStr, name: resolvedName, size: fileSize, etag: md5Hex))
            }

            // 0 字节文件保护：不触发除零或空分片循环
            if fileSize == 0 {
                var finalID = createData.fileID
                if let preuploadID = createData.preuploadID, !preuploadID.isEmpty {
                    let completeData = try await completeUpload(account: account, preuploadID: preuploadID, tokenHolder: tokenHolder)
                    finalID = completeData.fileID ?? finalID
                }
                onProgress(1.0, 0, 0)
                let idStr = finalID.map(String.init) ?? "0"
                return .success(makeUploadedEntry(account: account, remoteID: idStr, name: resolvedName, size: 0, etag: md5Hex))
            }

            guard let preuploadID = createData.preuploadID, !preuploadID.isEmpty else {
                return .failure(FileOpError(message: "123云盘未返回 preuploadID"))
            }

            let baseURLString = resolvedBaseURLString(for: account)
            let baseURL = try CloudURLValidator.validateBaseURL(baseURLString, purpose: "123云盘 API 地址")
            let allowedHosts: Set<String> = baseURL.host.map { Set([CloudURLValidator.normalizedHost($0)]) } ?? []

            let sliceServerBase =
                createData.servers?.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                ?? baseURLString
            let sliceURL = try makeAbsoluteURL(baseString: sliceServerBase, path: "/upload/v2/file/slice")
            try CloudURLValidator.validate(
                sliceURL,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: Self.allowedUploadDomainSuffixes,
                purpose: "123云盘分片上传地址"
            )
            let sliceSize = max(1, createData.sliceSize ?? Self.defaultSliceSize)
            let totalSlices = Int((fileSize + sliceSize - 1) / sliceSize)
            let workerCount = max(1, min(maxConcurrentSlices, totalSlices))
            let progressAggregator = SliceUploadProgressAggregator(fileSize: fileSize, onProgress: onProgress)

            try await withThrowingTaskGroup(of: Void.self) { group in
                var nextSliceNo = 1

                func enqueueNextSlice() {
                    guard nextSliceNo <= totalSlices else { return }
                    let sliceNo = nextSliceNo
                    nextSliceNo += 1
                    group.addTask {
                        try await self.processAndUploadSlice(
                            sliceNo: sliceNo,
                            sliceSize: sliceSize,
                            fileSize: fileSize,
                            localURL: localURL,
                            preuploadID: preuploadID,
                            account: account,
                            tokenHolder: tokenHolder,
                            sliceURL: sliceURL,
                            allowedHosts: allowedHosts,
                            progressAggregator: progressAggregator,
                            onTaskCreated: onTaskCreated
                        )
                    }
                }

                for _ in 0..<workerCount {
                    enqueueNextSlice()
                }

                do {
                    while try await group.next() != nil {
                        if Task.isCancelled {
                            group.cancelAll()
                            throw FileOpError(message: Self.cancelledMessage)
                        }
                        enqueueNextSlice()
                    }
                } catch {
                    group.cancelAll()
                    throw error
                }
            }

            let completeData = try await completeUpload(account: account, preuploadID: preuploadID, tokenHolder: tokenHolder)
            var resolvedFileID = completeData.fileID

            if (completeData.async == true) && (completeData.completed == false) {
                resolvedFileID = try await pollAsyncUploadResult(account: account, preuploadID: preuploadID, tokenHolder: tokenHolder) ?? resolvedFileID
            }

            onProgress(1.0, fileSize, fileSize)
            let idStr = resolvedFileID.map(String.init) ?? "0"
            return .success(makeUploadedEntry(account: account, remoteID: idStr, name: resolvedName, size: fileSize, etag: md5Hex))
        } catch let err as FileOpError {
            return .failure(err)
        } catch is CancellationError {
            return .failure(FileOpError(message: Self.cancelledMessage))
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    private func processAndUploadSlice(
        sliceNo: Int,
        sliceSize: Int64,
        fileSize: Int64,
        localURL: URL,
        preuploadID: String,
        account: CloudDriveAccount,
        tokenHolder: UploadTokenHolder,
        sliceURL: URL,
        allowedHosts: Set<String>,
        progressAggregator: SliceUploadProgressAggregator,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws {
        if Task.isCancelled {
            throw FileOpError(message: Self.cancelledMessage)
        }
        let offset = Int64(sliceNo - 1) * sliceSize
        let chunkLen = Int(min(sliceSize, fileSize - offset))
        let (boundary, multipartBody, thisChunkTotal) = try await runBlockingIOWithCancellation { isCancelled in
            self.onSliceReadForTesting?(sliceNo)
            let handle = try FileHandle(forReadingFrom: localURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            if isCancelled() {
                throw FileOpError(message: Self.cancelledMessage)
            }
            guard let sliceData = try handle.read(upToCount: chunkLen), !sliceData.isEmpty else {
                throw FileOpError(message: "读取本地分片数据失败")
            }
            if isCancelled() {
                throw FileOpError(message: Self.cancelledMessage)
            }
            let sliceMD5 = Self.md5Hex(sliceData)
            let boundary = "Gotoo123Boundary-\(UUID().uuidString)"
            let multipartBody = Self.buildSliceMultipartBody(
                boundary: boundary,
                preuploadID: preuploadID,
                sliceNo: sliceNo,
                sliceMD5: sliceMD5,
                sliceData: sliceData
            )
            return (boundary, multipartBody, Int64(sliceData.count))
        }

        let sliceRes = try await uploadSliceWithAuthAndRetry(
            account: account,
            tokenHolder: tokenHolder,
            sliceURL: sliceURL,
            allowedHosts: allowedHosts,
            boundary: boundary,
            bodyData: multipartBody,
            onProgress: { ratio, _, _ in
                let clampedRatio = max(0.0, min(1.0, ratio))
                let sliceBytes = Int64(clampedRatio * Double(thisChunkTotal))
                progressAggregator.update(sliceNo: sliceNo, uploadedBytes: sliceBytes, sliceTotalBytes: thisChunkTotal)
            },
            onTaskCreated: onTaskCreated
        )
        if case .failure(let err) = sliceRes {
            throw err
        }
        progressAggregator.update(sliceNo: sliceNo, uploadedBytes: thisChunkTotal, sliceTotalBytes: thisChunkTotal)
    }

    private func uploadSliceWithAuthAndRetry(
        account: CloudDriveAccount,
        tokenHolder: UploadTokenHolder,
        sliceURL: URL,
        allowedHosts: Set<String>,
        boundary: String,
        bodyData: Data,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> OpResult {
        var token = tokenHolder.current
        if token.isExpiringSoon(within: 120),
            let refreshed = try await refreshTokenForUpload(
                account: account,
                tokenHolder: tokenHolder,
                failedAccessToken: token.accessToken
            )
        {
            token = refreshed
        }
        var refreshedOn401 = false
        var attempt = 0

        while attempt < retryPolicy.maxAttempts {
            if Task.isCancelled {
                return .failure(FileOpError(message: Self.cancelledMessage))
            }
            if token.isExpiringSoon(within: 120),
                let refreshed = try await refreshTokenForUpload(
                    account: account,
                    tokenHolder: tokenHolder,
                    failedAccessToken: token.accessToken
                )
            {
                token = refreshed
            }
            var req = URLRequest(url: sliceURL, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.setValue("open_platform", forHTTPHeaderField: "Platform")
            req.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

            let uploadResult = await transport.upload(
                req,
                bodyData: bodyData,
                fromFile: nil,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: Self.allowedUploadDomainSuffixes,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
            switch uploadResult {
            case .failure(let err):
                return .failure(err)
            case .success(let (data, http)):
                if http.statusCode == 401 {
                    if !refreshedOn401,
                        let refreshed = try await refreshTokenForUpload(
                            account: account,
                            tokenHolder: tokenHolder,
                            failedAccessToken: token.accessToken
                        )
                    {
                        refreshedOn401 = true
                        token = refreshed
                        continue
                    }
                    return .failure(FileOpError(message: "123云盘分片上传认证失败 (HTTP 401)"))
                }
                if retryPolicy.shouldRetry(statusCode: http.statusCode) {
                    if attempt + 1 < retryPolicy.maxAttempts {
                        let wait = retryPolicy.delay(forAttempt: attempt, response: http)
                        if wait > 0 {
                            try await Task.sleep(for: .seconds(wait))
                        }
                        attempt += 1
                        continue
                    }
                    return .failure(FileOpError(message: "123云盘分片上传失败：HTTP \(http.statusCode)"))
                }
                if let header = try? JSONDecoder().decode(Pan123CodeHeader.self, from: data) {
                    if header.code == 401 {
                        if !refreshedOn401,
                            let refreshed = try await refreshTokenForUpload(
                                account: account,
                                tokenHolder: tokenHolder,
                                failedAccessToken: token.accessToken
                            )
                        {
                            refreshedOn401 = true
                            token = refreshed
                            continue
                        }
                        return .failure(FileOpError(message: header.message ?? "123云盘分片认证已过期"))
                    }
                    if header.code == 429 {
                        if attempt + 1 < retryPolicy.maxAttempts {
                            let wait = retryPolicy.delay(forAttempt: attempt, response: http)
                            if wait > 0 {
                                try await Task.sleep(for: .seconds(wait))
                            }
                            attempt += 1
                            continue
                        }
                        return .failure(FileOpError(message: header.message ?? "123云盘分片上传限流 (429)"))
                    }
                    if header.code != 0 {
                        let msg = (header.message?.isEmpty == false) ? header.message! : "分片上传错误 (code: \(header.code))"
                        return .failure(FileOpError(message: msg))
                    }
                } else if !(200...299).contains(http.statusCode) {
                    return .failure(FileOpError(message: "123云盘分片上传失败：HTTP \(http.statusCode)"))
                }
                return .success(())
            }
        }
        return .failure(FileOpError(message: "分片上传重试次数已耗尽"))
    }

    private func completeUpload(
        account: CloudDriveAccount,
        preuploadID: String,
        tokenHolder: UploadTokenHolder? = nil
    ) async throws -> UploadCompleteData {
        let url = try makeAPIURL(account: account, path: "/upload/v2/file/upload_complete")
        let bodyData = try JSONEncoder().encode(PreuploadIDRequest(preuploadID: preuploadID))
        return try await sendAuthorizedAPI(account: account, tokenHolder: tokenHolder) { _ in
            var req = URLRequest(url: url, timeoutInterval: 25)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
    }

    private func pollAsyncUploadResult(
        account: CloudDriveAccount,
        preuploadID: String,
        tokenHolder: UploadTokenHolder? = nil
    ) async throws -> Int64? {
        let url = try makeAPIURL(account: account, path: "/upload/v1/file/upload_async_result")
        let bodyData = try JSONEncoder().encode(PreuploadIDRequest(preuploadID: preuploadID))
        for _ in 0..<Self.maxAsyncPollAttempts {
            try Task.checkCancellation()
            let res: UploadAsyncResultData = try await sendAuthorizedAPI(account: account, tokenHolder: tokenHolder) { _ in
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
                return req
            }
            if res.completed {
                return res.fileID
            }
            if retryPolicy.baseDelay > 0 {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        throw FileOpError(message: "123云盘合并分片超时，请稍后刷新目录确认")
    }

    // MARK: - 下载（download_info -> 纯净 CDN 请求，无 Auth/Platform 头）

    public func downloadFile(
        account: CloudDriveAccount,
        fileID: String,
        filename: String,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void = { _, _, _ in },
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void = { _ in }
    ) async -> OpResult {
        do {
            let infoURL = try makeAPIURL(
                account: account,
                path: "/api/v1/file/download_info",
                queryItems: [URLQueryItem(name: "fileId", value: fileID)]
            )
            let info: DownloadInfoData = try await sendAuthorizedAPI(account: account) { _ in
                var req = URLRequest(url: infoURL, timeoutInterval: 20)
                req.httpMethod = "GET"
                return req
            }
            let trimmedDownloadURL = info.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedDownloadURL.isEmpty, let downloadURL = URL(string: trimmedDownloadURL) else {
                return .failure(FileOpError(message: "123云盘返回的下载地址无效"))
            }
            let baseURLString = resolvedBaseURLString(for: account)
            let baseURL = try CloudURLValidator.validateBaseURL(baseURLString, purpose: "123云盘 API 地址")
            let allowedHosts: Set<String> = baseURL.host.map { Set([CloudURLValidator.normalizedHost($0)]) } ?? []
            try CloudURLValidator.validate(
                downloadURL,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: Self.allowedDownloadDomainSuffixes,
                purpose: "123云盘下载地址"
            )
            // CDN 签名直链严禁附带 Authorization 或 Platform 头
            let cleanRequest = URLRequest(url: downloadURL, timeoutInterval: 120)
            return await transport.download(
                cleanRequest,
                to: destination,
                allowedHosts: allowedHosts,
                allowedDomainSuffixes: Self.allowedDownloadDomainSuffixes,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    // MARK: - 重命名 / 移动 / 回收站 / 删除（Int64 ID 序列化）

    public func rename(
        account: CloudDriveAccount,
        fileID: String,
        newName: String
    ) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileOpError(message: "名称不能为空")
        }
        guard let numericID = Int64(fileID) else {
            throw FileOpError(message: "无效的 123云盘文件 ID：\(fileID)")
        }
        let url = try makeAPIURL(account: account, path: "/api/v1/file/name")
        let bodyData = try JSONEncoder().encode(RenameRequest(fileId: numericID, fileName: trimmed))
        let _: Pan123EmptyData = try await sendAuthorizedAPI(account: account) { _ in
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "PUT"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
    }

    public func move(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String
    ) async throws {
        try await move(account: account, fileIDs: [fileID], toParentID: toParentID)
    }

    public func move(
        account: CloudDriveAccount,
        fileIDs: [String],
        toParentID: String
    ) async throws {
        guard !fileIDs.isEmpty else { return }
        let intIDs = try parseInt64IDs(fileIDs)
        let parentInt = Int64(toParentID) ?? 0
        let url = try makeAPIURL(account: account, path: "/api/v1/file/move")
        for chunkStart in stride(from: 0, to: intIDs.count, by: Self.maxBatchFileIDCount) {
            let chunk = Array(intIDs[chunkStart..<min(chunkStart + Self.maxBatchFileIDCount, intIDs.count)])
            let bodyData = try JSONEncoder().encode(MoveRequest(fileIDs: chunk, toParentFileID: parentInt))
            let _: Pan123EmptyData = try await sendAuthorizedAPI(account: account) { _ in
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
                return req
            }
        }
    }

    public func trash(account: CloudDriveAccount, fileID: String) async throws {
        try await trash(account: account, fileIDs: [fileID])
    }

    public func trash(account: CloudDriveAccount, fileIDs: [String]) async throws {
        guard !fileIDs.isEmpty else { return }
        let intIDs = try parseInt64IDs(fileIDs)
        let url = try makeAPIURL(account: account, path: "/api/v1/file/trash")
        for chunkStart in stride(from: 0, to: intIDs.count, by: Self.maxBatchFileIDCount) {
            let chunk = Array(intIDs[chunkStart..<min(chunkStart + Self.maxBatchFileIDCount, intIDs.count)])
            let bodyData = try JSONEncoder().encode(FileIDsRequest(fileIDs: chunk))
            let _: Pan123EmptyData = try await sendAuthorizedAPI(account: account) { _ in
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
                return req
            }
        }
    }

    public func deletePermanently(account: CloudDriveAccount, fileID: String) async throws {
        try await deletePermanently(account: account, fileIDs: [fileID])
    }

    public func deletePermanently(account: CloudDriveAccount, fileIDs: [String]) async throws {
        guard !fileIDs.isEmpty else { return }
        let intIDs = try parseInt64IDs(fileIDs)
        let url = try makeAPIURL(account: account, path: "/api/v1/file/delete")
        for chunkStart in stride(from: 0, to: intIDs.count, by: Self.maxBatchFileIDCount) {
            let chunk = Array(intIDs[chunkStart..<min(chunkStart + Self.maxBatchFileIDCount, intIDs.count)])
            let bodyData = try JSONEncoder().encode(FileIDsRequest(fileIDs: chunk))
            let _: Pan123EmptyData = try await sendAuthorizedAPI(account: account) { _ in
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
                return req
            }
        }
    }

    // MARK: - 内部辅助方法

    private func resolvedBaseURLString(for account: CloudDriveAccount) -> String {
        let trimmed = account.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed! : Self.defaultBaseURL
    }

    private func makeAPIURL(
        account: CloudDriveAccount,
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        try makeAbsoluteURL(baseString: resolvedBaseURLString(for: account), path: path, queryItems: queryItems)
    }

    private func makeAbsoluteURL(
        baseString: String,
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        let trimmedBase = baseString.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try CloudURLValidator.validateBaseURL(trimmedBase, purpose: "123云盘 API 地址")
        guard var comps = URLComponents(string: trimmedBase) else {
            throw FileOpError(message: "无效的 123云盘 API 地址")
        }
        let existingPath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        let subPath = path.hasPrefix("/") ? path : "/\(path)"
        comps.path = existingPath + subPath
        if !queryItems.isEmpty {
            comps.queryItems = queryItems
        }
        guard let url = comps.url else {
            throw FileOpError(message: "无法构造 123云盘请求 URL")
        }
        return try CloudURLValidator.validate(url, purpose: "123云盘 API 地址")
    }

    private func parseInt64IDs(_ ids: [String]) throws -> [Int64] {
        var out: [Int64] = []
        out.reserveCapacity(ids.count)
        for raw in ids {
            guard let val = Int64(raw) else {
                throw FileOpError(message: "无效的 123云盘文件 ID：\(raw)")
            }
            out.append(val)
        }
        return out
    }

    private func makeFileEntry(
        from item: Pan123FileItem,
        account: CloudDriveAccount,
        cacheManager: CloudCacheManager?
    ) -> FileEntry {
        let isDir = item.type == 1
        let remoteID = String(item.fileId)
        let virtualURL = CloudLocationURL.make(provider: .cloud123, accountID: account.id, remoteID: remoteID)
        let syncState: CloudSyncState
        let diskSize: Int64?

        if isDir {
            syncState = .cloudOnly
            diskSize = nil
        } else if let cacheManager,
            cacheManager.isMaterialized(accountID: account.id, remoteID: remoteID, filename: item.filename)
        {
            syncState = .materialized
            diskSize = cacheManager.cachedSizeOnDisk(accountID: account.id, remoteID: remoteID, filename: item.filename) ?? 0
        } else {
            syncState = .cloudOnly
            diskSize = 0
        }

        return FileEntry(
            url: virtualURL,
            name: item.filename,
            isDirectory: isDir,
            fileSize: isDir ? nil : item.size,
            modificationDate: Self.parseDate(item.updateAt),
            creationDate: Self.parseDate(item.createAt),
            localizedKind: isDir ? "文件夹" : nil,
            isRemote: true,
            remoteID: remoteID,
            mimeType: nil,
            cloudSyncState: syncState,
            sizeOnDisk: diskSize,
            remoteMD5Checksum: isDir ? nil : item.etag
        )
    }

    private func makeUploadedEntry(
        account: CloudDriveAccount,
        remoteID: String,
        name: String,
        size: Int64,
        etag: String? = nil
    ) -> FileEntry {
        FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: account.id, remoteID: remoteID),
            name: name,
            isDirectory: false,
            fileSize: size,
            modificationDate: Date(),
            creationDate: Date(),
            isRemote: true,
            remoteID: remoteID,
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0,
            remoteMD5Checksum: etag
        )
    }

    private func runBlockingIOWithCancellation<T: Sendable>(
        _ work: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            if Task.isCancelled {
                cancelFlag.withLock { $0 = true }
                throw FileOpError(message: Self.cancelledMessage)
            }
            return try await BlockingIOExecutor.runThrowing {
                let isCancelled: @Sendable () -> Bool = {
                    cancelFlag.withLock { $0 } || Task.isCancelled
                }
                if isCancelled() {
                    throw FileOpError(message: Self.cancelledMessage)
                }
                return try work(isCancelled)
            }
        } onCancel: {
            cancelFlag.withLock { $0 = true }
        }
    }

    private static func computeFileMD5AndSize(
        at url: URL,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> (String, Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        var totalSize: Int64 = 0
        while true {
            if isCancelled() || Task.isCancelled {
                throw FileOpError(message: Self.cancelledMessage)
            }
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            totalSize += Int64(chunk.count)
        }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, totalSize)
    }

    private static func md5Hex(_ data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    internal static func buildSliceMultipartBody(
        boundary: String,
        preuploadID: String,
        sliceNo: Int,
        sliceMD5: String,
        sliceData: Data
    ) -> Data {
        let header =
            "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"preuploadID\"\r\n\r\n"
            + "\(preuploadID)\r\n"
            + "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"sliceNo\"\r\n\r\n"
            + "\(sliceNo)\r\n"
            + "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"sliceMD5\"\r\n\r\n"
            + "\(sliceMD5)\r\n"
            + "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"slice\"; filename=\"slice\"\r\n"
            + "Content-Type: application/octet-stream\r\n\r\n"
        let footer = "\r\n--\(boundary)--\r\n"
        let headerUTF8 = header.utf8
        let footerUTF8 = footer.utf8
        var body = Data()
        body.reserveCapacity(headerUTF8.count + sliceData.count + footerUTF8.count)
        body.append(contentsOf: headerUTF8)
        body.append(sliceData)
        body.append(contentsOf: footerUTF8)
        return body
    }

    private final class UploadTokenHolder: Sendable {
        private let token: OSAllocatedUnfairLock<CloudOAuthToken>

        init(_ initialToken: CloudOAuthToken) {
            self.token = OSAllocatedUnfairLock(initialState: initialToken)
        }

        var current: CloudOAuthToken {
            token.withLock { $0 }
        }

        func update(_ newToken: CloudOAuthToken) {
            token.withLock { $0 = newToken }
        }
    }

    private final class SliceUploadProgressAggregator: Sendable {
        private struct State: Sendable {
            var perSliceBytes: [Int: Int64] = [:]
            var maxReportedBytes: Int64 = 0
            var hasReported = false
        }

        private let fileSize: Int64
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let onProgress: @Sendable (Double, Int64, Int64) -> Void

        init(fileSize: Int64, onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void) {
            self.fileSize = max(1, fileSize)
            self.onProgress = onProgress
        }

        func update(sliceNo: Int, uploadedBytes: Int64, sliceTotalBytes: Int64) {
            let clampedSliceBytes = max(0, min(sliceTotalBytes, uploadedBytes))
            state.withLock { state in
                state.perSliceBytes[sliceNo] = clampedSliceBytes
                let summed = state.perSliceBytes.values.reduce(Int64(0), +)
                let clampedTotal = min(fileSize, summed)
                if state.hasReported && clampedTotal < state.maxReportedBytes {
                    return
                }
                state.hasReported = true
                state.maxReportedBytes = max(state.maxReportedBytes, clampedTotal)
                let ratio = min(0.99, Double(state.maxReportedBytes) / Double(fileSize))
                onProgress(ratio, state.maxReportedBytes, fileSize)
            }
        }
    }

    // MARK: - 双格式日期解析（ISO-8601 与 yyyy-MM-dd HH:mm:ss）

    private static let posixDateParser = LockedPOSIXDateParser()

    public static func parseDate(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else {
            return nil
        }
        return LockedISO8601DateParser.parse(trimmed) ?? posixDateParser.parse(trimmed)
    }

    private final class LockedPOSIXDateParser: Sendable {
        private let posixDateFormatter = OSAllocatedUnfairLock<DateFormatter>(
            uncheckedState: {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = TimeZone.current
                f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                return f
            }())

        func parse(_ trimmed: String) -> Date? {
            posixDateFormatter.withLockUnchecked {
                $0.date(from: trimmed)
            }
        }
    }
}

// MARK: - 123云盘 JSON 请求与响应模型

private struct Pan123CodeHeader: Decodable {
    let code: Int
    let message: String?
}

private struct Pan123Envelope<T: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: T?
}

private struct Pan123EmptyData: Decodable {
    init() {}
}

private struct AccessTokenRequest: Encodable {
    let clientID: String
    let clientSecret: String
}

private struct AccessTokenData: Decodable {
    let accessToken: String
    let expiredAt: String?
}

private struct UserInfoData: Decodable {
    let nickname: String?
    let spaceUsed: Int64?
    let spacePermanent: Int64?
    let spaceTemp: Int64?
}

private struct FileListData: Decodable {
    let lastFileId: Int64?
    let fileList: [Pan123FileItem]?
}

private struct Pan123FileItem: Decodable {
    let fileId: Int64
    let filename: String
    let type: Int
    let size: Int64?
    let etag: String?
    let trashed: Int?
    let createAt: String?
    let updateAt: String?
}

private struct MkdirRequest: Encodable {
    let name: String
    let parentID: Int64
}

private struct MkdirData: Decodable {
    let dirID: Int64
}

private struct CreateFileRequest: Encodable {
    let parentFileID: Int64
    let filename: String
    let etag: String
    let size: Int64
    let duplicate: Int
}

private struct CreateFileData: Decodable {
    let fileID: Int64?
    let reuse: Bool
    let preuploadID: String?
    let sliceSize: Int64?
    let servers: [String]?

    enum CodingKeys: String, CodingKey {
        case fileID
        case reuse
        case preuploadID
        case sliceSize
        case servers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileID = try c.decodeIfPresent(Int64.self, forKey: .fileID)
        reuse = try c.decodeIfPresent(Bool.self, forKey: .reuse) ?? false
        preuploadID = try c.decodeIfPresent(String.self, forKey: .preuploadID)
        sliceSize = try c.decodeIfPresent(Int64.self, forKey: .sliceSize)
        servers = try c.decodeIfPresent([String].self, forKey: .servers)
    }
}

private struct PreuploadIDRequest: Encodable {
    let preuploadID: String
}

private struct UploadCompleteData: Decodable {
    let completed: Bool?
    let async: Bool?
    let fileID: Int64?
}

private struct UploadAsyncResultData: Decodable {
    let completed: Bool
    let fileID: Int64?

    enum CodingKeys: String, CodingKey {
        case completed
        case fileID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        fileID = try c.decodeIfPresent(Int64.self, forKey: .fileID)
    }
}

private struct DownloadInfoData: Decodable {
    let downloadUrl: String
}

private struct RenameRequest: Encodable {
    let fileId: Int64
    let fileName: String
}

private struct MoveRequest: Encodable {
    let fileIDs: [Int64]
    let toParentFileID: Int64
}

private struct FileIDsRequest: Encodable {
    let fileIDs: [Int64]
}
