import Foundation

/// Unified backend protocol implemented by every cloud storage provider client.
public protocol CloudDriveBackend: Sendable {
    var provider: CloudProviderKind { get }
    var defaultBaseURL: String { get }
    var metadataConcurrencyLimit: Int { get }
    var fileCopyConcurrencyLimit: Int { get }

    func loadToken(accountID: UUID) -> CloudOAuthToken?
    func saveToken(_ token: CloudOAuthToken, accountID: UUID) -> Bool
    func deleteToken(accountID: UUID)
    func deleteSecrets(accountID: UUID)

    func fetchQuota(account: CloudDriveAccount) async throws -> CloudQuotaInfo
    func listDirectory(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry]
    func listDirectoryPages(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager?
    ) -> AsyncThrowingStream<[FileEntry], Error>
    func searchItems(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry]

    func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async throws -> FileEntry
    func renameItem(account: CloudDriveAccount, fileID: String, newName: String) async throws
    func moveItem(account: CloudDriveAccount, fileID: String, toParentID: String) async throws
    func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String?
    ) async throws -> FileEntry
    func trash(account: CloudDriveAccount, fileID: String) async throws
    func deletePermanently(account: CloudDriveAccount, fileID: String) async throws

    func downloadFile(
        account: CloudDriveAccount,
        fileID: String,
        filename: String,
        mimeType: String?,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult

    func uploadItem(
        account: CloudDriveAccount,
        localURL: URL,
        parentFolderID: String,
        filename: String?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<FileEntry, FileOpError>
}

extension CloudDriveBackend {
    public func deleteSecrets(accountID: UUID) {
        deleteToken(accountID: accountID)
    }

    public func listDirectoryPages(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager?
    ) -> AsyncThrowingStream<[FileEntry], Error> {
        AsyncThrowingStream { continuation in
            let producerTask = Task {
                do {
                    try Task.checkCancellation()
                    let items = try await self.listDirectory(
                        account: account,
                        folderID: folderID,
                        cacheManager: cacheManager
                    )
                    try Task.checkCancellation()
                    continuation.yield(items)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                producerTask.cancel()
            }
        }
    }
}

// MARK: - GoogleDriveClient Conformance

extension GoogleDriveClient: CloudDriveBackend {
    public var provider: CloudProviderKind { .googleDrive }
    public var defaultBaseURL: String { Self.defaultBaseURL }
    public var metadataConcurrencyLimit: Int { CloudDriveService.googleBatchConcurrencyLimit }
    public var fileCopyConcurrencyLimit: Int { CloudDriveService.googleBatchConcurrencyLimit }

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
        _ = try await rename(account: account, fileID: fileID, newName: newName)
    }

    public func moveItem(account: CloudDriveAccount, fileID: String, toParentID: String) async throws {
        _ = try await move(account: account, fileID: fileID, toParentID: toParentID, currentParentIDs: nil)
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
            mimeType: nil,
            existingFileID: nil,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }
}

// MARK: - Pan123Client Conformance

extension Pan123Client: CloudDriveBackend {
    public var provider: CloudProviderKind { .cloud123 }
    public var defaultBaseURL: String { Self.defaultBaseURL }
    public var metadataConcurrencyLimit: Int { CloudDriveService.pan123MetadataConcurrencyLimit }
    public var fileCopyConcurrencyLimit: Int { CloudDriveService.pan123StagedCopyConcurrencyLimit }

    public func deleteSecrets(accountID: UUID) {
        deleteToken(accountID: accountID)
        deleteCredentials(accountID: accountID)
    }

    public func listDirectory(
        account: CloudDriveAccount,
        folderID: String,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry] {
        try await listDirectory(account: account, parentID: folderID, cacheManager: cacheManager)
    }

    public func searchItems(
        account: CloudDriveAccount,
        query: String,
        cacheManager: CloudCacheManager?
    ) async throws -> [FileEntry] {
        try await search(account: account, query: query, parentID: "0", cacheManager: cacheManager)
    }

    public func renameItem(account: CloudDriveAccount, fileID: String, newName: String) async throws {
        try await rename(account: account, fileID: fileID, newName: newName)
    }

    public func moveItem(account: CloudDriveAccount, fileID: String, toParentID: String) async throws {
        try await move(account: account, fileID: fileID, toParentID: toParentID)
    }

    public func createFolder(
        account: CloudDriveAccount,
        parentFolderID: String,
        name: String
    ) async throws -> FileEntry {
        try await createFolder(account: account, parentID: parentFolderID, name: name)
    }

    public func copy(
        account: CloudDriveAccount,
        fileID: String,
        toParentID: String,
        newName: String?
    ) async throws -> FileEntry {
        throw FileOpError(
            message: GotooL10n.text(
                "cloud.error.serverCopyUnsupported",
                defaultValue: "Server-side copy is not supported directly by this provider"
            )
        )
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
        await downloadFile(
            account: account,
            fileID: fileID,
            filename: filename,
            to: destination,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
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
            duplicate: 1,
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }
}
