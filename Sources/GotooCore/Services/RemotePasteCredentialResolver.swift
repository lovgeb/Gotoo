import Foundation

/// Per-batch resolved remote server metadata and credentials for bulk paste workflows.
/// Never cached across batches so Keychain remains the single source of truth.
internal struct ResolvedRemotePasteServer: Sendable, Equatable {
    let config: ServerConnectionConfig
    let password: String?
    let tailscaleRoute: TailscaleDialRoute?
}

/// Captures `@MainActor` server state once per unique server ID before offloading
/// missing Keychain password lookups to `BlockingIOExecutor`.
internal enum RemotePasteCredentialResolver {
    typealias PasswordLoader = @Sendable (String) -> String?

    struct MainActorSnapshot: Sendable {
        let configsByID: [UUID: ServerConnectionConfig]
        let routesByID: [UUID: TailscaleDialRoute]
        let transientPasswordsByID: [UUID: String]
        let serverIDsNeedingKeychain: [UUID]

        var hasAnyResolvedServer: Bool {
            !configsByID.isEmpty
        }

        static let empty = MainActorSnapshot(
            configsByID: [:],
            routesByID: [:],
            transientPasswordsByID: [:],
            serverIDsNeedingKeychain: []
        )
    }

    static func prepareSnapshot(
        sourceServerIDs: [UUID],
        destinationConfig: ServerConnectionConfig? = nil,
        savedServers: [ServerConnectionConfig],
        transientServers: [UUID: ServerConnectionConfig],
        transientPasswords: [UUID: String],
        tailscaleStatus: TailscaleStatusSnapshot
    ) -> MainActorSnapshot {
        guard !sourceServerIDs.isEmpty else {
            return .empty
        }

        var savedByID: [UUID: ServerConnectionConfig] = [:]
        savedByID.reserveCapacity(savedServers.count)
        for config in savedServers where savedByID[config.id] == nil {
            savedByID[config.id] = config
        }

        var orderedServerIDs: [UUID] = []
        var configsByID: [UUID: ServerConnectionConfig] = [:]
        var seenSourceIDs = Set<UUID>()
        for serverID in sourceServerIDs where seenSourceIDs.insert(serverID).inserted {
            if let config = savedByID[serverID] ?? transientServers[serverID] {
                orderedServerIDs.append(serverID)
                configsByID[serverID] = config
            }
        }

        guard !configsByID.isEmpty else {
            return .empty
        }

        if let destinationConfig, configsByID[destinationConfig.id] == nil {
            orderedServerIDs.append(destinationConfig.id)
            configsByID[destinationConfig.id] = destinationConfig
        }

        var routesByID: [UUID: TailscaleDialRoute] = [:]
        var transientPasswordsByID: [UUID: String] = [:]
        var serverIDsNeedingKeychain: [UUID] = []

        for serverID in orderedServerIDs {
            guard let config = configsByID[serverID] else { continue }
            if let route = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: tailscaleStatus) {
                routesByID[serverID] = route
            }
            if let transient = transientPasswords[serverID], !transient.isEmpty {
                transientPasswordsByID[serverID] = transient
            } else {
                serverIDsNeedingKeychain.append(serverID)
            }
        }

        return MainActorSnapshot(
            configsByID: configsByID,
            routesByID: routesByID,
            transientPasswordsByID: transientPasswordsByID,
            serverIDsNeedingKeychain: serverIDsNeedingKeychain
        )
    }

    static func loadPasswordsOffMainActor(
        for serverIDs: [UUID],
        passwordLoader: @escaping PasswordLoader = { KeychainHelper.loadPassword(account: $0) }
    ) async -> [UUID: String?] {
        guard !serverIDs.isEmpty else { return [:] }

        var seen = Set<UUID>()
        var uniqueIDs: [UUID] = []
        uniqueIDs.reserveCapacity(serverIDs.count)
        for serverID in serverIDs where seen.insert(serverID).inserted {
            uniqueIDs.append(serverID)
        }

        let idsToLoad = uniqueIDs
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            var loaded: [UUID: String?] = [:]
            loaded.reserveCapacity(idsToLoad.count)
            for serverID in idsToLoad {
                loaded.updateValue(passwordLoader(serverID.uuidString), forKey: serverID)
            }
            return loaded
        }
    }

    static func resolveBatch(
        snapshot: MainActorSnapshot,
        passwordLoader: @escaping PasswordLoader = { KeychainHelper.loadPassword(account: $0) }
    ) async -> [UUID: ResolvedRemotePasteServer] {
        guard snapshot.hasAnyResolvedServer else { return [:] }

        let keychainPasswords = await loadPasswordsOffMainActor(
            for: snapshot.serverIDsNeedingKeychain,
            passwordLoader: passwordLoader
        )

        var resolved: [UUID: ResolvedRemotePasteServer] = [:]
        resolved.reserveCapacity(snapshot.configsByID.count)
        for (serverID, config) in snapshot.configsByID {
            let password: String?
            if let transient = snapshot.transientPasswordsByID[serverID], !transient.isEmpty {
                password = transient
            } else {
                password = keychainPasswords[serverID] ?? nil
            }
            resolved[serverID] = ResolvedRemotePasteServer(
                config: config,
                password: password,
                tailscaleRoute: snapshot.routesByID[serverID]
            )
        }
        return resolved
    }
}
