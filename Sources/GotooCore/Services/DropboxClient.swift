import Foundation
import UniformTypeIdentifiers

// MARK: - Dropbox API v2 Client

public final class DropboxClient: Sendable {
    public static let defaultBaseURL = "https://api.dropboxapi.com"
    public static let defaultContentBaseURL = "https://content.dropboxapi.com"
    public static let defaultAuthEndpoint = "https://www.dropbox.com/oauth2/authorize"
    public static let defaultTokenEndpoint = "https://api.dropboxapi.com/oauth2/token"
    public static let simpleUploadThreshold: Int64 = 150 * 1024 * 1024
    public static let defaultChunkSize: Int = 8 * 1024 * 1024
    public static let allowedDomainSuffixes: [String] = [
        ".dropboxapi.com",
        ".dropbox.com",
        ".dropboxusercontent.com",
    ]

    public let transport: any CloudHTTPTransport
    public let secretStore: any CloudSecretStore
    public let retryPolicy: CloudRetryPolicy
    public let allowLoopbackForTesting: Bool

    public init(
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        retryPolicy: CloudRetryPolicy = CloudRetryPolicy(),
        allowLoopbackForTesting: Bool = false
    ) {
        self.transport = transport
        self.secretStore = secretStore
        self.retryPolicy = retryPolicy
        self.allowLoopbackForTesting = allowLoopbackForTesting
    }

    // MARK: - Secret Storage

    private func tokenKey(for accountID: UUID) -> String {
        "dropbox.token.\(accountID.uuidString)"
    }

    private func clientSecretKey(for accountID: UUID) -> String {
        "dropbox.clientSecret.\(accountID.uuidString)"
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
        return secretStore.saveSecret(json, key: tokenKey(for: accountID))
    }

    public func loadToken(accountID: UUID) -> CloudOAuthToken? {
        guard let json = secretStore.loadSecret(key: tokenKey(for: accountID)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudOAuthToken.self, from: Data(json.utf8))
    }

    public func deleteToken(accountID: UUID) {
        secretStore.deleteSecret(key: tokenKey(for: accountID))
    }

    @discardableResult
    public func saveClientSecret(_ secret: String?, accountID: UUID) -> Bool {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            secretStore.deleteSecret(key: clientSecretKey(for: accountID))
            return true
        }
        return secretStore.saveSecret(trimmed, key: clientSecretKey(for: accountID))
    }

    public func loadClientSecret(accountID: UUID) -> String? {
        guard let str = secretStore.loadSecret(key: clientSecretKey(for: accountID)), !str.isEmpty else {
            return nil
        }
        return str
    }

    public func deleteClientSecret(accountID: UUID) {
        secretStore.deleteSecret(key: clientSecretKey(for: accountID))
    }

    // MARK: - OAuth2 PKCE

    public func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) throws -> URL {
        guard var comps = URLComponents(string: Self.defaultAuthEndpoint) else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.invalidAuthEndpoint",
                    defaultValue: "Invalid Dropbox OAuth authorization endpoint"
                )
            )
        }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "token_access_type", value: "offline"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = comps.url else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.invalidAuthEndpoint",
                    defaultValue: "Invalid Dropbox OAuth authorization endpoint"
                )
            )
        }
        return url
    }

    public func exchangeAuthorizationCode(
        code: String,
        clientID: String,
        clientSecret: String?,
        redirectURI: String,
        codeVerifier: String,
        tokenEndpoint: String = DropboxClient.defaultTokenEndpoint
    ) async throws -> CloudOAuthToken {
        let url = try validatedURL(tokenEndpoint, purpose: "Dropbox OAuth Token Endpoint")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params: [(String, String)] = [
            ("code", code),
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("redirect_uri", redirectURI),
            ("code_verifier", codeVerifier),
        ]
        if let secret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            params.append(("client_secret", secret))
        }
        req.httpBody = CloudOAuthHelper.formURLEncodedBody(params)
        let (data, response) = try await transport.send(req)
        guard (200..<300).contains(response.statusCode) else {
            throw parseAPIError(data: data, statusCode: response.statusCode)
        }
        return try decodeTokenResponse(data: data, fallbackRefreshToken: nil)
    }

    public func refreshAccessToken(account: CloudDriveAccount, existingToken: CloudOAuthToken) async throws -> CloudOAuthToken {
        guard let refreshToken = existingToken.refreshToken, !refreshToken.isEmpty else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.missingRefreshToken",
                    defaultValue: "Dropbox session expired and no refresh token is available. Please sign in again."
                )
            )
        }
        guard let clientID = account.customClientID?.trimmingCharacters(in: .whitespacesAndNewlines), !clientID.isEmpty else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.missingClientID",
                    defaultValue: "Dropbox App Key (Client ID) is required to refresh the access token."
                )
            )
        }
        let endpoint: String
        if let customBase = account.customBaseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !customBase.isEmpty {
            endpoint = "\(customBase)/oauth2/token"
        } else {
            endpoint = Self.defaultTokenEndpoint
        }
        let url = try validatedURL(endpoint, purpose: "Dropbox OAuth Token Endpoint")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID),
        ]
        if let secret = loadClientSecret(accountID: account.id), !secret.isEmpty {
            params.append(("client_secret", secret))
        }
        req.httpBody = CloudOAuthHelper.formURLEncodedBody(params)
        let (data, response) = try await transport.send(req)
        guard (200..<300).contains(response.statusCode) else {
            throw parseAPIError(data: data, statusCode: response.statusCode)
        }
        let updated = try decodeTokenResponse(data: data, fallbackRefreshToken: refreshToken)
        _ = saveToken(updated, accountID: account.id)
        return updated
    }

    private func decodeTokenResponse(data: Data, fallbackRefreshToken: String?) throws -> CloudOAuthToken {
        struct TokenPayload: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: Double?
            let scope: String?
            let tokenType: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case refreshToken = "refresh_token"
                case expiresIn = "expires_in"
                case scope
                case tokenType = "token_type"
            }
        }
        let decoded = try JSONDecoder().decode(TokenPayload.self, from: data)
        let expiresAt = decoded.expiresIn.map { Date().addingTimeInterval($0) }
        return CloudOAuthToken(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken ?? fallbackRefreshToken,
            expiresAt: expiresAt,
            tokenType: decoded.tokenType ?? "Bearer"
        )
    }

    // MARK: - Authorized Request Helpers

    private func resolvedAccessToken(account: CloudDriveAccount, forceRefresh: Bool = false) async throws -> String {
        guard let token = loadToken(accountID: account.id) else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.notAuthenticated",
                    defaultValue: "Dropbox account is not authenticated. Please sign in or provide an access token."
                )
            )
        }
        if forceRefresh || token.isExpiringSoon() {
            if token.refreshToken != nil {
                let refreshed = try await refreshAccessToken(account: account, existingToken: token)
                return refreshed.accessToken
            }
        }
        return token.accessToken
    }

    private func apiBaseURL(for account: CloudDriveAccount) throws -> String {
        if let custom = account.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let cleaned = custom.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            _ = try validatedURL(cleaned, purpose: "Dropbox API Base URL")
            return cleaned
        }
        return Self.defaultBaseURL
    }

    private func contentBaseURL(for account: CloudDriveAccount) throws -> String {
        if let custom = account.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let cleaned = custom.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            _ = try validatedURL(cleaned, purpose: "Dropbox Content Base URL")
            return cleaned
        }
        return Self.defaultContentBaseURL
    }

    private func validatedURL(_ raw: String, purpose: String) throws -> URL {
        guard let url = URL(string: raw) else {
            throw FileOpError(
                message: String(
                    format: GotooL10n.text("cloud.error.invalidURL", defaultValue: "Invalid URL for %@"),
                    purpose
                )
            )
        }
        return try CloudURLValidator.validate(
            url,
            allowLoopbackForTesting: allowLoopbackForTesting,
            purpose: purpose
        )
    }

    private func sendRPC(
        account: CloudDriveAccount,
        path: String,
        body: [String: Any]?
    ) async throws -> Data {
        let base = try apiBaseURL(for: account)
        let url = try validatedURL("\(base)\(path)", purpose: "Dropbox API")
        var didRefresh = false

        while true {
            let accessToken = try await resolvedAccessToken(account: account, forceRefresh: didRefresh)
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let immutableRequest = req
            let (data, response) = try await retryPolicy.perform {
                try await self.transport.send(immutableRequest)
            }
            if response.statusCode == 401, !didRefresh, loadToken(accountID: account.id)?.refreshToken != nil {
                didRefresh = true
                continue
            }
            guard (200..<300).contains(response.statusCode) else {
                throw parseAPIError(data: data, statusCode: response.statusCode)
            }
            return data
        }
    }

    private func parseAPIError(data: Data, statusCode: Int) -> FileOpError {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let summary = json["error_summary"] as? String, !summary.isEmpty {
                return FileOpError(message: "Dropbox API (\(statusCode)): \(summary)")
            }
            if let desc = json["error_description"] as? String, !desc.isEmpty {
                return FileOpError(message: "Dropbox API (\(statusCode)): \(desc)")
            }
        }
        let bodyText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !bodyText.isEmpty {
            return FileOpError(message: "Dropbox API (\(statusCode)): \(String(bodyText.prefix(200)))")
        }
        return FileOpError(message: "Dropbox API HTTP \(statusCode)")
    }

    // MARK: - Path Normalization & Dropbox-API-Arg Encoding

    public static func normalizeDropboxPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" || trimmed.lowercased() == "root" {
            return ""
        }
        if trimmed.hasPrefix("/") {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        let cleaned = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return "/\(cleaned)"
    }

    public static func joinDropboxPath(parent: String, name: String) -> String {
        let normParent = normalizeDropboxPath(parent)
        let cleanName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normParent.isEmpty {
            return "/\(cleanName)"
        }
        return "\(normParent)/\(cleanName)"
    }

    public static func encodeDropboxAPIArg(_ dict: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.dropbox.error.encodeArgFailed",
                    defaultValue: "Failed to encode Dropbox API header argument"
                )
            )
        }
        // Dropbox requires non-ASCII characters in Dropbox-API-Arg header to be \uXXXX escaped
        var result = ""
        result.reserveCapacity(jsonString.count)
        for scalar in jsonString.unicodeScalars {
            if scalar.value >= 0x7F {
                for unit in String(scalar).utf16 {
                    result += String(format: "\\u%04x", unit)
                }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    // MARK: - Metadata Mapping

    private func makeFileEntry(
        from dict: [String: Any],
        account: CloudDriveAccount,
        cacheManager: CloudCacheManager?
    ) -> FileEntry? {
        guard let tag = dict[".tag"] as? String else { return nil }
        guard tag == "file" || tag == "folder" else { return nil }
        guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
        let isDirectory = (tag == "folder")
        let pathDisplay = (dict["path_display"] as? String) ?? (dict["path_lower"] as? String) ?? "/\(name)"
        let remoteID = Self.normalizeDropboxPath(pathDisplay)
        let fileSize = (dict["size"] as? NSNumber)?.int64Value
        let modDate = parseISO8601Date(dict["server_modified"] as? String ?? dict["client_modified"] as? String)
        let virtualURL = CloudLocationURL.make(
            provider: .dropbox,
            accountID: account.id,
            remoteID: remoteID.isEmpty ? "root" : remoteID
        )
        let syncState: CloudSyncState
        if isDirectory {
            syncState = .cloudOnly
        } else if let cacheManager, cacheManager.isMaterialized(accountID: account.id, remoteID: remoteID, filename: name) {
            syncState = .materialized
        } else {
            syncState = .cloudOnly
        }
        let localizedKind: String
        if isDirectory {
            localizedKind = GotooL10n.text("common.folder", defaultValue: "Folder")
        } else {
            let ext = (name as NSString).pathExtension
            localizedKind = UTType(filenameExtension: ext)?.localizedDescription ?? GotooL10n.text("common.file", defaultValue: "File")
        }
        return FileEntry(
            url: virtualURL,
            name: name,
            isDirectory: isDirectory,
            isPackage: false,
            isSymlink: false,
            isHidden: name.hasPrefix("."),
            fileSize: isDirectory ? nil : fileSize,
            modificationDate: modDate,
            creationDate: modDate,
            localizedKind: localizedKind,
            tagNames: [],
            isExecutable: false,
            isRemote: true,
            remoteID: remoteID,
            mimeType: nil,
            cloudSyncState: syncState,
            sizeOnDisk: nil
        )
    }

    private func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = formatter.date(from: raw) { return d }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    // MARK: - API Operations

    public func fetchQuota(account: CloudDriveAccount) async throws -> CloudQuotaInfo {
        let data = try await sendRPC(account: account, path: "/2/users/get_space_usage", body: nil)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CloudQuotaInfo(usedBytes: 0, totalBytes: nil)
        }
        let used = (json["used"] as? NSNumber)?.int64Value ?? 0
        var total: Int64?
        if let allocation = json["allocation"] as? [String: Any] {
            if let allocated = (allocation["allocated"] as? NSNumber)?.int64Value {
                total = allocated
            }
        }
        var accountEmailOrName: String?
        if let accountData = try? await sendRPC(account: account, path: "/2/users/get_current_account", body: nil),
            let accountJSON = try? JSONSerialization.jsonObject(with: accountData) as? [String: Any]
        {
            if let email = accountJSON["email"] as? String, !email.isEmpty {
                accountEmailOrName = email
            } else if let nameObj = accountJSON["name"] as? [String: Any],
                let displayName = nameObj["display_name"] as? String,
                !displayName.isEmpty
            {
                accountEmailOrName = displayName
            }
        }
        return CloudQuotaInfo(usedBytes: used, totalBytes: total, accountEmailOrName: accountEmailOrName)
    }

    public func listDirectory(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let path = Self.normalizeDropboxPath(folderID)
        var entries: [FileEntry] = []
        let firstData = try await sendRPC(
            account: account,
            path: "/2/files/list_folder",
            body: [
                "path": path,
                "recursive": false,
                "include_deleted": false,
            ]
        )
        var json = (try? JSONSerialization.jsonObject(with: firstData) as? [String: Any]) ?? [:]
        while true {
            if let rawEntries = json["entries"] as? [[String: Any]] {
                for item in rawEntries {
                    if let entry = makeFileEntry(from: item, account: account, cacheManager: cacheManager) {
                        entries.append(entry)
                    }
                }
            }
            let hasMore = (json["has_more"] as? Bool) ?? false
            guard hasMore, let cursor = json["cursor"] as? String, !cursor.isEmpty else {
                break
            }
            let nextData = try await sendRPC(
                account: account,
                path: "/2/files/list_folder/continue",
                body: ["cursor": cursor]
            )
            json = (try? JSONSerialization.jsonObject(with: nextData) as? [String: Any]) ?? [:]
        }
        return entries
    }

    public func search(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let data = try await sendRPC(
            account: account,
            path: "/2/files/search_v2",
            body: [
                "query": query,
                "options": [
                    "max_results": 100
                ],
            ]
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let matches = json["matches"] as? [[String: Any]]
        else {
            return []
        }
        var results: [FileEntry] = []
        for match in matches {
            if let metaWrapper = match["metadata"] as? [String: Any],
                let metadata = metaWrapper["metadata"] as? [String: Any],
                let entry = makeFileEntry(from: metadata, account: account, cacheManager: cacheManager)
            {
                results.append(entry)
            }
        }
        return results
    }

    public func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async throws -> FileEntry {
        let targetPath = Self.joinDropboxPath(parent: parentFolderID, name: name)
        let data = try await sendRPC(
            account: account,
            path: "/2/files/create_folder_v2",
            body: [
                "path": targetPath,
                "autorename": false,
            ]
        )
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let metadata = json["metadata"] as? [String: Any]
        {
            var folderDict = metadata
            folderDict[".tag"] = "folder"
            if let entry = makeFileEntry(from: folderDict, account: account, cacheManager: nil) {
                return entry
            }
        }
        let virtualURL = CloudLocationURL.make(provider: .dropbox, accountID: account.id, remoteID: targetPath)
        return FileEntry(
            url: virtualURL,
            name: name,
            isDirectory: true,
            isRemote: true,
            remoteID: targetPath,
            cloudSyncState: .cloudOnly
        )
    }

    public func rename(account: CloudDriveAccount, fileID: String, newName: String) async throws {
        let fromPath = Self.normalizeDropboxPath(fileID)
        let parentPath = (fromPath as NSString).deletingLastPathComponent
        let toPath = Self.joinDropboxPath(parent: parentPath, name: newName)
        _ = try await sendRPC(
            account: account,
            path: "/2/files/move_v2",
            body: [
                "from_path": fromPath,
                "to_path": toPath,
                "autorename": false,
            ]
        )
    }

    public func move(account: CloudDriveAccount, fileID: String, toParentID: String) async throws {
        let fromPath = Self.normalizeDropboxPath(fileID)
        let name = (fromPath as NSString).lastPathComponent
        let toPath = Self.joinDropboxPath(parent: toParentID, name: name)
        _ = try await sendRPC(
            account: account,
            path: "/2/files/move_v2",
            body: [
                "from_path": fromPath,
                "to_path": toPath,
                "autorename": false,
            ]
        )
    }

    public func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String?
    ) async throws -> FileEntry {
        let fromPath = Self.normalizeDropboxPath(fileID)
        let targetName = newName ?? (fromPath as NSString).lastPathComponent
        let toPath = Self.joinDropboxPath(parent: toParentID, name: targetName)
        let data = try await sendRPC(
            account: account,
            path: "/2/files/copy_v2",
            body: [
                "from_path": fromPath,
                "to_path": toPath,
                "autorename": false,
            ]
        )
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let metadata = json["metadata"] as? [String: Any],
            let entry = makeFileEntry(from: metadata, account: account, cacheManager: nil)
        {
            return entry
        }
        let virtualURL = CloudLocationURL.make(provider: .dropbox, accountID: account.id, remoteID: toPath)
        return FileEntry(
            url: virtualURL,
            name: targetName,
            isDirectory: false,
            isRemote: true,
            remoteID: toPath,
            cloudSyncState: .cloudOnly
        )
    }

    public func trash(account: CloudDriveAccount, fileID: String) async throws {
        let path = Self.normalizeDropboxPath(fileID)
        _ = try await sendRPC(
            account: account,
            path: "/2/files/delete_v2",
            body: ["path": path]
        )
    }

    public func deletePermanently(account: CloudDriveAccount, fileID: String) async throws {
        try await trash(account: account, fileID: fileID)
    }

    public func downloadFile(
        account: CloudDriveAccount,
        fileID: String,
        filename: String,
        mimeType: String?,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        _ = filename
        _ = mimeType
        do {
            let contentBase = try contentBaseURL(for: account)
            let url = try validatedURL("\(contentBase)/2/files/download", purpose: "Dropbox Download")
            let accessToken = try await resolvedAccessToken(account: account)
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let path = Self.normalizeDropboxPath(fileID)
            let arg = try Self.encodeDropboxAPIArg(["path": path])
            req.setValue(arg, forHTTPHeaderField: "Dropbox-API-Arg")
            let suffixes = account.customBaseURL == nil ? Self.allowedDomainSuffixes : []
            return await transport.download(
                req,
                to: destination,
                allowedHosts: [],
                allowedDomainSuffixes: suffixes,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "Dropbox download"))
        }
    }

    public func uploadFile(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<FileEntry, FileOpError> {
        let targetName = filename ?? localURL.lastPathComponent
        let targetPath = Self.joinDropboxPath(parent: parentFolderID, name: targetName)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0

        do {
            if fileSize <= Self.simpleUploadThreshold {
                return try await uploadSimpleFile(
                    account: account,
                    localURL: localURL,
                    targetPath: targetPath,
                    targetName: targetName,
                    onProgress: onProgress,
                    onTaskCreated: onTaskCreated
                )
            }
            return try await uploadChunkedFile(
                account: account,
                localURL: localURL,
                fileSize: fileSize,
                targetPath: targetPath,
                targetName: targetName,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "Dropbox upload"))
        }
    }

    private func uploadSimpleFile(
        account: CloudDriveAccount,
        localURL: URL,
        targetPath: String,
        targetName: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        let contentBase = try contentBaseURL(for: account)
        let url = try validatedURL("\(contentBase)/2/files/upload", purpose: "Dropbox Upload")
        let accessToken = try await resolvedAccessToken(account: account)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let arg = try Self.encodeDropboxAPIArg([
            "path": targetPath,
            "mode": "overwrite",
            "autorename": false,
        ])
        req.setValue(arg, forHTTPHeaderField: "Dropbox-API-Arg")

        let res = await transport.upload(
            req,
            bodyData: nil,
            fromFile: localURL,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
        switch res {
        case .failure(let err):
            return .failure(err)
        case .success(let (data, response)):
            guard (200..<300).contains(response.statusCode) else {
                return .failure(parseAPIError(data: data, statusCode: response.statusCode))
            }
            if var json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) {
                json[".tag"] = "file"
                if let entry = makeFileEntry(from: json, account: account, cacheManager: nil) {
                    return .success(entry)
                }
            }
            let virtualURL = CloudLocationURL.make(provider: .dropbox, accountID: account.id, remoteID: targetPath)
            return .success(
                FileEntry(
                    url: virtualURL,
                    name: targetName,
                    isDirectory: false,
                    isRemote: true,
                    remoteID: targetPath,
                    cloudSyncState: .cloudOnly
                )
            )
        }
    }

    private func uploadChunkedFile(
        account: CloudDriveAccount,
        localURL: URL,
        fileSize: Int64,
        targetPath: String,
        targetName: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        let contentBase = try contentBaseURL(for: account)
        let accessToken = try await resolvedAccessToken(account: account)
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        let firstChunk = handle.readData(ofLength: Self.defaultChunkSize)
        let startURL = try validatedURL("\(contentBase)/2/files/upload_session/start", purpose: "Dropbox Upload Session Start")
        var startReq = URLRequest(url: startURL)
        startReq.httpMethod = "POST"
        startReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        startReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        startReq.setValue(try Self.encodeDropboxAPIArg(["close": false]), forHTTPHeaderField: "Dropbox-API-Arg")

        let startRes = await transport.upload(
            startReq,
            bodyData: firstChunk,
            fromFile: nil,
            onProgress: { _, _, _ in },
            onTaskCreated: onTaskCreated
        )
        guard case .success(let (startData, startResp)) = startRes else {
            if case .failure(let err) = startRes { return .failure(err) }
            return .failure(FileOpError(message: "Dropbox upload session start failed"))
        }
        guard (200..<300).contains(startResp.statusCode),
            let startJSON = try? JSONSerialization.jsonObject(with: startData) as? [String: Any],
            let sessionID = startJSON["session_id"] as? String
        else {
            return .failure(parseAPIError(data: startData, statusCode: startResp.statusCode))
        }

        var offset = Int64(firstChunk.count)
        onProgress(fileSize > 0 ? Double(offset) / Double(fileSize) : 0, offset, fileSize)

        let appendURL = try validatedURL("\(contentBase)/2/files/upload_session/append_v2", purpose: "Dropbox Upload Session Append")
        while offset < fileSize {
            try Task.checkCancellation()
            let chunk = handle.readData(ofLength: Self.defaultChunkSize)
            if chunk.isEmpty { break }
            let isLast = (offset + Int64(chunk.count) >= fileSize)
            if isLast {
                let finishURL = try validatedURL("\(contentBase)/2/files/upload_session/finish", purpose: "Dropbox Upload Session Finish")
                var finishReq = URLRequest(url: finishURL)
                finishReq.httpMethod = "POST"
                finishReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
                finishReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                let finishArg = try Self.encodeDropboxAPIArg([
                    "cursor": ["session_id": sessionID, "offset": offset],
                    "commit": ["path": targetPath, "mode": "overwrite", "autorename": false],
                ])
                finishReq.setValue(finishArg, forHTTPHeaderField: "Dropbox-API-Arg")
                let finishRes = await transport.upload(
                    finishReq,
                    bodyData: chunk,
                    fromFile: nil,
                    onProgress: { _, _, _ in },
                    onTaskCreated: onTaskCreated
                )
                switch finishRes {
                case .failure(let err):
                    return .failure(err)
                case .success(let (data, resp)):
                    guard (200..<300).contains(resp.statusCode) else {
                        return .failure(parseAPIError(data: data, statusCode: resp.statusCode))
                    }
                    onProgress(1.0, fileSize, fileSize)
                    if var json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) {
                        json[".tag"] = "file"
                        if let entry = makeFileEntry(from: json, account: account, cacheManager: nil) {
                            return .success(entry)
                        }
                    }
                    let virtualURL = CloudLocationURL.make(provider: .dropbox, accountID: account.id, remoteID: targetPath)
                    return .success(
                        FileEntry(
                            url: virtualURL,
                            name: targetName,
                            isDirectory: false,
                            isRemote: true,
                            remoteID: targetPath,
                            cloudSyncState: .cloudOnly
                        )
                    )
                }
            } else {
                var appendReq = URLRequest(url: appendURL)
                appendReq.httpMethod = "POST"
                appendReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
                appendReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                let appendArg = try Self.encodeDropboxAPIArg([
                    "cursor": ["session_id": sessionID, "offset": offset],
                    "close": false,
                ])
                appendReq.setValue(appendArg, forHTTPHeaderField: "Dropbox-API-Arg")
                let appendRes = await transport.upload(
                    appendReq,
                    bodyData: chunk,
                    fromFile: nil,
                    onProgress: { _, _, _ in },
                    onTaskCreated: onTaskCreated
                )
                switch appendRes {
                case .failure(let err):
                    return .failure(err)
                case .success(let (data, resp)):
                    guard (200..<300).contains(resp.statusCode) else {
                        return .failure(parseAPIError(data: data, statusCode: resp.statusCode))
                    }
                }
                offset += Int64(chunk.count)
                onProgress(fileSize > 0 ? Double(offset) / Double(fileSize) : 0, offset, fileSize)
            }
        }

        let virtualURL = CloudLocationURL.make(provider: .dropbox, accountID: account.id, remoteID: targetPath)
        return .success(
            FileEntry(
                url: virtualURL,
                name: targetName,
                isDirectory: false,
                isRemote: true,
                remoteID: targetPath,
                cloudSyncState: .cloudOnly
            )
        )
    }
}

extension DropboxClient: CloudDriveBackend {
    public var provider: CloudProviderKind { .dropbox }
    public var defaultBaseURL: String { Self.defaultBaseURL }
    public var metadataConcurrencyLimit: Int { 4 }
    public var fileCopyConcurrencyLimit: Int { 4 }

    public func deleteSecrets(accountID: UUID) {
        deleteToken(accountID: accountID)
        deleteClientSecret(accountID: accountID)
    }

    public func searchItems(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry] {
        try await search(account: account, query: query, cacheManager: cacheManager)
    }

    public func renameItem(account: CloudDriveAccount, fileID: String, newName: String) async throws {
        try await rename(account: account, fileID: fileID, newName: newName)
    }

    public func moveItem(account: CloudDriveAccount, fileID: String, toParentID: String) async throws {
        try await move(account: account, fileID: fileID, toParentID: toParentID)
    }

    public func uploadItem(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<FileEntry, FileOpError> {
        await uploadFile(
            account: account,
            localURL: localURL,
            parentFolderID: parentFolderID,
            filename: filename,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }
}
