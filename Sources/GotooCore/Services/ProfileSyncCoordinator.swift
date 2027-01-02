import Foundation
import os

// MARK: - Sync Bundle & Envelope Models

/// Versioned per-item sync envelope carrying modification timestamps and lightweight deletion tombstones.
public struct ProfileSyncEnvelope<Item: Codable & Identifiable & Equatable & Sendable>: Codable, Equatable, Sendable where Item.ID == UUID {
    public var id: UUID
    public var item: Item?
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceID: String?

    public var isDeleted: Bool {
        deletedAt != nil || item == nil
    }

    public var effectiveTimestamp: Date {
        deletedAt ?? updatedAt
    }

    public init(
        id: UUID,
        item: Item?,
        updatedAt: Date,
        deletedAt: Date? = nil,
        deviceID: String? = nil
    ) {
        self.id = id
        self.item = item
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceID = deviceID
    }

    public static func live(_ item: Item, updatedAt: Date, deviceID: String? = nil) -> Self {
        Self(id: item.id, item: item, updatedAt: updatedAt, deletedAt: nil, deviceID: deviceID)
    }

    public static func tombstone(id: UUID, deletedAt: Date, deviceID: String? = nil) -> Self {
        Self(id: id, item: nil, updatedAt: deletedAt, deletedAt: deletedAt, deviceID: deviceID)
    }
}

/// Versioned JSON bundle written into the user's iCloud Drive or local synced folder.
/// Contains only portable profile collections—never passwords, SSH key paths, API tokens, or `allowInsecureTLS = true`.
public struct ProfileSyncBundle: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var deviceID: String
    public var bookmarks: [ProfileSyncEnvelope<SavedBookmark>]
    public var bookmarkCollections: [ProfileSyncEnvelope<BookmarkCollection>]
    public var workspaces: [ProfileSyncEnvelope<SavedWorkspace>]
    public var savedServers: [ProfileSyncEnvelope<ServerConnectionConfig>]
    public var syncPresets: [ProfileSyncEnvelope<SyncPreset>]

    public init(
        schemaVersion: Int = ProfileSyncBundle.currentSchemaVersion,
        updatedAt: Date = Date(),
        deviceID: String = "",
        bookmarks: [ProfileSyncEnvelope<SavedBookmark>] = [],
        bookmarkCollections: [ProfileSyncEnvelope<BookmarkCollection>] = [],
        workspaces: [ProfileSyncEnvelope<SavedWorkspace>] = [],
        savedServers: [ProfileSyncEnvelope<ServerConnectionConfig>] = [],
        syncPresets: [ProfileSyncEnvelope<SyncPreset>] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.deviceID = deviceID
        self.bookmarks = bookmarks
        self.bookmarkCollections = bookmarkCollections
        self.workspaces = workspaces
        self.savedServers = savedServers
        self.syncPresets = syncPresets
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case deviceID
        case bookmarks
        case bookmarkCollections
        case workspaces
        case savedServers
        case syncPresets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        bookmarks = try c.decodeIfPresent([ProfileSyncEnvelope<SavedBookmark>].self, forKey: .bookmarks) ?? []
        bookmarkCollections = try c.decodeIfPresent([ProfileSyncEnvelope<BookmarkCollection>].self, forKey: .bookmarkCollections) ?? []
        workspaces = try c.decodeIfPresent([ProfileSyncEnvelope<SavedWorkspace>].self, forKey: .workspaces) ?? []
        savedServers = try c.decodeIfPresent([ProfileSyncEnvelope<ServerConnectionConfig>].self, forKey: .savedServers) ?? []
        syncPresets = try c.decodeIfPresent([ProfileSyncEnvelope<SyncPreset>].self, forKey: .syncPresets) ?? []
    }
}

/// Snapshot of portable profile collections managed on a Mac.
public struct ProfileSyncSnapshot: Equatable, Sendable {
    public var bookmarks: [SavedBookmark]
    public var bookmarkCollections: [BookmarkCollection]
    public var workspaces: [SavedWorkspace]
    public var savedServers: [ServerConnectionConfig]
    public var syncPresets: [SyncPreset]

    public init(
        bookmarks: [SavedBookmark] = [],
        bookmarkCollections: [BookmarkCollection] = [],
        workspaces: [SavedWorkspace] = [],
        savedServers: [ServerConnectionConfig] = [],
        syncPresets: [SyncPreset] = []
    ) {
        self.bookmarks = bookmarks
        self.bookmarkCollections = bookmarkCollections
        self.workspaces = workspaces
        self.savedServers = savedServers
        self.syncPresets = syncPresets
    }
}

/// Device-local metadata for Cross-Mac Folder Sync, including per-collection deletion tombstones.
public struct ProfileSyncLocalState: Codable, Equatable, Sendable {
    public var deviceID: String
    public var lastSyncedAt: Date?
    public var bookmarkTombstones: [UUID: Date]
    public var bookmarkCollectionTombstones: [UUID: Date]
    public var workspaceTombstones: [UUID: Date]
    public var serverTombstones: [UUID: Date]
    public var syncPresetTombstones: [UUID: Date]

    public init(
        deviceID: String = UUID().uuidString,
        lastSyncedAt: Date? = nil,
        bookmarkTombstones: [UUID: Date] = [:],
        bookmarkCollectionTombstones: [UUID: Date] = [:],
        workspaceTombstones: [UUID: Date] = [:],
        serverTombstones: [UUID: Date] = [:],
        syncPresetTombstones: [UUID: Date] = [:]
    ) {
        self.deviceID = deviceID
        self.lastSyncedAt = lastSyncedAt
        self.bookmarkTombstones = bookmarkTombstones
        self.bookmarkCollectionTombstones = bookmarkCollectionTombstones
        self.workspaceTombstones = workspaceTombstones
        self.serverTombstones = serverTombstones
        self.syncPresetTombstones = syncPresetTombstones
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID
        case lastSyncedAt
        case bookmarkTombstones
        case bookmarkCollectionTombstones
        case workspaceTombstones
        case serverTombstones
        case syncPresetTombstones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? UUID().uuidString
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        bookmarkTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .bookmarkTombstones) ?? [:]
        bookmarkCollectionTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .bookmarkCollectionTombstones) ?? [:]
        workspaceTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .workspaceTombstones) ?? [:]
        serverTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .serverTombstones) ?? [:]
        syncPresetTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .syncPresetTombstones) ?? [:]
    }
}

public enum ProfileSyncStatus: Equatable, Sendable {
    case disabled
    case idle
    case syncing
    case synced(Date)
    case error(String)

    public var localizedDescription: String {
        switch self {
        case .disabled:
            return GotooL10n.text("prefs.locations.profileSync.status.disabled", defaultValue: "Off")
        case .idle:
            return GotooL10n.text("prefs.locations.profileSync.status.idle", defaultValue: "Ready to sync")
        case .syncing:
            return GotooL10n.text("prefs.locations.profileSync.status.syncing", defaultValue: "Syncing…")
        case .synced(let date):
            let formatted = Self.formatTimestamp(date)
            return String(
                format: GotooL10n.text("prefs.locations.profileSync.status.syncedAt", defaultValue: "Last synced: %@"),
                formatted
            )
        case .error(let message):
            return String(
                format: GotooL10n.text("prefs.locations.profileSync.status.error", defaultValue: "Sync failed: %@"),
                message
            )
        }
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

public struct ProfileSyncResult: Equatable, Sendable {
    public let syncedAt: Date
    public let didUpdateLocal: Bool
    public let didWriteBundle: Bool
    public let didRecoverFromCorruption: Bool
    public let corruptionBackupURL: URL?
    public let hadConflictBackup: Bool
    public let conflictBackupURL: URL?
    public let errorDescription: String?

    public var succeeded: Bool {
        errorDescription == nil
    }

    public init(
        syncedAt: Date,
        didUpdateLocal: Bool = false,
        didWriteBundle: Bool = false,
        didRecoverFromCorruption: Bool = false,
        corruptionBackupURL: URL? = nil,
        hadConflictBackup: Bool = false,
        conflictBackupURL: URL? = nil,
        errorDescription: String? = nil
    ) {
        self.syncedAt = syncedAt
        self.didUpdateLocal = didUpdateLocal
        self.didWriteBundle = didWriteBundle
        self.didRecoverFromCorruption = didRecoverFromCorruption
        self.corruptionBackupURL = corruptionBackupURL
        self.hadConflictBackup = hadConflictBackup
        self.conflictBackupURL = conflictBackupURL
        self.errorDescription = errorDescription
    }
}

public struct ProfileSyncMergeOutput: Equatable, Sendable {
    public let mergedSnapshot: ProfileSyncSnapshot
    public let mergedBundle: ProfileSyncBundle
    public let updatedLocalState: ProfileSyncLocalState
    public let hadUnresolvedConflict: Bool
    public let localChanged: Bool
    public let remoteChanged: Bool
}

// MARK: - Deterministic Merge & Sanitization Engine

public enum ProfileSyncMergeEngine {
    public static let tombstoneRetentionInterval: TimeInterval = 90 * 24 * 60 * 60

    public static func sanitizeBookmark(_ bookmark: SavedBookmark) -> SavedBookmark {
        var clean = bookmark
        clean.title = clean.title.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.iconName = clean.iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.iconName.isEmpty {
            clean.iconName = clean.isWebLink ? "globe" : "bookmark.fill"
        }
        clean.tags = clean.tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        clean.collectionIDs = SavedBookmark.deduplicatedCollectionIDs(clean.collectionIDs)
        if clean.isWebLink {
            let candidate = (clean.webURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? clean.webURL : clean.path) ?? ""
            if let url = URL(string: candidate),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https"
            {
                clean.webURL = url.absoluteString
                clean.path = url.absoluteString
            } else {
                clean.webURL = nil
                clean.path = ""
            }
        } else {
            let sanitizedPath = sanitizeLocalPath(clean.path)
            clean.path = sanitizedPath
            clean.webURL = nil
        }
        return clean
    }

    public static func sanitizeServer(
        _ server: ServerConnectionConfig,
        preservingLocalSSHIdentityFile localIdentityFile: String? = nil
    ) -> ServerConnectionConfig {
        var clean = server
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.host = clean.host.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.username = clean.username.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.basePath = clean.basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.basePath.isEmpty {
            clean.basePath = "/"
        }
        clean.allowInsecureTLS = false
        clean.sshIdentityFile = localIdentityFile
        clean.groupPath = ServerConnectionConfig.normalizeGroupPath(clean.groupPath)
        return clean
    }

    public static func sanitizeSyncPreset(
        _ preset: SyncPreset,
        preservingLocalOutcome localOutcome: SyncletRunOutcome? = nil
    ) -> SyncPreset {
        var clean = preset
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.leftEndpoint = sanitizeEndpointReference(clean.leftEndpoint)
        clean.rightEndpoint = sanitizeEndpointReference(clean.rightEndpoint)
        clean.lastRunOutcome = localOutcome
        return clean
    }

    private static func sanitizeEndpointReference(_ ref: SyncEndpointReference) -> SyncEndpointReference {
        switch ref {
        case .local(let path):
            return .local(path: sanitizeLocalPath(path))
        case .webdav(let serverID, let basePath):
            return .webdav(serverID: serverID, basePath: basePath.trimmingCharacters(in: .whitespacesAndNewlines))
        case .sftp(let serverID, let basePath):
            return .sftp(serverID: serverID, basePath: basePath.trimmingCharacters(in: .whitespacesAndNewlines))
        case .ftp(let serverID, let basePath):
            return .ftp(serverID: serverID, basePath: basePath.trimmingCharacters(in: .whitespacesAndNewlines))
        case .s3(let serverID, let basePath):
            return .s3(serverID: serverID, basePath: basePath.trimmingCharacters(in: .whitespacesAndNewlines))
        case .cloud(let accountID, let rootFolderID, let displayName):
            return .cloud(
                accountID: accountID,
                rootFolderID: rootFolderID.trimmingCharacters(in: .whitespacesAndNewlines),
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private static func sanitizeLocalPath(_ rawPath: String) -> String {
        let stripped =
            rawPath
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return "" }
        if stripped.contains("://"), let url = URL(string: stripped), !url.isFileURL {
            return stripped
        }
        return URL(fileURLWithPath: stripped).standardizedFileURL.path
    }

    /// Reuses `SettingsStore.sanitizeImportedSettings` and strips secrets/device-local fields
    /// before applying a synced snapshot locally.
    public static func sanitizeSnapshotForLocalApplication(
        _ snapshot: ProfileSyncSnapshot,
        existingLocal: ProfileSyncSnapshot? = nil
    ) -> ProfileSyncSnapshot {
        var wrapper = UserSettings()
        wrapper.bookmarks = snapshot.bookmarks.map { sanitizeBookmark($0) }
        wrapper.bookmarkCollections = snapshot.bookmarkCollections
        wrapper.workspaces = snapshot.workspaces
        wrapper.savedServers = snapshot.savedServers
        let sanitizedSettings = SettingsStore.sanitizeImportedSettings(wrapper)

        let localIdentityByID: [UUID: String] = Dictionary(
            uniqueKeysWithValues: (existingLocal?.savedServers ?? []).compactMap { server in
                guard let path = server.sshIdentityFile, !path.isEmpty else { return nil }
                return (server.id, path)
            }
        )
        let localOutcomeByID: [UUID: SyncletRunOutcome] = Dictionary(
            uniqueKeysWithValues: (existingLocal?.syncPresets ?? []).compactMap { preset in
                guard let outcome = preset.lastRunOutcome else { return nil }
                return (preset.id, outcome)
            }
        )

        let sanitizedServers = sanitizedSettings.savedServers.map { server in
            sanitizeServer(server, preservingLocalSSHIdentityFile: localIdentityByID[server.id])
        }
        let sanitizedPresets = snapshot.syncPresets.map { preset in
            sanitizeSyncPreset(preset, preservingLocalOutcome: localOutcomeByID[preset.id])
        }

        return ProfileSyncSnapshot(
            bookmarks: sanitizedSettings.bookmarks,
            bookmarkCollections: sanitizedSettings.bookmarkCollections,
            workspaces: sanitizedSettings.workspaces,
            savedServers: sanitizedServers,
            syncPresets: sanitizedPresets
        )
    }

    /// Produces a clean, secret-free snapshot suitable for writing to the shared sync folder.
    public static func sanitizeSnapshotForExport(_ snapshot: ProfileSyncSnapshot) -> ProfileSyncSnapshot {
        sanitizeSnapshotForLocalApplication(snapshot, existingLocal: nil)
    }

    public static func merge(
        local: ProfileSyncSnapshot,
        localState: ProfileSyncLocalState,
        remote: ProfileSyncBundle?,
        now: Date = Date()
    ) -> ProfileSyncMergeOutput {
        let exportLocal = sanitizeSnapshotForExport(local)
        let deviceID = localState.deviceID

        let localBookmarkEnvelopes = buildEnvelopes(
            items: exportLocal.bookmarks,
            tombstones: localState.bookmarkTombstones,
            timestampOf: { $0.updatedAt ?? .distantPast },
            deviceID: deviceID
        )
        let localCollectionEnvelopes = buildEnvelopes(
            items: exportLocal.bookmarkCollections,
            tombstones: localState.bookmarkCollectionTombstones,
            timestampOf: { $0.updatedAt },
            deviceID: deviceID
        )
        let localWorkspaceEnvelopes = buildEnvelopes(
            items: exportLocal.workspaces,
            tombstones: localState.workspaceTombstones,
            timestampOf: { $0.updatedAt },
            deviceID: deviceID
        )
        let localServerEnvelopes = buildEnvelopes(
            items: exportLocal.savedServers,
            tombstones: localState.serverTombstones,
            timestampOf: { $0.updatedAt ?? .distantPast },
            deviceID: deviceID
        )
        let localPresetEnvelopes = buildEnvelopes(
            items: exportLocal.syncPresets,
            tombstones: localState.syncPresetTombstones,
            timestampOf: { $0.updatedAt ?? $0.createdAt },
            deviceID: deviceID
        )

        let remoteBookmarks = (remote?.bookmarks ?? []).map { envelope -> ProfileSyncEnvelope<SavedBookmark> in
            var copy = envelope
            if let item = copy.item {
                copy.item = sanitizeBookmark(item)
            }
            return copy
        }
        let remoteCollections = remote?.bookmarkCollections ?? []
        let remoteWorkspaces = remote?.workspaces ?? []
        let remoteServers = (remote?.savedServers ?? []).map { envelope -> ProfileSyncEnvelope<ServerConnectionConfig> in
            var copy = envelope
            if let item = copy.item {
                copy.item = sanitizeServer(item, preservingLocalSSHIdentityFile: nil)
            }
            return copy
        }
        let remotePresets = (remote?.syncPresets ?? []).map { envelope -> ProfileSyncEnvelope<SyncPreset> in
            var copy = envelope
            if let item = copy.item {
                copy.item = sanitizeSyncPreset(item, preservingLocalOutcome: nil)
            }
            return copy
        }

        let bookmarkMerge = mergeEnvelopes(
            local: localBookmarkEnvelopes,
            remote: remoteBookmarks,
            now: now,
            normalizeForComparison: { item in
                var copy = sanitizeBookmark(item)
                copy.updatedAt = nil
                return copy
            }
        )
        let collectionMerge = mergeEnvelopes(
            local: localCollectionEnvelopes,
            remote: remoteCollections,
            now: now,
            normalizeForComparison: { item in
                var copy = item
                copy.updatedAt = .distantPast
                return copy
            }
        )
        let workspaceMerge = mergeEnvelopes(
            local: localWorkspaceEnvelopes,
            remote: remoteWorkspaces,
            now: now,
            normalizeForComparison: { item in
                var copy = item
                copy.updatedAt = .distantPast
                return copy
            }
        )
        let serverMerge = mergeEnvelopes(
            local: localServerEnvelopes,
            remote: remoteServers,
            now: now,
            normalizeForComparison: { item in
                var copy = sanitizeServer(item, preservingLocalSSHIdentityFile: nil)
                copy.updatedAt = nil
                return copy
            }
        )
        let presetMerge = mergeEnvelopes(
            local: localPresetEnvelopes,
            remote: remotePresets,
            now: now,
            normalizeForComparison: { item in
                var copy = sanitizeSyncPreset(item, preservingLocalOutcome: nil)
                copy.updatedAt = nil
                return copy
            }
        )

        let rawMergedSnapshot = ProfileSyncSnapshot(
            bookmarks: bookmarkMerge.liveItems,
            bookmarkCollections: collectionMerge.liveItems,
            workspaces: workspaceMerge.liveItems,
            savedServers: serverMerge.liveItems,
            syncPresets: presetMerge.liveItems
        )
        let mergedLocalSnapshot = sanitizeSnapshotForLocalApplication(rawMergedSnapshot, existingLocal: local)

        let mergedBundle = ProfileSyncBundle(
            schemaVersion: ProfileSyncBundle.currentSchemaVersion,
            updatedAt: now,
            deviceID: deviceID,
            bookmarks: bookmarkMerge.envelopes,
            bookmarkCollections: collectionMerge.envelopes,
            workspaces: workspaceMerge.envelopes,
            savedServers: serverMerge.envelopes,
            syncPresets: presetMerge.envelopes
        )

        let updatedState = ProfileSyncLocalState(
            deviceID: deviceID,
            lastSyncedAt: now,
            bookmarkTombstones: bookmarkMerge.tombstones,
            bookmarkCollectionTombstones: collectionMerge.tombstones,
            workspaceTombstones: workspaceMerge.tombstones,
            serverTombstones: serverMerge.tombstones,
            syncPresetTombstones: presetMerge.tombstones
        )

        let hadConflict =
            bookmarkMerge.hadConflict
            || collectionMerge.hadConflict
            || workspaceMerge.hadConflict
            || serverMerge.hadConflict
            || presetMerge.hadConflict

        let localChanged = mergedLocalSnapshot != local
        let remoteChanged: Bool
        if let remote {
            remoteChanged =
                remote.bookmarks != mergedBundle.bookmarks
                || remote.bookmarkCollections != mergedBundle.bookmarkCollections
                || remote.workspaces != mergedBundle.workspaces
                || remote.savedServers != mergedBundle.savedServers
                || remote.syncPresets != mergedBundle.syncPresets
        } else {
            remoteChanged = true
        }

        return ProfileSyncMergeOutput(
            mergedSnapshot: mergedLocalSnapshot,
            mergedBundle: mergedBundle,
            updatedLocalState: updatedState,
            hadUnresolvedConflict: hadConflict,
            localChanged: localChanged,
            remoteChanged: remoteChanged
        )
    }

    private struct CollectionMergeResult<Item: Codable & Identifiable & Equatable & Sendable> where Item.ID == UUID {
        let envelopes: [ProfileSyncEnvelope<Item>]
        let liveItems: [Item]
        let tombstones: [UUID: Date]
        let hadConflict: Bool
    }

    private static func buildEnvelopes<Item: Codable & Identifiable & Equatable & Sendable>(
        items: [Item],
        tombstones: [UUID: Date],
        timestampOf: (Item) -> Date,
        deviceID: String
    ) -> [ProfileSyncEnvelope<Item>] where Item.ID == UUID {
        var byID: [UUID: ProfileSyncEnvelope<Item>] = [:]
        var orderedIDs: [UUID] = []

        for item in items {
            let ts = timestampOf(item)
            if byID[item.id] == nil {
                orderedIDs.append(item.id)
            }
            byID[item.id] = ProfileSyncEnvelope.live(item, updatedAt: ts, deviceID: deviceID)
        }
        for (id, deletedAt) in tombstones {
            if let existing = byID[id] {
                if deletedAt > existing.effectiveTimestamp {
                    byID[id] = ProfileSyncEnvelope.tombstone(id: id, deletedAt: deletedAt, deviceID: deviceID)
                }
            } else {
                orderedIDs.append(id)
                byID[id] = ProfileSyncEnvelope.tombstone(id: id, deletedAt: deletedAt, deviceID: deviceID)
            }
        }
        return orderedIDs.compactMap { byID[$0] }
    }

    private static func mergeEnvelopes<Item: Codable & Identifiable & Equatable & Sendable>(
        local: [ProfileSyncEnvelope<Item>],
        remote: [ProfileSyncEnvelope<Item>],
        now: Date,
        normalizeForComparison: (Item) -> Item
    ) -> CollectionMergeResult<Item> where Item.ID == UUID {
        let localByID = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
        let remoteByID = Dictionary(uniqueKeysWithValues: remote.map { ($0.id, $0) })

        var orderedIDs: [UUID] = []
        var seen: Set<UUID> = []
        for env in local where seen.insert(env.id).inserted {
            orderedIDs.append(env.id)
        }
        for env in remote where seen.insert(env.id).inserted {
            orderedIDs.append(env.id)
        }

        let pruneCutoff = now.addingTimeInterval(-tombstoneRetentionInterval)
        var mergedEnvelopes: [ProfileSyncEnvelope<Item>] = []
        var liveItems: [Item] = []
        var tombstones: [UUID: Date] = [:]
        var hadConflict = false

        for id in orderedIDs {
            let winner: ProfileSyncEnvelope<Item>
            switch (localByID[id], remoteByID[id]) {
            case (let localEnv?, nil):
                winner = localEnv
            case (nil, let remoteEnv?):
                winner = remoteEnv
            case (let localEnv?, let remoteEnv?):
                let resolution = resolvePair(
                    local: localEnv,
                    remote: remoteEnv,
                    normalizeForComparison: normalizeForComparison
                )
                winner = resolution.winner
                if resolution.hadConflict {
                    hadConflict = true
                }
            case (nil, nil):
                continue
            }

            if winner.isDeleted {
                let deletedAt = winner.effectiveTimestamp
                if deletedAt >= pruneCutoff {
                    let cleanTombstone = ProfileSyncEnvelope<Item>.tombstone(
                        id: id,
                        deletedAt: deletedAt,
                        deviceID: winner.deviceID
                    )
                    mergedEnvelopes.append(cleanTombstone)
                    tombstones[id] = deletedAt
                }
            } else if let item = winner.item {
                mergedEnvelopes.append(winner)
                liveItems.append(item)
            }
        }

        return CollectionMergeResult(
            envelopes: mergedEnvelopes,
            liveItems: liveItems,
            tombstones: tombstones,
            hadConflict: hadConflict
        )
    }

    private static func resolvePair<Item: Codable & Identifiable & Equatable & Sendable>(
        local: ProfileSyncEnvelope<Item>,
        remote: ProfileSyncEnvelope<Item>,
        normalizeForComparison: (Item) -> Item
    ) -> (winner: ProfileSyncEnvelope<Item>, hadConflict: Bool) where Item.ID == UUID {
        let localTS = local.effectiveTimestamp
        let remoteTS = remote.effectiveTimestamp

        if localTS > remoteTS {
            return (local, false)
        }
        if remoteTS > localTS {
            return (remote, false)
        }

        if local.isDeleted && remote.isDeleted {
            return (local, false)
        }
        if local.isDeleted {
            return (local, false)
        }
        if remote.isDeleted {
            return (remote, false)
        }

        guard let localItem = local.item, let remoteItem = remote.item else {
            return (local.item != nil ? local : remote, false)
        }

        let normalizedLocal = normalizeForComparison(localItem)
        let normalizedRemote = normalizeForComparison(remoteItem)
        if normalizedLocal == normalizedRemote {
            return (local, false)
        }

        let localKey = canonicalTieBreakKey(for: normalizedLocal, deviceID: local.deviceID ?? "")
        let remoteKey = canonicalTieBreakKey(for: normalizedRemote, deviceID: remote.deviceID ?? "")
        if localKey >= remoteKey {
            return (local, true)
        }
        return (remote, true)
    }

    private static func canonicalTieBreakKey<Item: Codable>(for item: Item, deviceID: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let payload = (try? encoder.encode(item)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return "\(payload)|\(deviceID)"
    }
}

// MARK: - NSFilePresenter Bridge

private final class ProfileSyncFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    private let presentedItemURLState: OSAllocatedUnfairLock<URL?>
    private let onExternalChange: @Sendable () -> Void

    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.gotoo.profile-sync.presenter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()

    var presentedItemURL: URL? {
        presentedItemURLState.withLock { $0 }
    }

    init(url: URL, onExternalChange: @escaping @Sendable () -> Void) {
        self.presentedItemURLState = OSAllocatedUnfairLock(initialState: url)
        self.onExternalChange = onExternalChange
        super.init()
    }

    func updateURL(_ url: URL) {
        presentedItemURLState.withLock { $0 = url }
    }

    func presentedItemDidChange() {
        onExternalChange()
    }

    func presentedItemDidMove(to newURL: URL) {
        updateURL(newURL)
        onExternalChange()
    }
}

// MARK: - ProfileSyncCoordinator

/// Coordinates versioned JSON profile sync across Macs via iCloud Drive or any local synced folder
/// using `NSFileCoordinator` and `NSFilePresenter`, with zero paid Apple Developer entitlements.
@MainActor
public final class ProfileSyncCoordinator {
    public static let shared = ProfileSyncCoordinator()
    public static let bundleFileName = "gotoo-profile-sync.json"
    public static let stateFileName = "profile-sync-state.json"
    public static let statusDidChangeNotification = Notification.Name("GotooProfileSyncStatusDidChange")

    public static var defaultICloudDriveFolderURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .appendingPathComponent("Gotoo Sync", isDirectory: true)
    }

    public static var defaultStateFileURL: URL {
        SettingsStore.defaultDirectory.appendingPathComponent(stateFileName)
    }

    public static func resolvedFolderURL(for configuredPath: String) -> URL {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return defaultICloudDriveFolderURL
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    public static func bundleURL(in folderURL: URL) -> URL {
        folderURL.appendingPathComponent(bundleFileName, isDirectory: false)
    }

    public private(set) var status: ProfileSyncStatus = .disabled
    public private(set) var isObserving: Bool = false
    public private(set) var activeFolderURL: URL?

    private enum TombstoneMutation: Sendable {
        case record(Date)
        case clear
    }

    private struct TombstoneEdits {
        var bookmarks: [UUID: TombstoneMutation] = [:]
        var bookmarkCollections: [UUID: TombstoneMutation] = [:]
        var workspaces: [UUID: TombstoneMutation] = [:]
        var servers: [UUID: TombstoneMutation] = [:]
        var syncPresets: [UUID: TombstoneMutation] = [:]

        var isEmpty: Bool {
            bookmarks.isEmpty
                && bookmarkCollections.isEmpty
                && workspaces.isEmpty
                && servers.isEmpty
                && syncPresets.isEmpty
        }
    }

    private let stateFileURL: URL
    private let snapshotProvider: @MainActor () -> ProfileSyncSnapshot
    private let applyMergedHandler: @MainActor (ProfileSyncSnapshot) -> Void
    private let syncEnabledProvider: @MainActor () -> Bool
    private let configuredFolderPathProvider: @MainActor () -> String
    private let localStateLoader: @Sendable (URL) -> ProfileSyncLocalState?
    private let localStateSaver: @Sendable (ProfileSyncLocalState, URL) -> Void
    private let onBeforeCoordinatedSyncIO: (@Sendable (URL) -> Void)?

    private var localState: ProfileSyncLocalState
    private var isLocalStateHydrated = false
    private var hydrationTask: Task<Void, Never>?
    private var preHydrationTombstoneEdits = TombstoneEdits()
    private var hasStartedSync = false
    private var isExecutingSyncIO = false
    private var inFlightSyncTombstoneEdits = TombstoneEdits()
    private var statePersistenceTask: Task<Void, Never>?
    private var needsAnotherStatePersist = false
    private var filePresenter: ProfileSyncFilePresenter?
    private var pendingDebounceTask: Task<Void, Never>?
    private var inFlightSyncTask: Task<ProfileSyncResult, Never>?
    private var needsResyncAfterInFlight = false
    private var lastWrittenBundleData: Data?
    private let debounceDuration: Duration

    public convenience init(
        stateFileURL: URL = ProfileSyncCoordinator.defaultStateFileURL,
        debounceDuration: Duration = .milliseconds(450),
        syncEnabledProvider: (@MainActor () -> Bool)? = nil,
        configuredFolderPathProvider: (@MainActor () -> String)? = nil,
        snapshotProvider: (@MainActor () -> ProfileSyncSnapshot)? = nil,
        applyMergedHandler: (@MainActor (ProfileSyncSnapshot) -> Void)? = nil
    ) {
        self.init(
            stateFileURL: stateFileURL,
            debounceDuration: debounceDuration,
            syncEnabledProvider: syncEnabledProvider,
            configuredFolderPathProvider: configuredFolderPathProvider,
            snapshotProvider: snapshotProvider,
            applyMergedHandler: applyMergedHandler,
            localStateLoader: nil,
            localStateSaver: nil,
            onBeforeCoordinatedSyncIO: nil
        )
    }

    static func makeForTesting(
        stateFileURL: URL,
        debounceDuration: Duration = .milliseconds(20),
        syncEnabledProvider: (@MainActor () -> Bool)? = nil,
        configuredFolderPathProvider: (@MainActor () -> String)? = nil,
        snapshotProvider: (@MainActor () -> ProfileSyncSnapshot)? = nil,
        applyMergedHandler: (@MainActor (ProfileSyncSnapshot) -> Void)? = nil,
        localStateLoader: (@Sendable (URL) -> ProfileSyncLocalState?)? = nil,
        localStateSaver: (@Sendable (ProfileSyncLocalState, URL) -> Void)? = nil,
        onBeforeCoordinatedSyncIO: (@Sendable (URL) -> Void)? = nil
    ) -> ProfileSyncCoordinator {
        ProfileSyncCoordinator(
            stateFileURL: stateFileURL,
            debounceDuration: debounceDuration,
            syncEnabledProvider: syncEnabledProvider,
            configuredFolderPathProvider: configuredFolderPathProvider,
            snapshotProvider: snapshotProvider,
            applyMergedHandler: applyMergedHandler,
            localStateLoader: localStateLoader,
            localStateSaver: localStateSaver,
            onBeforeCoordinatedSyncIO: onBeforeCoordinatedSyncIO
        )
    }

    private init(
        stateFileURL: URL,
        debounceDuration: Duration,
        syncEnabledProvider: (@MainActor () -> Bool)?,
        configuredFolderPathProvider: (@MainActor () -> String)?,
        snapshotProvider: (@MainActor () -> ProfileSyncSnapshot)?,
        applyMergedHandler: (@MainActor (ProfileSyncSnapshot) -> Void)?,
        localStateLoader: (@Sendable (URL) -> ProfileSyncLocalState?)?,
        localStateSaver: (@Sendable (ProfileSyncLocalState, URL) -> Void)?,
        onBeforeCoordinatedSyncIO: (@Sendable (URL) -> Void)?
    ) {
        self.stateFileURL = stateFileURL
        self.debounceDuration = debounceDuration
        self.syncEnabledProvider = syncEnabledProvider ?? { AppState.shared.settings.profileSyncEnabled }
        self.configuredFolderPathProvider = configuredFolderPathProvider ?? { AppState.shared.settings.profileSyncFolderPath }
        self.snapshotProvider =
            snapshotProvider
            ?? {
                let state = AppState.shared
                let presets = SyncPresetStore.cachedPresets(for: state.syncPresetFileURL) ?? state.syncPresets
                return ProfileSyncSnapshot(
                    bookmarks: state.settings.bookmarks,
                    bookmarkCollections: state.settings.bookmarkCollections,
                    workspaces: state.settings.workspaces,
                    savedServers: state.settings.savedServers,
                    syncPresets: presets
                )
            }
        self.applyMergedHandler =
            applyMergedHandler
            ?? { merged in
                AppState.shared.applyProfileSyncMerge(merged)
            }
        self.localStateLoader = localStateLoader ?? { Self.loadLocalState(from: $0) }
        self.localStateSaver = localStateSaver ?? { Self.saveLocalState($0, to: $1) }
        self.onBeforeCoordinatedSyncIO = onBeforeCoordinatedSyncIO
        self.localState = ProfileSyncLocalState()
        startLocalStateHydration()
    }

    var localStateForTesting: ProfileSyncLocalState {
        localState
    }

    func waitForPendingStateWork() async {
        await ensureLocalStateHydrated()
        while let task = statePersistenceTask {
            await task.value
        }
    }

    public var lastSyncedAt: Date? {
        localState.lastSyncedAt
    }

    public var deviceID: String {
        localState.deviceID
    }

    // MARK: - Lifecycle

    public func configureFromSettings() {
        guard syncEnabledProvider() else {
            stop()
            return
        }
        let targetFolder = Self.resolvedFolderURL(for: configuredFolderPathProvider())
        start(folderURL: targetFolder)
    }

    public func start(folderURL: URL) {
        let standardized = folderURL.standardizedFileURL
        if isObserving, activeFolderURL?.standardizedFileURL == standardized {
            return
        }
        stopPresenterOnly()
        activeFolderURL = standardized
        let targetBundleURL = Self.bundleURL(in: standardized)
        let presenter = ProfileSyncFilePresenter(url: targetBundleURL) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleSync(debounced: true)
            }
        }
        filePresenter = presenter
        NSFileCoordinator.addFilePresenter(presenter)
        isObserving = true
        if let lastSynced = localState.lastSyncedAt {
            updateStatus(.synced(lastSynced))
        } else {
            updateStatus(.idle)
        }
        scheduleSync(debounced: false)
    }

    public func stop() {
        pendingDebounceTask?.cancel()
        pendingDebounceTask = nil
        needsResyncAfterInFlight = false
        stopPresenterOnly()
        activeFolderURL = nil
        isObserving = false
        updateStatus(.disabled)
    }

    private func stopPresenterOnly() {
        if let presenter = filePresenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            filePresenter = nil
        }
    }

    // MARK: - Tombstone Recording

    public func recordBookmarkDeletion(id: UUID, at date: Date = Date()) {
        recordTombstone(id: id, at: date, stateKeyPath: \.bookmarkTombstones, editsKeyPath: \.bookmarks)
    }

    public func clearBookmarkTombstone(id: UUID) {
        clearTombstone(id: id, stateKeyPath: \.bookmarkTombstones, editsKeyPath: \.bookmarks)
    }

    public func recordBookmarkCollectionDeletion(id: UUID, at date: Date = Date()) {
        recordTombstone(id: id, at: date, stateKeyPath: \.bookmarkCollectionTombstones, editsKeyPath: \.bookmarkCollections)
    }

    public func clearBookmarkCollectionTombstone(id: UUID) {
        clearTombstone(id: id, stateKeyPath: \.bookmarkCollectionTombstones, editsKeyPath: \.bookmarkCollections)
    }

    public func recordWorkspaceDeletion(id: UUID, at date: Date = Date()) {
        recordTombstone(id: id, at: date, stateKeyPath: \.workspaceTombstones, editsKeyPath: \.workspaces)
    }

    public func clearWorkspaceTombstone(id: UUID) {
        clearTombstone(id: id, stateKeyPath: \.workspaceTombstones, editsKeyPath: \.workspaces)
    }

    public func recordServerDeletion(id: UUID, at date: Date = Date()) {
        recordTombstone(id: id, at: date, stateKeyPath: \.serverTombstones, editsKeyPath: \.servers)
    }

    public func clearServerTombstone(id: UUID) {
        clearTombstone(id: id, stateKeyPath: \.serverTombstones, editsKeyPath: \.servers)
    }

    public func recordSyncPresetDeletion(id: UUID, at date: Date = Date()) {
        recordTombstone(id: id, at: date, stateKeyPath: \.syncPresetTombstones, editsKeyPath: \.syncPresets)
    }

    public func clearSyncPresetTombstone(id: UUID) {
        clearTombstone(id: id, stateKeyPath: \.syncPresetTombstones, editsKeyPath: \.syncPresets)
    }

    private func recordTombstone(
        id: UUID,
        at date: Date,
        stateKeyPath: WritableKeyPath<ProfileSyncLocalState, [UUID: Date]>,
        editsKeyPath: WritableKeyPath<TombstoneEdits, [UUID: TombstoneMutation]>
    ) {
        localState[keyPath: stateKeyPath][id] = date
        if !isLocalStateHydrated {
            preHydrationTombstoneEdits[keyPath: editsKeyPath][id] = .record(date)
        }
        if isExecutingSyncIO {
            inFlightSyncTombstoneEdits[keyPath: editsKeyPath][id] = .record(date)
        }
        persistLocalStateAsync()
    }

    private func clearTombstone(
        id: UUID,
        stateKeyPath: WritableKeyPath<ProfileSyncLocalState, [UUID: Date]>,
        editsKeyPath: WritableKeyPath<TombstoneEdits, [UUID: TombstoneMutation]>
    ) {
        let removed = localState[keyPath: stateKeyPath].removeValue(forKey: id) != nil
        if !isLocalStateHydrated {
            preHydrationTombstoneEdits[keyPath: editsKeyPath][id] = .clear
        }
        if isExecutingSyncIO {
            inFlightSyncTombstoneEdits[keyPath: editsKeyPath][id] = .clear
        }
        if removed {
            persistLocalStateAsync()
        }
    }

    // MARK: - Sync Scheduling & Execution

    public func scheduleSyncIfEnabled() {
        guard syncEnabledProvider() else { return }
        if !isObserving {
            configureFromSettings()
            return
        }
        scheduleSync(debounced: true)
    }

    public func scheduleSync(debounced: Bool) {
        pendingDebounceTask?.cancel()
        let delay = debounceDuration
        pendingDebounceTask = Task { @MainActor [weak self] in
            if debounced {
                try? await Task.sleep(for: delay)
            }
            guard let self, !Task.isCancelled else { return }
            _ = await self.syncNow()
        }
    }

    @discardableResult
    public func syncNow(now: Date = Date()) async -> ProfileSyncResult {
        if let existing = inFlightSyncTask {
            needsResyncAfterInFlight = true
            return await existing.value
        }

        let targetFolder: URL
        if let activeFolderURL {
            targetFolder = activeFolderURL
        } else if syncEnabledProvider() {
            targetFolder = Self.resolvedFolderURL(for: configuredFolderPathProvider())
        } else {
            return ProfileSyncResult(
                syncedAt: now,
                errorDescription: GotooL10n.text("prefs.locations.profileSync.error.disabled", defaultValue: "Cross-Mac Folder Sync is turned off")
            )
        }

        let task = Task { @MainActor [weak self] () -> ProfileSyncResult in
            guard let self else {
                return ProfileSyncResult(syncedAt: now)
            }
            return await self.performSync(in: targetFolder, now: now)
        }
        inFlightSyncTask = task
        let result = await task.value
        inFlightSyncTask = nil

        if needsResyncAfterInFlight && isObserving {
            needsResyncAfterInFlight = false
            scheduleSync(debounced: true)
        }
        return result
    }

    private func performSync(in folderURL: URL, now: Date) async -> ProfileSyncResult {
        hasStartedSync = true
        updateStatus(.syncing)
        await ensureLocalStateHydrated()

        let bundleURL = Self.bundleURL(in: folderURL)
        let presenter = filePresenter
        let capturedLocalSnapshot = snapshotProvider()
        let capturedLocalState = localState
        let previousWrittenData = lastWrittenBundleData
        let beforeIOHook = onBeforeCoordinatedSyncIO

        isExecutingSyncIO = true
        inFlightSyncTombstoneEdits = TombstoneEdits()

        let ioOutcome = await BlockingIOExecutor.run(qos: .utility) {
            Self.executeCoordinatedSyncIO(
                folderURL: folderURL,
                bundleURL: bundleURL,
                presenter: presenter,
                localSnapshot: capturedLocalSnapshot,
                localState: capturedLocalState,
                previousWrittenData: previousWrittenData,
                now: now,
                onBeforeIO: beforeIOHook
            )
        }

        let concurrentEdits = inFlightSyncTombstoneEdits
        inFlightSyncTombstoneEdits = TombstoneEdits()
        isExecutingSyncIO = false

        if let errorDescription = ioOutcome.errorDescription {
            updateStatus(.error(errorDescription))
            return ProfileSyncResult(
                syncedAt: now,
                didRecoverFromCorruption: ioOutcome.didRecoverFromCorruption,
                corruptionBackupURL: ioOutcome.corruptionBackupURL,
                errorDescription: errorDescription
            )
        }

        if var updatedState = ioOutcome.updatedLocalState {
            let hadConcurrentEdits = applyTombstoneEdits(concurrentEdits, to: &updatedState)
            localState = updatedState
            if hadConcurrentEdits && isObserving {
                needsResyncAfterInFlight = true
            }
            await persistLocalStateAndWait()
        }
        if let writtenData = ioOutcome.writtenBundleData {
            lastWrittenBundleData = writtenData
        }
        if ioOutcome.didUpdateLocal, let mergedSnapshot = ioOutcome.mergedSnapshot {
            applyMergedHandler(mergedSnapshot)
        }

        updateStatus(.synced(now))
        return ProfileSyncResult(
            syncedAt: now,
            didUpdateLocal: ioOutcome.didUpdateLocal,
            didWriteBundle: ioOutcome.didWriteBundle,
            didRecoverFromCorruption: ioOutcome.didRecoverFromCorruption,
            corruptionBackupURL: ioOutcome.corruptionBackupURL,
            hadConflictBackup: ioOutcome.conflictBackupURL != nil,
            conflictBackupURL: ioOutcome.conflictBackupURL
        )
    }

    private struct CoordinatedIOOutcome: Sendable {
        var mergedSnapshot: ProfileSyncSnapshot?
        var updatedLocalState: ProfileSyncLocalState?
        var writtenBundleData: Data?
        var didUpdateLocal: Bool = false
        var didWriteBundle: Bool = false
        var didRecoverFromCorruption: Bool = false
        var corruptionBackupURL: URL?
        var conflictBackupURL: URL?
        var errorDescription: String?
    }

    private nonisolated static func executeCoordinatedSyncIO(
        folderURL: URL,
        bundleURL: URL,
        presenter: ProfileSyncFilePresenter?,
        localSnapshot: ProfileSyncSnapshot,
        localState: ProfileSyncLocalState,
        previousWrittenData: Data?,
        now: Date,
        onBeforeIO: (@Sendable (URL) -> Void)? = nil
    ) -> CoordinatedIOOutcome {
        onBeforeIO?(bundleURL)
        var outcome = CoordinatedIOOutcome()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        } catch {
            outcome.errorDescription = error.localizedDescription
            return outcome
        }

        let readResult = coordinatedReadData(at: bundleURL, presenter: presenter)
        if let readError = readResult.error {
            outcome.errorDescription = readError.localizedDescription
            return outcome
        }

        var remoteBundle: ProfileSyncBundle?
        var rawRemoteData: Data?

        if let data = readResult.data, !data.isEmpty {
            rawRemoteData = data
            let decoder = makeDecoder()
            do {
                remoteBundle = try decoder.decode(ProfileSyncBundle.self, from: data)
            } catch {
                outcome.didRecoverFromCorruption = true
                let backupURL = makeTimestampedBackupURL(for: bundleURL, suffix: "bak", now: now)
                if writeDataAtomically(data, to: backupURL) {
                    outcome.corruptionBackupURL = backupURL
                }
                remoteBundle = nil
            }
        }

        let mergeOutput = ProfileSyncMergeEngine.merge(
            local: localSnapshot,
            localState: localState,
            remote: remoteBundle,
            now: now
        )

        if mergeOutput.hadUnresolvedConflict, let rawRemoteData {
            let conflictURL = makeTimestampedBackupURL(for: bundleURL, suffix: "conflict.bak", now: now)
            if writeDataAtomically(rawRemoteData, to: conflictURL) {
                outcome.conflictBackupURL = conflictURL
            }
        }

        let shouldWriteBundle =
            mergeOutput.remoteChanged
            || outcome.didRecoverFromCorruption
            || rawRemoteData == nil

        if shouldWriteBundle {
            do {
                let encoded = try makeEncoder().encode(mergeOutput.mergedBundle)
                if encoded != previousWrittenData || rawRemoteData == nil || outcome.didRecoverFromCorruption {
                    if let writeError = coordinatedWriteData(encoded, to: bundleURL, presenter: presenter) {
                        outcome.errorDescription = writeError.localizedDescription
                        return outcome
                    }
                    outcome.didWriteBundle = true
                    outcome.writtenBundleData = encoded
                }
            } catch {
                outcome.errorDescription = error.localizedDescription
                return outcome
            }
        }

        outcome.updatedLocalState = mergeOutput.updatedLocalState
        outcome.mergedSnapshot = mergeOutput.mergedSnapshot
        outcome.didUpdateLocal = mergeOutput.localChanged
        return outcome
    }

    private nonisolated static func coordinatedReadData(
        at url: URL,
        presenter: ProfileSyncFilePresenter?
    ) -> (data: Data?, error: Error?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (nil, nil)
        }
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinatorError: NSError?
        var readData: Data?
        var readError: Error?

        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { return }
            do {
                readData = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }

        if let coordinatorError {
            return (nil, coordinatorError)
        }
        if let readError {
            return (nil, readError)
        }
        return (readData, nil)
    }

    private nonisolated static func coordinatedWriteData(
        _ data: Data,
        to url: URL,
        presenter: ProfileSyncFilePresenter?
    ) -> Error? {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinatorError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try FileManager.default.createDirectory(
                    at: coordinatedURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }

        return coordinatorError ?? writeError
    }

    private nonisolated static func writeDataAtomically(_ data: Data, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func makeTimestampedBackupURL(for url: URL, suffix: String, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: now)
        let dir = url.deletingLastPathComponent()
        let baseName = url.lastPathComponent
        let primary = dir.appendingPathComponent("\(baseName).\(timestamp).\(suffix)")
        if !FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        let uniqueSuffix = String(UUID().uuidString.prefix(6)).lowercased()
        return dir.appendingPathComponent("\(baseName).\(timestamp)-\(uniqueSuffix).\(suffix)")
    }

    private nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func startLocalStateHydration() {
        let stateURL = stateFileURL
        let loadState = localStateLoader
        hydrationTask = Task { @MainActor [weak self] in
            let loaded = await BlockingIOExecutor.run(qos: .utility) {
                loadState(stateURL)
            }
            guard let self else { return }
            self.finishLocalStateHydration(with: loaded)
        }
    }

    private func ensureLocalStateHydrated() async {
        if isLocalStateHydrated {
            return
        }
        if let hydrationTask {
            await hydrationTask.value
        }
    }

    private func finishLocalStateHydration(with loaded: ProfileSyncLocalState?) {
        guard !isLocalStateHydrated else { return }
        isLocalStateHydrated = true
        hydrationTask = nil

        let earlyEdits = preHydrationTombstoneEdits
        preHydrationTombstoneEdits = TombstoneEdits()

        if let loaded {
            var merged = loaded
            let hadEdits = applyTombstoneEdits(earlyEdits, to: &merged)
            localState = merged
            if hadEdits && merged != loaded {
                persistLocalStateAsync()
            }
        }

        if isObserving, !hasStartedSync, status == .idle, let lastSynced = localState.lastSyncedAt {
            updateStatus(.synced(lastSynced))
        }
    }

    private func applyTombstoneEdits(_ edits: TombstoneEdits, to state: inout ProfileSyncLocalState) -> Bool {
        guard !edits.isEmpty else { return false }
        Self.apply(edits.bookmarks, to: &state.bookmarkTombstones)
        Self.apply(edits.bookmarkCollections, to: &state.bookmarkCollectionTombstones)
        Self.apply(edits.workspaces, to: &state.workspaceTombstones)
        Self.apply(edits.servers, to: &state.serverTombstones)
        Self.apply(edits.syncPresets, to: &state.syncPresetTombstones)
        return true
    }

    private nonisolated static func apply(
        _ mutations: [UUID: TombstoneMutation],
        to tombstones: inout [UUID: Date]
    ) {
        for (id, mutation) in mutations {
            switch mutation {
            case .record(let date):
                tombstones[id] = date
            case .clear:
                tombstones.removeValue(forKey: id)
            }
        }
    }

    private nonisolated static func loadLocalState(from url: URL) -> ProfileSyncLocalState? {
        guard let data = try? Data(contentsOf: url),
            let decoded = try? makeDecoder().decode(ProfileSyncLocalState.self, from: data)
        else {
            return nil
        }
        return decoded
    }

    private nonisolated static func saveLocalState(_ state: ProfileSyncLocalState, to url: URL) {
        guard let data = try? makeEncoder().encode(state) else { return }
        _ = writeDataAtomically(data, to: url)
    }

    private func persistLocalStateAsync() {
        needsAnotherStatePersist = true
        guard statePersistenceTask == nil else { return }

        statePersistenceTask = Task { @MainActor [weak self] in
            await self?.runStatePersistenceLoop()
        }
    }

    private func persistLocalStateAndWait() async {
        persistLocalStateAsync()
        while let task = statePersistenceTask {
            await task.value
        }
    }

    private func runStatePersistenceLoop() async {
        defer {
            statePersistenceTask = nil
        }

        await ensureLocalStateHydrated()

        while needsAnotherStatePersist {
            needsAnotherStatePersist = false
            let snapshot = localState
            let targetURL = stateFileURL
            let saveState = localStateSaver

            await BlockingIOExecutor.run(qos: .utility) {
                saveState(snapshot, targetURL)
            }
        }
    }

    private func updateStatus(_ newStatus: ProfileSyncStatus) {
        guard status != newStatus else { return }
        status = newStatus
        NotificationCenter.default.post(name: Self.statusDidChangeNotification, object: self)
    }
}
