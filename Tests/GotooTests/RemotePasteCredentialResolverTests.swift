import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class CountingPasswordLoader: @unchecked Sendable {
    struct Invocation: Sendable {
        let account: String
        let wasMainThread: Bool
        let wasBlockingIOExecutor: Bool
    }

    private let lock = NSLock()
    private var passwords: [String: String]
    private let simulatedLatencyMicroseconds: useconds_t
    private var _invocations: [Invocation] = []

    init(
        passwords: [String: String] = [:],
        simulatedLatencyMicroseconds: useconds_t = 0
    ) {
        self.passwords = passwords
        self.simulatedLatencyMicroseconds = simulatedLatencyMicroseconds
    }

    func setPassword(_ password: String?, forAccount account: String) {
        lock.withLock {
            if let password {
                passwords[account] = password
            } else {
                passwords.removeValue(forKey: account)
            }
        }
    }

    var invocations: [Invocation] {
        lock.withLock { _invocations }
    }

    var totalCalls: Int {
        lock.withLock { _invocations.count }
    }

    var mainThreadCalls: Int {
        lock.withLock { _invocations.filter(\.wasMainThread).count }
    }

    var loader: RemotePasteCredentialResolver.PasswordLoader {
        { [self] account in
            let isMain = Thread.isMainThread
            let isBlockingIO = BlockingIOExecutor.isRunningOnExecutorForTesting
            if self.simulatedLatencyMicroseconds > 0 {
                usleep(self.simulatedLatencyMicroseconds)
            }
            return self.lock.withLock {
                self._invocations.append(
                    Invocation(
                        account: account,
                        wasMainThread: isMain,
                        wasBlockingIOExecutor: isBlockingIO
                    )
                )
                return self.passwords[account]
            }
        }
    }
}

@Suite("Remote Paste Credential Batch Resolver", .serialized)
struct RemotePasteCredentialResolverTests {

    private func makeServer(
        id: UUID = UUID(),
        name: String = "Test Server",
        kind: ServerProtocolKind = .sftp,
        host: String = "files.example.test"
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            id: id,
            name: name,
            kind: kind,
            host: host,
            username: "tester"
        )
    }

    private func makeSources(count: Int, serverID: UUID) -> [RemotePasteSource] {
        (0..<count).compactMap { index in
            guard let url = URL(string: "gotoo-remote://sftp/\(serverID.uuidString)/file-\(index).txt") else {
                return nil
            }
            return RemotePasteSource(
                url: url,
                serverID: serverID,
                remotePath: "/file-\(index).txt"
            )
        }
    }

    @Test("100 items from one saved server perform exactly 1 Keychain lookup off main thread")
    @MainActor
    func singleServerBatchDeduplicatesAndOffloads() async {
        let server = makeServer(name: "Saved SFTP")
        let sources = makeSources(count: 100, serverID: server.id)
        let counter = CountingPasswordLoader(passwords: [server.id.uuidString: "s3cr3t"])

        let snapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            savedServers: [server],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let resolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot,
            passwordLoader: counter.loader
        )

        #expect(counter.totalCalls == 1)
        #expect(counter.mainThreadCalls == 0)
        let allOnExecutor = counter.invocations.allSatisfy { $0.wasBlockingIOExecutor }
        #expect(allOnExecutor)
        #expect(resolved[server.id]?.password == "s3cr3t")
        #expect(resolved[server.id]?.config == server)
    }

    @Test("Remote-to-remote batch performs 2 lookups for distinct servers and 1 lookup for same server")
    @MainActor
    func remoteToRemoteDeduplicatesSourceAndDestination() async {
        let sourceServer = makeServer(name: "Source SFTP", host: "src.example.test")
        let destServer = makeServer(name: "Dest WebDAV", kind: .webdav, host: "dst.example.test")
        let sources = makeSources(count: 100, serverID: sourceServer.id)

        let distinctCounter = CountingPasswordLoader(
            passwords: [
                sourceServer.id.uuidString: "src-pass",
                destServer.id.uuidString: "dst-pass",
            ]
        )
        let distinctSnapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            destinationConfig: destServer,
            savedServers: [sourceServer, destServer],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let distinctResolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: distinctSnapshot,
            passwordLoader: distinctCounter.loader
        )

        #expect(distinctCounter.totalCalls == 2)
        #expect(distinctCounter.mainThreadCalls == 0)
        #expect(distinctResolved[sourceServer.id]?.password == "src-pass")
        #expect(distinctResolved[destServer.id]?.password == "dst-pass")

        let sameCounter = CountingPasswordLoader(
            passwords: [sourceServer.id.uuidString: "same-pass"]
        )
        let sameSnapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            destinationConfig: sourceServer,
            savedServers: [sourceServer],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let sameResolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: sameSnapshot,
            passwordLoader: sameCounter.loader
        )

        #expect(sameCounter.totalCalls == 1)
        #expect(sameCounter.mainThreadCalls == 0)
        #expect(sameResolved[sourceServer.id]?.password == "same-pass")
    }

    @Test("Multi-server batch resolves each unique saved server once")
    @MainActor
    func multiServerBatchResolvesUniqueServersOnce() async {
        let serverA = makeServer(name: "Server A", host: "a.example.test")
        let serverB = makeServer(name: "Server B", host: "b.example.test")
        let serverC = makeServer(name: "Server C", host: "c.example.test")
        let sources =
            makeSources(count: 40, serverID: serverA.id)
            + makeSources(count: 40, serverID: serverB.id)
            + makeSources(count: 40, serverID: serverC.id)

        let counter = CountingPasswordLoader(
            passwords: [
                serverA.id.uuidString: "pass-a",
                serverB.id.uuidString: "pass-b",
                serverC.id.uuidString: "pass-c",
            ]
        )

        let snapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            savedServers: [serverA, serverB, serverC],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let resolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot,
            passwordLoader: counter.loader
        )

        #expect(counter.totalCalls == 3)
        #expect(counter.mainThreadCalls == 0)
        #expect(resolved[serverA.id]?.password == "pass-a")
        #expect(resolved[serverB.id]?.password == "pass-b")
        #expect(resolved[serverC.id]?.password == "pass-c")
    }

    @Test("Transient session server password bypasses Keychain completely")
    @MainActor
    func transientServerNeverTouchesKeychain() async {
        let transientServer = makeServer(name: "Transient SFTP")
        let sources = makeSources(count: 50, serverID: transientServer.id)
        let counter = CountingPasswordLoader(passwords: [transientServer.id.uuidString: "should-not-read"])

        let snapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            savedServers: [],
            transientServers: [transientServer.id: transientServer],
            transientPasswords: [transientServer.id: "session-secret"],
            tailscaleStatus: .empty
        )
        let resolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot,
            passwordLoader: counter.loader
        )

        #expect(snapshot.serverIDsNeedingKeychain.isEmpty)
        #expect(counter.totalCalls == 0)
        #expect(resolved[transientServer.id]?.password == "session-secret")
    }

    @Test("Missing Keychain password is queried once and stored as nil in per-batch map")
    @MainActor
    func missingKeychainEntryQueriedOnceAndRecordedAsNil() async {
        let keyAuthServer = makeServer(name: "Key Auth SFTP")
        let counter = CountingPasswordLoader(passwords: [:])
        let repeatedIDs = Array(repeating: keyAuthServer.id, count: 25)

        let loaded = await RemotePasteCredentialResolver.loadPasswordsOffMainActor(
            for: repeatedIDs,
            passwordLoader: counter.loader
        )

        #expect(counter.totalCalls == 1)
        #expect(counter.mainThreadCalls == 0)
        let hasRecordedEntry = loaded.keys.contains(keyAuthServer.id)
        #expect(hasRecordedEntry)
        #expect((loaded[keyAuthServer.id] ?? "unexpected") == nil)
    }

    @Test("Missing source server config yields empty snapshot and performs 0 Keychain lookups")
    @MainActor
    func missingSourceConfigSkipsDestinationLookup() async {
        let missingServerID = UUID()
        let destServer = makeServer(name: "Destination SFTP")
        let sources = makeSources(count: 20, serverID: missingServerID)
        let counter = CountingPasswordLoader(passwords: [destServer.id.uuidString: "dst-pass"])

        let snapshot = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            destinationConfig: destServer,
            savedServers: [destServer],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let resolved = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot,
            passwordLoader: counter.loader
        )

        #expect(!snapshot.hasAnyResolvedServer)
        #expect(resolved.isEmpty)
        #expect(counter.totalCalls == 0)
    }

    @Test("Credentials are not cached across separate paste batches")
    @MainActor
    func credentialsNotCachedAcrossBatches() async {
        let server = makeServer(name: "Rotating Secret SFTP")
        let sources = makeSources(count: 10, serverID: server.id)
        let counter = CountingPasswordLoader(passwords: [server.id.uuidString: "v1-pass"])

        let snapshot1 = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            savedServers: [server],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let batch1 = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot1,
            passwordLoader: counter.loader
        )
        #expect(batch1[server.id]?.password == "v1-pass")
        #expect(counter.totalCalls == 1)

        counter.setPassword("v2-pass", forAccount: server.id.uuidString)

        let snapshot2 = RemotePasteCredentialResolver.prepareSnapshot(
            sourceServerIDs: sources.map(\.serverID),
            savedServers: [server],
            transientServers: [:],
            transientPasswords: [:],
            tailscaleStatus: .empty
        )
        let batch2 = await RemotePasteCredentialResolver.resolveBatch(
            snapshot: snapshot2,
            passwordLoader: counter.loader
        )
        #expect(batch2[server.id]?.password == "v2-pass")
        #expect(counter.totalCalls == 2)
    }

    @Test("MainWindowController shared batch helper deduplicates and offloads Keychain reads")
    @MainActor
    func mainWindowControllerBatchHelperDeduplicatesAndOffloads() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-paste-creds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedServer = makeServer(name: "Saved SFTP", host: "saved.example.test")
        let destServer = makeServer(name: "Dest WebDAV", kind: .webdav, host: "dest.example.test")
        var settings = UserSettings()
        settings.savedServers = [savedServer, destServer]
        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
        state.addTab(url: dir, activate: true)

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
            controller.window?.orderOut(nil)
        }

        let counter = CountingPasswordLoader(
            passwords: [
                savedServer.id.uuidString: "saved-pw",
                destServer.id.uuidString: "dest-pw",
            ]
        )
        controller.remotePastePasswordLoaderForTesting = counter.loader

        let sources = makeSources(count: 100, serverID: savedServer.id)
        let batch = await controller.resolveRemotePasteServerBatch(
            for: sources,
            destinationConfig: destServer
        )

        #expect(counter.totalCalls == 2)
        #expect(counter.mainThreadCalls == 0)
        #expect(batch[savedServer.id]?.password == "saved-pw")
        #expect(batch[destServer.id]?.password == "dest-pw")
    }

    @Test("Benchmark: setup lookup count stays O(K) with 0 main-actor IPC across 1 to 500 items")
    @MainActor
    func benchmarkSetupLookupScalingBeforeAndAfter() async {
        let server = makeServer(name: "Bench SFTP")
        let itemCounts = [1, 100, 500]
        let clock = ContinuousClock()
        var afterDurations: [Duration] = []

        for count in itemCounts {
            let sources = makeSources(count: count, serverID: server.id)

            // Before (baseline): synchronous per-item lookup on @MainActor.
            let beforeCounter = CountingPasswordLoader(
                passwords: [server.id.uuidString: "bench-secret"],
                simulatedLatencyMicroseconds: 200
            )
            let beforeDuration = clock.measure {
                var resolvedPasswords: [String?] = []
                resolvedPasswords.reserveCapacity(sources.count)
                for source in sources {
                    resolvedPasswords.append(beforeCounter.loader(source.serverID.uuidString))
                }
                #expect(resolvedPasswords.count == count)
            }

            // After (optimized): deduplicated batch resolution off @MainActor.
            let afterCounter = CountingPasswordLoader(
                passwords: [server.id.uuidString: "bench-secret"],
                simulatedLatencyMicroseconds: 200
            )
            let afterDuration = await clock.measure {
                let snapshot = RemotePasteCredentialResolver.prepareSnapshot(
                    sourceServerIDs: sources.map(\.serverID),
                    savedServers: [server],
                    transientServers: [:],
                    transientPasswords: [:],
                    tailscaleStatus: .empty
                )
                let batch = await RemotePasteCredentialResolver.resolveBatch(
                    snapshot: snapshot,
                    passwordLoader: afterCounter.loader
                )
                #expect(batch[server.id]?.password == "bench-secret")
            }

            afterDurations.append(afterDuration)

            #expect(beforeCounter.totalCalls == count)
            #expect(beforeCounter.mainThreadCalls == count)
            #expect(afterCounter.totalCalls == 1)
            #expect(afterCounter.mainThreadCalls == 0)

            if count >= 100 {
                #expect(afterDuration < beforeDuration)
            }
        }

        // Verify 500-item batch setup does not scale linearly with 1-item setup.
        if let first = afterDurations.first, let last = afterDurations.last {
            #expect(last < first * 20 + .milliseconds(50))
        }
    }
}
