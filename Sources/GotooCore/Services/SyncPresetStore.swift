import Foundation

/// Serializable reference to a sync endpoint without storing any credentials on disk.
/// Remote servers are referenced solely by `serverID`, and passwords are resolved from Keychain at runtime.
public enum SyncEndpointReference: Codable, Equatable, Hashable, Sendable {
    case local(path: String)
    case webdav(serverID: UUID, basePath: String)
    case sftp(serverID: UUID, basePath: String)
    case cloud(accountID: UUID, rootFolderID: String, displayName: String)

    public static func from(endpoint: any SyncEndpoint) -> SyncEndpointReference? {
        if let local = endpoint as? LocalSyncEndpoint {
            return .local(path: local.rootURL.standardizedFileURL.path)
        }
        if let webdav = endpoint as? WebDAVSyncEndpoint {
            return .webdav(serverID: webdav.config.id, basePath: webdav.basePath)
        }
        if let sftp = endpoint as? SFTPSyncEndpoint {
            return .sftp(serverID: sftp.config.id, basePath: sftp.basePath)
        }
        if let cloud = endpoint as? CloudSyncEndpoint {
            return .cloud(
                accountID: cloud.account.id,
                rootFolderID: cloud.rootFolderID,
                displayName: cloud.displayName
            )
        }
        if let localURL = endpoint.localRootURL {
            return .local(path: localURL.standardizedFileURL.path)
        }
        return nil
    }

    public func resolveEndpoint(
        servers: [ServerConnectionConfig],
        cloudAccounts: [CloudDriveAccount],
        cloudService: CloudDriveService,
        tailscaleStatus: TailscaleStatusSnapshot,
        passwordLookup: (String) -> String?
    ) -> (any SyncEndpoint)? {
        switch self {
        case .local(let path):
            return LocalSyncEndpoint(rootURL: URL(fileURLWithPath: path))

        case .webdav(let serverID, let basePath):
            guard let cfg = servers.first(where: { $0.id == serverID && $0.kind == .webdav }) else {
                return nil
            }
            let pwd = passwordLookup(cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tailscaleStatus)
            return WebDAVSyncEndpoint(config: cfg, basePath: basePath, password: pwd, tailscaleRoute: route)

        case .sftp(let serverID, let basePath):
            guard let cfg = servers.first(where: { $0.id == serverID && $0.kind == .sftp }) else {
                return nil
            }
            let pwd = passwordLookup(cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tailscaleStatus)
            return SFTPSyncEndpoint(config: cfg, basePath: basePath, password: pwd, tailscaleRoute: route)

        case .cloud(let accountID, let rootFolderID, let displayName):
            guard let account = cloudAccounts.first(where: { $0.id == accountID && $0.isEnabled }) else {
                return nil
            }
            return CloudSyncEndpoint(
                account: account,
                rootFolderID: rootFolderID.isEmpty ? account.rootFolderID : rootFolderID,
                displayName: displayName.isEmpty ? account.displayName : displayName,
                service: cloudService
            )
        }
    }

    @MainActor
    public func resolveEndpoint(
        using state: AppState = .shared,
        transientServerResolver: ((UUID) -> ServerConnectionConfig?)? = nil
    ) -> (any SyncEndpoint)? {
        var servers = state.settings.savedServers
        switch self {
        case .webdav(let serverID, _), .sftp(let serverID, _):
            if !servers.contains(where: { $0.id == serverID }),
                let transient = transientServerResolver?(serverID)
            {
                servers.append(transient)
            }
        case .local, .cloud:
            break
        }
        return resolveEndpoint(
            servers: servers,
            cloudAccounts: state.settings.cloudAccounts,
            cloudService: state.cloudDriveService,
            tailscaleStatus: state.tailscaleStatus,
            passwordLookup: { KeychainHelper.loadPassword(account: $0) }
        )
    }
}

public struct SyncPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var leftEndpoint: SyncEndpointReference
    public var rightEndpoint: SyncEndpointReference
    public var mode: FolderSyncMode
    public var includeHidden: Bool
    public var deleteExtraneous: Bool
    public var compareContentByHash: Bool
    public var excludePatterns: [String]
    public var useGlobalSkipRules: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        leftEndpoint: SyncEndpointReference,
        rightEndpoint: SyncEndpointReference,
        mode: FolderSyncMode = .updateRight,
        includeHidden: Bool = false,
        deleteExtraneous: Bool = false,
        compareContentByHash: Bool = false,
        excludePatterns: [String] = [".DS_Store", "*.tmp"],
        useGlobalSkipRules: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.leftEndpoint = leftEndpoint
        self.rightEndpoint = rightEndpoint
        self.mode = mode
        self.includeHidden = includeHidden
        self.deleteExtraneous = deleteExtraneous
        self.compareContentByHash = compareContentByHash
        self.excludePatterns = excludePatterns
        self.useGlobalSkipRules = useGlobalSkipRules
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case leftEndpoint
        case rightEndpoint
        case mode
        case includeHidden
        case deleteExtraneous
        case compareContentByHash
        case excludePatterns
        case useGlobalSkipRules
        case createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        leftEndpoint = try c.decode(SyncEndpointReference.self, forKey: .leftEndpoint)
        rightEndpoint = try c.decode(SyncEndpointReference.self, forKey: .rightEndpoint)
        mode = try c.decodeIfPresent(FolderSyncMode.self, forKey: .mode) ?? .updateRight
        includeHidden = try c.decodeIfPresent(Bool.self, forKey: .includeHidden) ?? false
        deleteExtraneous = try c.decodeIfPresent(Bool.self, forKey: .deleteExtraneous) ?? false
        compareContentByHash = try c.decodeIfPresent(Bool.self, forKey: .compareContentByHash) ?? false
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? [".DS_Store", "*.tmp"]
        useGlobalSkipRules = try c.decodeIfPresent(Bool.self, forKey: .useGlobalSkipRules) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public enum SyncPresetStore {
    public static var defaultFileURL: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("sync-presets.json")
    }

    public static func loadAll(from url: URL = defaultFileURL) -> [SyncPreset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SyncPreset].self, from: data)) ?? []
    }

    @discardableResult
    public static func save(_ preset: SyncPreset, to url: URL = defaultFileURL) -> Bool {
        let trimmedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        var normalized = preset
        normalized.name = trimmedName
        var all = loadAll(from: url)
        if let idx = all.firstIndex(where: { $0.name == trimmedName }) {
            normalized.id = all[idx].id
            normalized.createdAt = Date()
            all[idx] = normalized
        } else {
            all.append(normalized)
        }
        return write(all, to: url)
    }

    public static func delete(id: UUID, from url: URL = defaultFileURL) {
        var all = loadAll(from: url)
        all.removeAll { $0.id == id }
        _ = write(all, to: url)
    }

    private static func write(_ presets: [SyncPreset], to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(presets)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
