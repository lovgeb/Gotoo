import Foundation
import UniformTypeIdentifiers

// MARK: - Microsoft OneDrive (Microsoft Graph Drive API) Client

public final class OneDriveClient: Sendable {
    public static let defaultBaseURL = "https://graph.microsoft.com"
    public static let defaultAuthEndpoint = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
    public static let defaultTokenEndpoint = "https://login.microsoftonline.com/common/oauth2/v2.0/token"
    public static let defaultScope = "Files.ReadWrite.All offline_access User.Read"
    public static let simpleUploadThreshold: Int64 = 4 * 1024 * 1024
    /// Microsoft Graph requires chunk sizes to be a multiple of 320 KiB.
    public static let defaultChunkSize: Int = 10 * 320 * 1024
    public static let allowedDomainSuffixes: [String] = [
        ".microsoft.com",
        ".sharepoint.com",
        ".1drv.com",
        ".live.com",
        ".onedrive.com",
        ".microsoftpersonalcontent.com",
        ".svc.ms",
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
        "onedrive.token.\(accountID.uuidString)"
    }

    private func clientSecretKey(for accountID: UUID) -> String {
        "onedrive.clientSecret.\(accountID.uuidString)"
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
        state: String,
        scope: String = OneDriveClient.defaultScope
    ) throws -> URL {
        guard var comps = URLComponents(string: Self.defaultAuthEndpoint) else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.onedrive.error.invalidAuthEndpoint",
                    defaultValue: "Invalid Microsoft OAuth authorization endpoint"
                )
            )
        }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = comps.url else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.onedrive.error.invalidAuthEndpoint",
                    defaultValue: "Invalid Microsoft OAuth authorization endpoint"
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
        tokenEndpoint: String = OneDriveClient.defaultTokenEndpoint
    ) async throws -> CloudOAuthToken {
        let url = try validatedURL(tokenEndpoint, purpose: "Microsoft OAuth Token Endpoint")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params: [(String, String)] = [
            ("client_id", clientID),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", codeVerifier),
            ("scope", Self.defaultScope),
        ]
        if let secret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            params.append(("client_secret", secret))
        }
        req.httpBody = CloudOAuthHelper.formURLEncodedBody(params)
        let (data, response) = try await transport.send(req)
        guard (200..<300).contains(response.statusCode) else {
            throw parseGraphError(data: data, statusCode: response.statusCode)
        }
        return try decodeTokenResponse(data: data, fallbackRefreshToken: nil)
    }

    public func refreshAccessToken(account: CloudDriveAccount, existingToken: CloudOAuthToken) async throws -> CloudOAuthToken {
        guard let refreshToken = existingToken.refreshToken, !refreshToken.isEmpty else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.onedrive.error.missingRefreshToken",
                    defaultValue: "OneDrive session expired and no refresh token is available. Please sign in again."
                )
            )
        }
        guard let clientID = account.customClientID?.trimmingCharacters(in: .whitespacesAndNewlines), !clientID.isEmpty else {
            throw FileOpError(
                message: GotooL10n.text(
                    "cloud.onedrive.error.missingClientID",
                    defaultValue: "OneDrive Application (Client) ID is required to refresh the access token."
                )
            )
        }
        let endpoint: String
        if let customBase = account.customBaseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !customBase.isEmpty {
            endpoint = "\(customBase)/oauth2/v2.0/token"
        } else {
            endpoint = Self.defaultTokenEndpoint
        }
        let url = try validatedURL(endpoint, purpose: "Microsoft OAuth Token Endpoint")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params: [(String, String)] = [
            ("client_id", clientID),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
            ("scope", Self.defaultScope),
        ]
        if let secret = loadClientSecret(accountID: account.id), !secret.isEmpty {
            params.append(("client_secret", secret))
        }
        req.httpBody = CloudOAuthHelper.formURLEncodedBody(params)
        let (data, response) = try await transport.send(req)
        guard (200..<300).contains(response.statusCode) else {
            throw parseGraphError(data: data, statusCode: response.statusCode)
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
                    "cloud.onedrive.error.notAuthenticated",
                    defaultValue: "OneDrive account is not authenticated. Please sign in or provide an access token."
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
            _ = try validatedURL(cleaned, purpose: "OneDrive Graph API Base URL")
            return cleaned
        }
        return Self.defaultBaseURL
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

    private func sendGraph(
        account: CloudDriveAccount,
        method: String,
        urlString: String,
        jsonBody: [String: Any]? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let url = try validatedURL(urlString, purpose: "OneDrive Graph API")
        var didRefresh = false

        while true {
            let accessToken = try await resolvedAccessToken(account: account, forceRefresh: didRefresh)
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            if let jsonBody {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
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
                throw parseGraphError(data: data, statusCode: response.statusCode)
            }
            return (data, response)
        }
    }

    private func parseGraphError(data: Data, statusCode: Int) -> FileOpError {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = json["error"] as? [String: Any],
                let message = errObj["message"] as? String,
                !message.isEmpty
            {
                return FileOpError(message: "OneDrive API (\(statusCode)): \(message)")
            }
            if let desc = json["error_description"] as? String, !desc.isEmpty {
                return FileOpError(message: "OneDrive API (\(statusCode)): \(desc)")
            }
        }
        return FileOpError(message: "OneDrive API HTTP \(statusCode)")
    }

    private static func isRootFolder(_ folderID: String) -> Bool {
        let trimmed = folderID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "/" || trimmed.lowercased() == "root"
    }

    private static func encodedPathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    // MARK: - Metadata Mapping

    private func makeFileEntry(
        from dict: [String: Any],
        account: CloudDriveAccount,
        cacheManager: CloudCacheManager?
    ) -> FileEntry? {
        guard let itemID = dict["id"] as? String, !itemID.isEmpty,
            let name = dict["name"] as? String, !name.isEmpty
        else {
            return nil
        }
        let isDirectory = (dict["folder"] != nil)
        let fileSize = (dict["size"] as? NSNumber)?.int64Value
        let modDate = parseISO8601Date(dict["lastModifiedDateTime"] as? String)
        let createDate = parseISO8601Date(dict["createdDateTime"] as? String) ?? modDate
        let mimeType = (dict["file"] as? [String: Any])?["mimeType"] as? String
        let virtualURL = CloudLocationURL.make(
            provider: .oneDrive,
            accountID: account.id,
            remoteID: itemID
        )
        let syncState: CloudSyncState
        if isDirectory {
            syncState = .cloudOnly
        } else if let cacheManager, cacheManager.isMaterialized(accountID: account.id, remoteID: itemID, filename: name) {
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
            creationDate: createDate,
            localizedKind: localizedKind,
            tagNames: [],
            isExecutable: false,
            isRemote: true,
            remoteID: itemID,
            mimeType: mimeType,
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
        let base = try apiBaseURL(for: account)
        let (data, _) = try await sendGraph(account: account, method: "GET", urlString: "\(base)/v1.0/me/drive")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let quota = json["quota"] as? [String: Any]
        else {
            return CloudQuotaInfo(usedBytes: 0, totalBytes: nil)
        }
        let used = (quota["used"] as? NSNumber)?.int64Value ?? 0
        let total = (quota["total"] as? NSNumber)?.int64Value
        var accountEmailOrName: String?
        if let owner = json["owner"] as? [String: Any],
            let user = owner["user"] as? [String: Any]
        {
            if let displayName = user["displayName"] as? String, !displayName.isEmpty {
                accountEmailOrName = displayName
            } else if let email = user["email"] as? String, !email.isEmpty {
                accountEmailOrName = email
            }
        }
        return CloudQuotaInfo(usedBytes: used, totalBytes: total, accountEmailOrName: accountEmailOrName)
    }

    public func listDirectory(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let base = try apiBaseURL(for: account)
        var nextURL: String? =
            Self.isRootFolder(folderID)
            ? "\(base)/v1.0/me/drive/root/children"
            : "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(folderID))/children"

        var entries: [FileEntry] = []
        while let urlString = nextURL {
            let (data, _) = try await sendGraph(account: account, method: "GET", urlString: urlString)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                break
            }
            if let items = json["value"] as? [[String: Any]] {
                for item in items {
                    if let entry = makeFileEntry(from: item, account: account, cacheManager: cacheManager) {
                        entries.append(entry)
                    }
                }
            }
            nextURL = json["@odata.nextLink"] as? String
        }
        return entries
    }

    public func search(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager? = nil
    ) async throws -> [FileEntry] {
        let base = try apiBaseURL(for: account)
        let escapedQuery = query.replacingOccurrences(of: "'", with: "''")
        let encoded = Self.encodedPathSegment(escapedQuery)
        let (data, _) = try await sendGraph(
            account: account,
            method: "GET",
            urlString: "\(base)/v1.0/me/drive/root/search(q='\(encoded)')"
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = json["value"] as? [[String: Any]]
        else {
            return []
        }
        return items.compactMap { makeFileEntry(from: $0, account: account, cacheManager: cacheManager) }
    }

    public func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async throws -> FileEntry {
        let base = try apiBaseURL(for: account)
        let urlString =
            Self.isRootFolder(parentFolderID)
            ? "\(base)/v1.0/me/drive/root/children"
            : "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(parentFolderID))/children"
        let (data, _) = try await sendGraph(
            account: account,
            method: "POST",
            urlString: urlString,
            jsonBody: [
                "name": name,
                "folder": [:],
                "@microsoft.graph.conflictBehavior": "fail",
            ]
        )
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entry = makeFileEntry(from: json, account: account, cacheManager: nil)
        {
            return entry
        }
        throw FileOpError(
            message: GotooL10n.text(
                "cloud.onedrive.error.createFolderResponseInvalid",
                defaultValue: "OneDrive returned an invalid folder metadata response"
            )
        )
    }

    public func rename(account: CloudDriveAccount, fileID: String, newName: String) async throws {
        let base = try apiBaseURL(for: account)
        _ = try await sendGraph(
            account: account,
            method: "PATCH",
            urlString: "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(fileID))",
            jsonBody: ["name": newName]
        )
    }

    public func move(account: CloudDriveAccount, fileID: String, toParentID: String) async throws {
        let base = try apiBaseURL(for: account)
        let parentRef: [String: Any] =
            Self.isRootFolder(toParentID)
            ? ["path": "/drive/root:"]
            : ["id": toParentID]
        _ = try await sendGraph(
            account: account,
            method: "PATCH",
            urlString: "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(fileID))",
            jsonBody: ["parentReference": parentRef]
        )
    }

    public func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String?
    ) async throws -> FileEntry {
        let base = try apiBaseURL(for: account)
        var body: [String: Any] = [
            "parentReference": Self.isRootFolder(toParentID) ? ["path": "/drive/root:"] : ["id": toParentID]
        ]
        if let newName, !newName.isEmpty {
            body["name"] = newName
        }
        let (data, _) = try await sendGraph(
            account: account,
            method: "POST",
            urlString: "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(fileID))/copy",
            jsonBody: body
        )
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entry = makeFileEntry(from: json, account: account, cacheManager: nil)
        {
            return entry
        }
        let virtualURL = CloudLocationURL.make(provider: .oneDrive, accountID: account.id, remoteID: fileID)
        return FileEntry(
            url: virtualURL,
            name: newName ?? fileID,
            isDirectory: false,
            isRemote: true,
            remoteID: fileID,
            cloudSyncState: .cloudOnly
        )
    }

    public func trash(account: CloudDriveAccount, fileID: String) async throws {
        let base = try apiBaseURL(for: account)
        _ = try await sendGraph(
            account: account,
            method: "DELETE",
            urlString: "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(fileID))"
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
            let base = try apiBaseURL(for: account)
            let url = try validatedURL(
                "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(fileID))/content",
                purpose: "OneDrive Download"
            )
            let accessToken = try await resolvedAccessToken(account: account)
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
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
            return .failure(FileOpError.from(error, action: "OneDrive download"))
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
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        do {
            if fileSize <= Self.simpleUploadThreshold {
                return try await uploadSimpleFile(
                    account: account,
                    localURL: localURL,
                    parentFolderID: parentFolderID,
                    targetName: targetName,
                    onProgress: onProgress,
                    onTaskCreated: onTaskCreated
                )
            }
            return try await uploadResumableSession(
                account: account,
                localURL: localURL,
                fileSize: fileSize,
                parentFolderID: parentFolderID,
                targetName: targetName,
                onProgress: onProgress,
                onTaskCreated: onTaskCreated
            )
        } catch let err as FileOpError {
            return .failure(err)
        } catch {
            return .failure(FileOpError.from(error, action: "OneDrive upload"))
        }
    }

    private func uploadSimpleFile(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        targetName: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        let base = try apiBaseURL(for: account)
        let encodedName = Self.encodedPathSegment(targetName)
        let urlString =
            Self.isRootFolder(parentFolderID)
            ? "\(base)/v1.0/me/drive/root:/\(encodedName):/content"
            : "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(parentFolderID)):/\(encodedName):/content"
        let url = try validatedURL(urlString, purpose: "OneDrive Upload")
        let accessToken = try await resolvedAccessToken(account: account)
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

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
                return .failure(parseGraphError(data: data, statusCode: response.statusCode))
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let entry = makeFileEntry(from: json, account: account, cacheManager: nil)
            {
                return .success(entry)
            }
            let virtualURL = CloudLocationURL.make(provider: .oneDrive, accountID: account.id, remoteID: targetName)
            return .success(
                FileEntry(
                    url: virtualURL,
                    name: targetName,
                    isDirectory: false,
                    isRemote: true,
                    remoteID: targetName,
                    cloudSyncState: .cloudOnly
                )
            )
        }
    }

    private func uploadResumableSession(
        account: CloudDriveAccount,
        localURL: URL,
        fileSize: Int64,
        parentFolderID: String,
        targetName: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async throws -> Result<FileEntry, FileOpError> {
        let base = try apiBaseURL(for: account)
        let encodedName = Self.encodedPathSegment(targetName)
        let sessionEndpoint =
            Self.isRootFolder(parentFolderID)
            ? "\(base)/v1.0/me/drive/root:/\(encodedName):/createUploadSession"
            : "\(base)/v1.0/me/drive/items/\(Self.encodedPathSegment(parentFolderID)):/\(encodedName):/createUploadSession"
        let (sessionData, _) = try await sendGraph(
            account: account,
            method: "POST",
            urlString: sessionEndpoint,
            jsonBody: [
                "item": [
                    "@microsoft.graph.conflictBehavior": "replace",
                    "name": targetName,
                ]
            ]
        )
        guard let sessionJSON = try? JSONSerialization.jsonObject(with: sessionData) as? [String: Any],
            let uploadURLString = sessionJSON["uploadUrl"] as? String
        else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "cloud.onedrive.error.uploadSessionMissingURL",
                        defaultValue: "OneDrive upload session response did not include an uploadUrl"
                    )
                )
            )
        }
        let uploadURL = try validatedURL(uploadURLString, purpose: "OneDrive Upload Session")
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        var offset: Int64 = 0
        var lastResponseData = Data()
        while offset < fileSize {
            try Task.checkCancellation()
            let chunk = handle.readData(ofLength: Self.defaultChunkSize)
            if chunk.isEmpty { break }
            let endByte = offset + Int64(chunk.count) - 1
            var putReq = URLRequest(url: uploadURL)
            putReq.httpMethod = "PUT"
            putReq.setValue("bytes \(offset)-\(endByte)/\(fileSize)", forHTTPHeaderField: "Content-Range")
            putReq.setValue("\(chunk.count)", forHTTPHeaderField: "Content-Length")
            let chunkRes = await transport.upload(
                putReq,
                bodyData: chunk,
                fromFile: nil,
                onProgress: { _, _, _ in },
                onTaskCreated: onTaskCreated
            )
            switch chunkRes {
            case .failure(let err):
                return .failure(err)
            case .success(let (data, resp)):
                guard (200..<300).contains(resp.statusCode) else {
                    return .failure(parseGraphError(data: data, statusCode: resp.statusCode))
                }
                lastResponseData = data
            }
            offset += Int64(chunk.count)
            onProgress(fileSize > 0 ? Double(offset) / Double(fileSize) : 1.0, offset, fileSize)
        }

        if let json = try? JSONSerialization.jsonObject(with: lastResponseData) as? [String: Any],
            let entry = makeFileEntry(from: json, account: account, cacheManager: nil)
        {
            return .success(entry)
        }
        let virtualURL = CloudLocationURL.make(provider: .oneDrive, accountID: account.id, remoteID: targetName)
        return .success(
            FileEntry(
                url: virtualURL,
                name: targetName,
                isDirectory: false,
                isRemote: true,
                remoteID: targetName,
                cloudSyncState: .cloudOnly
            )
        )
    }
}

extension OneDriveClient: CloudDriveBackend {
    public var provider: CloudProviderKind { .oneDrive }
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
