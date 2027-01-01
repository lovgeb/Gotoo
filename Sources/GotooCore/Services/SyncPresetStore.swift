import Foundation
import os

/// Serializable reference to a sync endpoint without storing any credentials on disk.
/// Remote servers are referenced solely by `serverID`, and passwords are resolved from Keychain at runtime.
public enum SyncEndpointReference: Codable, Equatable, Hashable, Sendable {
    case local(path: String)
    case webdav(serverID: UUID, basePath: String)
    case sftp(serverID: UUID, basePath: String)
    case ftp(serverID: UUID, basePath: String)
    case s3(serverID: UUID, basePath: String)
    case cloud(accountID: UUID, rootFolderID: String, displayName: String)

    public var isRemote: Bool {
        switch self {
        case .local:
            return false
        case .webdav, .sftp, .ftp, .s3, .cloud:
            return true
        }
    }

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
        if let ftp = endpoint as? FTPSyncEndpoint {
            return .ftp(serverID: ftp.config.id, basePath: ftp.basePath)
        }
        if let s3 = endpoint as? S3SyncEndpoint {
            return .s3(serverID: s3.config.id, basePath: s3.basePath)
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

        case .ftp(let serverID, let basePath):
            guard let cfg = servers.first(where: { $0.id == serverID && $0.kind == .ftp }) else {
                return nil
            }
            let pwd = passwordLookup(cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tailscaleStatus)
            return FTPSyncEndpoint(config: cfg, basePath: basePath, password: pwd, tailscaleRoute: route)

        case .s3(let serverID, let basePath):
            guard let cfg = servers.first(where: { $0.id == serverID && $0.kind == .s3 }) else {
                return nil
            }
            let pwd = passwordLookup(cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tailscaleStatus)
            return S3SyncEndpoint(config: cfg, basePath: basePath, password: pwd, tailscaleRoute: route)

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
        let snapshot = SyncEndpointResolutionSnapshot.capture(
            for: [self],
            from: state,
            transientServerResolver: transientServerResolver
        )
        return resolveEndpoint(
            servers: snapshot.servers,
            cloudAccounts: snapshot.cloudAccounts,
            cloudService: snapshot.cloudService,
            tailscaleStatus: snapshot.tailscaleStatus,
            passwordLookup: { KeychainHelper.loadPassword(account: $0) }
        )
    }
}

/// Immutable value snapshot captured on `@MainActor` so Keychain lookups and endpoint construction
/// can execute off the main thread before scanning.
public struct SyncEndpointResolutionSnapshot: Sendable {
    public let servers: [ServerConnectionConfig]
    public let cloudAccounts: [CloudDriveAccount]
    public let cloudService: CloudDriveService
    public let tailscaleStatus: TailscaleStatusSnapshot

    public init(
        servers: [ServerConnectionConfig],
        cloudAccounts: [CloudDriveAccount],
        cloudService: CloudDriveService,
        tailscaleStatus: TailscaleStatusSnapshot
    ) {
        self.servers = servers
        self.cloudAccounts = cloudAccounts
        self.cloudService = cloudService
        self.tailscaleStatus = tailscaleStatus
    }

    @MainActor
    public static func capture(
        for references: [SyncEndpointReference],
        from state: AppState = .shared,
        transientServerResolver: ((UUID) -> ServerConnectionConfig?)? = nil
    ) -> SyncEndpointResolutionSnapshot {
        var servers = state.settings.savedServers
        for reference in references {
            switch reference {
            case .webdav(let serverID, _), .sftp(let serverID, _), .ftp(let serverID, _), .s3(let serverID, _):
                if !servers.contains(where: { $0.id == serverID }),
                    let transient = transientServerResolver?(serverID)
                {
                    servers.append(transient)
                }
            case .local, .cloud:
                break
            }
        }
        return SyncEndpointResolutionSnapshot(
            servers: servers,
            cloudAccounts: state.settings.cloudAccounts,
            cloudService: state.cloudDriveService,
            tailscaleStatus: state.tailscaleStatus
        )
    }
}

/// Schedule configuration for a saved Synclet (runs only while Gotoo is open).
public enum SyncletSchedule: Codable, Equatable, Hashable, Sendable {
    case manual
    case onLaunch
    case interval(minutes: Int)

    public var isAutomatic: Bool {
        switch self {
        case .manual:
            return false
        case .onLaunch, .interval:
            return true
        }
    }

    public var intervalSeconds: TimeInterval? {
        switch self {
        case .interval(let minutes):
            return TimeInterval(max(1, minutes) * 60)
        case .manual, .onLaunch:
            return nil
        }
    }

    public var localizedTitle: String {
        switch self {
        case .manual:
            return GotooL10n.text("synclet.schedule.manual", defaultValue: "Manual")
        case .onLaunch:
            return GotooL10n.text("synclet.schedule.onLaunch", defaultValue: "On App Launch")
        case .interval(let minutes):
            let clamped = max(1, minutes)
            return String(
                format: GotooL10n.text("synclet.schedule.intervalMinutes", defaultValue: "Every %d min"),
                clamped
            )
        }
    }

    public var shortBadgeText: String? {
        switch self {
        case .manual:
            return nil
        case .onLaunch:
            return GotooL10n.text("synclet.schedule.badge.launch", defaultValue: "Launch")
        case .interval(let minutes):
            let clamped = max(1, minutes)
            return String(
                format: GotooL10n.text("synclet.schedule.badge.minutes", defaultValue: "%dm"),
                clamped
            )
        }
    }
}

/// Persisted outcome status for the most recent headless Synclet run.
public enum SyncletRunStatus: String, Codable, Equatable, Hashable, Sendable {
    case idle
    case succeeded
    case noChanges
    case failed
    case blockedRemoteDelete
    case cancelled
    case skipped
}

/// Persisted summary of a Synclet's most recent run.
public struct SyncletRunOutcome: Codable, Equatable, Hashable, Sendable {
    public var status: SyncletRunStatus
    public var timestamp: Date
    public var succeededCount: Int
    public var failedCount: Int
    public var summary: String

    public init(
        status: SyncletRunStatus,
        timestamp: Date = Date(),
        succeededCount: Int = 0,
        failedCount: Int = 0,
        summary: String
    ) {
        self.status = status
        self.timestamp = timestamp
        self.succeededCount = succeededCount
        self.failedCount = failedCount
        self.summary = summary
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
    public var showInSidebar: Bool
    public var schedule: SyncletSchedule
    public var isSchedulePaused: Bool
    public var allowUnattendedRemoteDelete: Bool
    public var lastRunOutcome: SyncletRunOutcome?
    public var updatedAt: Date?

    public var involvesRemoteEndpoint: Bool {
        leftEndpoint.isRemote || rightEndpoint.isRemote
    }

    public var syncOptions: FolderSyncOptions {
        FolderSyncOptions(
            mode: mode,
            includeHidden: includeHidden,
            deleteExtraneous: mode == .twoWay ? false : deleteExtraneous,
            excludePatterns: excludePatterns,
            compareContentByHash: compareContentByHash,
            useGlobalSkipRules: useGlobalSkipRules
        )
    }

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
        createdAt: Date = Date(),
        showInSidebar: Bool = true,
        schedule: SyncletSchedule = .manual,
        isSchedulePaused: Bool = false,
        allowUnattendedRemoteDelete: Bool = false,
        lastRunOutcome: SyncletRunOutcome? = nil,
        updatedAt: Date? = nil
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
        self.showInSidebar = showInSidebar
        self.schedule = schedule
        self.isSchedulePaused = isSchedulePaused
        self.allowUnattendedRemoteDelete = allowUnattendedRemoteDelete
        self.lastRunOutcome = lastRunOutcome
        self.updatedAt = updatedAt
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
        case showInSidebar
        case schedule
        case isSchedulePaused
        case allowUnattendedRemoteDelete
        case lastRunOutcome
        case updatedAt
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
        showInSidebar = try c.decodeIfPresent(Bool.self, forKey: .showInSidebar) ?? true
        schedule = try c.decodeIfPresent(SyncletSchedule.self, forKey: .schedule) ?? .manual
        isSchedulePaused = try c.decodeIfPresent(Bool.self, forKey: .isSchedulePaused) ?? false
        allowUnattendedRemoteDelete = try c.decodeIfPresent(Bool.self, forKey: .allowUnattendedRemoteDelete) ?? false
        lastRunOutcome = try c.decodeIfPresent(SyncletRunOutcome.self, forKey: .lastRunOutcome)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

public enum SyncPresetStore {
    private final class CacheState: Sendable {
        struct Entry: Sendable {
            var presets: [SyncPreset]
            var revision: UInt64
            var hasPendingWrite: Bool
        }

        private struct State: Sendable {
            var entriesByURL: [URL: Entry] = [:]
            var revisionsByURL: [URL: UInt64] = [:]
            var loadObserver: (@Sendable (URL, Bool) -> Void)?
            var writeObserver: (@Sendable (URL, Bool) -> Void)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let diskIOLock = NSLock()

        func withDiskIOLock<T>(_ body: () throws -> T) rethrows -> T {
            diskIOLock.lock()
            defer { diskIOLock.unlock() }
            return try body()
        }

        func cachedPresets(for url: URL) -> [SyncPreset]? {
            let key = url.standardizedFileURL
            return state.withLock { $0.entriesByURL[key]?.presets }
        }

        func cachedEntry(for url: URL) -> Entry? {
            let key = url.standardizedFileURL
            return state.withLock { $0.entriesByURL[key] }
        }

        func dirtyCachedPresets(for url: URL) -> [SyncPreset]? {
            let key = url.standardizedFileURL
            return state.withLock { state in
                guard let entry = state.entriesByURL[key], entry.hasPendingWrite else {
                    return nil
                }
                return entry.presets
            }
        }

        func currentRevision(for url: URL) -> UInt64 {
            let key = url.standardizedFileURL
            return state.withLock { $0.revisionsByURL[key] ?? 0 }
        }

        @discardableResult
        func setCachedPresets(_ presets: [SyncPreset], for url: URL, hasPendingWrite: Bool = false) -> UInt64 {
            let key = url.standardizedFileURL
            return state.withLock { state in
                let nextRevision = (state.revisionsByURL[key] ?? 0) &+ 1
                state.revisionsByURL[key] = nextRevision
                state.entriesByURL[key] = Entry(presets: presets, revision: nextRevision, hasPendingWrite: hasPendingWrite)
                return nextRevision
            }
        }

        func mutateCachedPresets<T>(
            for url: URL,
            markDirty: Bool,
            mutate: (inout [SyncPreset]) -> T?
        ) -> (presets: [SyncPreset], revision: UInt64, value: T, previousEntry: Entry)? {
            let key = url.standardizedFileURL
            return state.withLockUnchecked { state in
                guard let existing = state.entriesByURL[key] else {
                    return nil
                }
                var current = existing.presets
                guard let value = mutate(&current) else {
                    return nil
                }
                let nextRevision = (state.revisionsByURL[key] ?? 0) &+ 1
                state.revisionsByURL[key] = nextRevision
                state.entriesByURL[key] = Entry(presets: current, revision: nextRevision, hasPendingWrite: markDirty)
                return (current, nextRevision, value, existing)
            }
        }

        func clearPendingWriteIfRevisionMatches(_ expectedRevision: UInt64, for url: URL) {
            let key = url.standardizedFileURL
            state.withLock { state in
                guard var existing = state.entriesByURL[key], existing.revision == expectedRevision else {
                    return
                }
                existing.hasPendingWrite = false
                state.entriesByURL[key] = existing
            }
        }

        func commitLoadedPresets(
            _ loaded: [SyncPreset],
            for url: URL,
            ifRevisionMatches expectedRevision: UInt64
        ) -> [SyncPreset] {
            let key = url.standardizedFileURL
            return state.withLock { state in
                if let existing = state.entriesByURL[key], existing.hasPendingWrite {
                    return existing.presets
                }
                let currentRevision = state.revisionsByURL[key] ?? 0
                if currentRevision != expectedRevision, let newer = state.entriesByURL[key]?.presets {
                    return newer
                }
                let nextRevision = currentRevision &+ 1
                state.revisionsByURL[key] = nextRevision
                state.entriesByURL[key] = Entry(presets: loaded, revision: nextRevision, hasPendingWrite: false)
                return loaded
            }
        }

        func rollbackIfRevisionMatches(
            _ expectedRevision: UInt64,
            previousEntry: Entry?,
            for url: URL
        ) {
            let key = url.standardizedFileURL
            state.withLock { state in
                guard state.revisionsByURL[key] == expectedRevision else { return }
                let nextRevision = expectedRevision &+ 1
                state.revisionsByURL[key] = nextRevision
                if let previousEntry {
                    state.entriesByURL[key] = Entry(
                        presets: previousEntry.presets,
                        revision: nextRevision,
                        hasPendingWrite: previousEntry.hasPendingWrite
                    )
                } else {
                    state.entriesByURL.removeValue(forKey: key)
                }
            }
        }

        func clearCache(for url: URL?) {
            state.withLock { state in
                if let url {
                    let key = url.standardizedFileURL
                    state.entriesByURL.removeValue(forKey: key)
                    state.revisionsByURL.removeValue(forKey: key)
                } else {
                    state.entriesByURL.removeAll()
                    state.revisionsByURL.removeAll()
                }
            }
        }

        func setLoadObserver(_ observer: (@Sendable (URL, Bool) -> Void)?) {
            state.withLock { $0.loadObserver = observer }
        }

        func setWriteObserver(_ observer: (@Sendable (URL, Bool) -> Void)?) {
            state.withLock { $0.writeObserver = observer }
        }

        func notifyLoad(url: URL, isMainThread: Bool) {
            let observer = state.withLock { $0.loadObserver }
            observer?(url, isMainThread)
        }

        func notifyWrite(url: URL, isMainThread: Bool) {
            let observer = state.withLock { $0.writeObserver }
            observer?(url, isMainThread)
        }
    }

    private static let cacheState = CacheState()

    public static var defaultFileURL: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("sync-presets.json")
    }

    /// Returns cached presets for `url` without performing disk I/O, or `nil` if not yet loaded.
    public static func cachedPresets(for url: URL = defaultFileURL) -> [SyncPreset]? {
        cacheState.cachedPresets(for: url)
    }

    /// Updates the in-memory preset cache for `url` without performing disk I/O.
    public static func updateCache(_ presets: [SyncPreset], for url: URL = defaultFileURL) {
        _ = cacheState.setCachedPresets(presets, for: url)
    }

    /// Atomically mutates the in-memory preset cache for `url` and returns the updated snapshot and revision.
    /// Returns `nil` when the cache has not been populated yet so callers never overwrite disk with an empty snapshot.
    internal static func mutateCache<T>(
        for url: URL = defaultFileURL,
        mutate: (inout [SyncPreset]) -> T?
    ) -> (presets: [SyncPreset], revision: UInt64, value: T)? {
        guard let result = cacheState.mutateCachedPresets(for: url, markDirty: true, mutate: mutate) else {
            return nil
        }
        return (result.presets, result.revision, result.value)
    }

    internal static func clearCacheForTesting(for url: URL? = nil) {
        cacheState.clearCache(for: url)
    }

    internal static func setLoadObserverForTesting(_ observer: (@Sendable (URL, Bool) -> Void)?) {
        cacheState.setLoadObserver(observer)
    }

    internal static func setWriteObserverForTesting(_ observer: (@Sendable (URL, Bool) -> Void)?) {
        cacheState.setWriteObserver(observer)
    }

    public static func loadAll(from url: URL = defaultFileURL) -> [SyncPreset] {
        cacheState.withDiskIOLock {
            loadAllLocked(from: url)
        }
    }

    private static func loadAllLocked(from url: URL) -> [SyncPreset] {
        if let dirtySnapshot = cacheState.dirtyCachedPresets(for: url) {
            return dirtySnapshot
        }
        let revisionBeforeLoad = cacheState.currentRevision(for: url)
        let decoded = readFromDisk(url: url)
        return cacheState.commitLoadedPresets(decoded, for: url, ifRevisionMatches: revisionBeforeLoad)
    }

    private static func readFromDisk(url: URL) -> [SyncPreset] {
        cacheState.notifyLoad(url: url, isMainThread: Thread.isMainThread)
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SyncPreset].self, from: data)) ?? []
    }

    private static func ensureCachePopulatedLocked(for url: URL) {
        if cacheState.cachedPresets(for: url) == nil {
            _ = loadAllLocked(from: url)
        }
    }

    private static func mutateAndPersist<T>(
        for url: URL,
        mutate: (inout [SyncPreset]) -> T?
    ) throws -> (presets: [SyncPreset], value: T) {
        try cacheState.withDiskIOLock {
            ensureCachePopulatedLocked(for: url)
            guard let mutated = cacheState.mutateCachedPresets(for: url, markDirty: true, mutate: mutate) else {
                throw SyncPresetPersistenceError.cacheUnavailable(url: url)
            }
            do {
                try writeDataToDisk(mutated.presets, to: url)
            } catch {
                cacheState.rollbackIfRevisionMatches(
                    mutated.revision,
                    previousEntry: mutated.previousEntry,
                    for: url
                )
                throw error
            }
            cacheState.clearPendingWriteIfRevisionMatches(mutated.revision, for: url)
            return (mutated.presets, mutated.value)
        }
    }

    @discardableResult
    public static func save(_ preset: SyncPreset, to url: URL = defaultFileURL) -> Bool {
        (try? savePreset(preset, to: url)) != nil
    }

    @discardableResult
    public static func savePreset(_ preset: SyncPreset, to url: URL = defaultFileURL) throws -> [SyncPreset] {
        let trimmedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SyncPresetPersistenceError.emptyPresetName
        }
        var normalized = preset
        normalized.name = trimmedName
        let result = try mutateAndPersist(for: url) { all -> Bool? in
            if let idx = all.firstIndex(where: { $0.id == normalized.id }) {
                normalized.createdAt = all[idx].createdAt
                if normalized.updatedAt == nil || normalized.updatedAt == all[idx].updatedAt {
                    normalized.updatedAt = Date()
                }
                all[idx] = normalized
            } else if let idx = all.firstIndex(where: { $0.name == trimmedName }) {
                normalized.id = all[idx].id
                normalized.createdAt = Date()
                normalized.updatedAt = normalized.updatedAt ?? Date()
                all[idx] = normalized
            } else {
                normalized.updatedAt = normalized.updatedAt ?? Date()
                all.append(normalized)
            }
            return true
        }
        return result.presets
    }

    internal static func saveReturningSnapshot(_ preset: SyncPreset, to url: URL = defaultFileURL) -> [SyncPreset]? {
        try? savePreset(preset, to: url)
    }

    public static func delete(id: UUID, from url: URL = defaultFileURL) {
        _ = try? deletePreset(id: id, from: url)
    }

    @discardableResult
    public static func deletePreset(id: UUID, from url: URL = defaultFileURL) throws -> [SyncPreset] {
        let result = try mutateAndPersist(for: url) { all -> Bool? in
            all.removeAll { $0.id == id }
            return true
        }
        return result.presets
    }

    internal static func deleteReturningSnapshot(id: UUID, from url: URL = defaultFileURL) -> [SyncPreset] {
        if let updated = try? deletePreset(id: id, from: url) {
            return updated
        }
        return cacheState.cachedPresets(for: url) ?? []
    }

    @discardableResult
    internal static func writeAll(
        _ presets: [SyncPreset],
        to url: URL = defaultFileURL,
        expectedRevision: UInt64? = nil
    ) -> Bool {
        cacheState.withDiskIOLock {
            if let expectedRevision {
                guard cacheState.currentRevision(for: url) == expectedRevision else {
                    return true
                }
                do {
                    try writeDataToDisk(presets, to: url)
                    cacheState.clearPendingWriteIfRevisionMatches(expectedRevision, for: url)
                    return true
                } catch {
                    return false
                }
            }
            let previousEntry = cacheState.cachedEntry(for: url)
            let revision = cacheState.setCachedPresets(presets, for: url, hasPendingWrite: true)
            do {
                try writeDataToDisk(presets, to: url)
                cacheState.clearPendingWriteIfRevisionMatches(revision, for: url)
                return true
            } catch {
                cacheState.rollbackIfRevisionMatches(
                    revision,
                    previousEntry: previousEntry,
                    for: url
                )
                return false
            }
        }
    }

    private static func writeDataToDisk(_ presets: [SyncPreset], to url: URL) throws {
        cacheState.notifyWrite(url: url, isMainThread: Thread.isMainThread)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(presets)
            try data.write(to: url, options: .atomic)
        } catch {
            throw SyncPresetPersistenceError.writeFailed(url: url, underlying: error)
        }
    }
}

/// Typed persistence errors thrown when saving or deleting `sync-presets.json`.
public enum SyncPresetPersistenceError: Error, LocalizedError, Sendable {
    case emptyPresetName
    case cacheUnavailable(url: URL)
    case writeFailed(url: URL, underlying: any Error)

    public var underlyingError: (any Error)? {
        switch self {
        case .emptyPresetName, .cacheUnavailable:
            return nil
        case .writeFailed(_, let underlying):
            return underlying
        }
    }

    public var errorDescription: String? {
        switch self {
        case .emptyPresetName:
            return GotooL10n.text(
                "folderSync.preset.error.emptyName",
                defaultValue: "Preset name cannot be empty."
            )
        case .cacheUnavailable:
            return GotooL10n.text(
                "folderSync.preset.error.cacheUnavailable",
                defaultValue: "Sync preset cache is unavailable."
            )
        case .writeFailed(_, let underlying):
            return underlying.localizedDescription
        }
    }
}

/// Serialized background persistence actor for `sync-presets.json`.
/// All methods are synchronous on the actor so reads and atomic writes run off `@MainActor`
/// without reentrancy interleaving.
public actor SyncPresetPersistenceActor {
    public static let shared = SyncPresetPersistenceActor()

    public init() {}

    public func loadAll(from url: URL = SyncPresetStore.defaultFileURL) -> [SyncPreset] {
        SyncPresetStore.loadAll(from: url)
    }

    @discardableResult
    public func writeAll(
        _ presets: [SyncPreset],
        to url: URL = SyncPresetStore.defaultFileURL,
        expectedRevision: UInt64? = nil
    ) -> Bool {
        SyncPresetStore.writeAll(presets, to: url, expectedRevision: expectedRevision)
    }

    @discardableResult
    public func savePreset(_ preset: SyncPreset, to url: URL = SyncPresetStore.defaultFileURL) throws -> [SyncPreset] {
        try SyncPresetStore.savePreset(preset, to: url)
    }

    @discardableResult
    public func deletePreset(id: UUID, from url: URL = SyncPresetStore.defaultFileURL) throws -> [SyncPreset] {
        try SyncPresetStore.deletePreset(id: id, from: url)
    }

    @discardableResult
    public func save(_ preset: SyncPreset, to url: URL = SyncPresetStore.defaultFileURL) -> [SyncPreset]? {
        SyncPresetStore.saveReturningSnapshot(preset, to: url)
    }

    public func delete(id: UUID, from url: URL = SyncPresetStore.defaultFileURL) -> [SyncPreset] {
        SyncPresetStore.deleteReturningSnapshot(id: id, from: url)
    }
}
