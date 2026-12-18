import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class LockedTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _totalCount = 0
    private var _mainThreadCount = 0

    func record(isMainThread: Bool) {
        lock.lock()
        _totalCount += 1
        if isMainThread {
            _mainThreadCount += 1
        }
        lock.unlock()
    }

    var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _totalCount
    }

    var mainThreadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _mainThreadCount
    }
}

private final class LockedPathAvailabilityMap: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Bool]
    private var _mainThreadHits = 0
    private var _backgroundHits = 0

    init(_ initial: [String: Bool] = [:]) {
        self.values = initial
    }

    func set(_ path: String, available: Bool) {
        lock.lock()
        values[path] = available
        lock.unlock()
    }

    func probe(_ path: String, isMainThread: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isMainThread {
            _mainThreadHits += 1
        } else {
            _backgroundHits += 1
        }
        return values[path] ?? false
    }

    var mainThreadHits: Int {
        lock.lock()
        defer { lock.unlock() }
        return _mainThreadHits
    }

    var backgroundHits: Int {
        lock.lock()
        defer { lock.unlock() }
        return _backgroundHits
    }
}

private final class LockedHostIdentityValue: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LocalHostIdentity.ResolvedBaseValues

    init(_ initial: LocalHostIdentity.ResolvedBaseValues) {
        self.value = initial
    }

    func get() -> LocalHostIdentity.ResolvedBaseValues {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ next: LocalHostIdentity.ResolvedBaseValues) {
        lock.lock()
        value = next
        lock.unlock()
    }
}

@Suite("Sidebar Async Path Cache & Stale-While-Revalidate Host Identity", .serialized)
struct SidebarAsyncCacheTests {

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @MainActor
    @Test("100 sidebarFilter rebuilds with 20 bookmarks and expired host cache run zero main-thread I/O probes")
    func sidebarFilterRebuildBenchmarkAndNoMainThreadIO() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-async-path-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hostCounter = LockedTestCounter()
        LocalHostIdentity.setBaseIdentityResolverForTesting {
            hostCounter.record(isMainThread: Thread.isMainThread)
            return LocalHostIdentity.ResolvedBaseValues(
                hostNames: ["localhost", "bench-mac", "bench-mac.local"],
                localDNSLabel: "bench-mac",
                interfaceIPs: ["127.0.0.1", "::1", "198.51.100.20"]
            )
        }
        LocalHostIdentity.invalidateCache()
        defer {
            LocalHostIdentity.setBaseIdentityResolverForTesting(nil)
            LocalHostIdentity.invalidateCache()
        }

        var initial = UserSettings()
        for index in 0..<20 {
            let path = dir.appendingPathComponent("Bookmark-\(index)").path
            initial.bookmarks.append(SavedBookmark(title: "Bookmark \(index)", path: path))
        }

        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let probeMap = LockedPathAvailabilityMap()
        appState.pathExistsProbeForTesting = { path in
            probeMap.probe(path, isMainThread: Thread.isMainThread)
        }

        // Force expired host identity and clear path cache before running 100 filter updates.
        LocalHostIdentity.expireCacheForTesting()

        let start = CFAbsoluteTimeGetCurrent()
        for idx in 0..<100 {
            appState.sidebarFilter = idx.isMultiple(of: 2) ? "Bookmark" : "Bookmark \(idx % 20)"
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(probeMap.mainThreadHits == 0, "rebuildSidebarNodes must never probe paths synchronously on @MainActor")
        #expect(hostCounter.mainThreadCount == 0, "LocalHostIdentity.current must never resolve system/DNS lookups on @MainActor")
        #expect(elapsed < 1.0, "100 in-memory sidebarFilter rebuilds took unexpectedly long: \(elapsed)s")
    }

    @MainActor
    @Test("Background path probes detect missing and restored bookmarks/recents and prune removed entries")
    func backgroundPathProbesUpdateAvailabilityAndPrune() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-async-path-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookmarkURL = dir.appendingPathComponent("ProjectAlpha", isDirectory: true)
        let recentURL = dir.appendingPathComponent("RecentBeta", isDirectory: true)
        let probeMap = LockedPathAvailabilityMap([
            bookmarkURL.path: false,
            recentURL.path: false,
        ])

        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )
        appState.pathExistsProbeForTesting = { path in
            probeMap.probe(path, isMainThread: Thread.isMainThread)
        }

        appState.addBookmark(url: bookmarkURL)
        appState.recordRecentLocation(recentURL)

        let bookmarkID = try #require(appState.settings.bookmarks.first(where: { $0.path == bookmarkURL.path })?.id)

        // Wait for background probes to mark both missing paths as unavailable.
        let becameUnavailable = await waitUntil {
            let allNodes = appState.sidebarNodes.flatMap(\.children)
            let bmNode = allNodes.first(where: { $0.bookmarkID == bookmarkID })
            let recentNode = allNodes.first(where: { $0.kind == .recent && $0.path == recentURL.path })
            return bmNode?.isUnavailable == true && recentNode?.isUnavailable == true
        }
        #expect(becameUnavailable == true)
        #expect(probeMap.mainThreadHits == 0)
        #expect(probeMap.backgroundHits >= 2)

        // Restore both paths and trigger a forced refresh.
        probeMap.set(bookmarkURL.path, available: true)
        probeMap.set(recentURL.path, available: true)
        appState.refreshPathAvailabilityAsync(force: true)

        let becameAvailable = await waitUntil {
            let allNodes = appState.sidebarNodes.flatMap(\.children)
            let bmNode = allNodes.first(where: { $0.bookmarkID == bookmarkID })
            let recentNode = allNodes.first(where: { $0.kind == .recent && $0.path == recentURL.path })
            return bmNode?.isUnavailable == false && recentNode?.isUnavailable == false
        }
        #expect(becameAvailable == true)
        #expect(probeMap.mainThreadHits == 0)

        // Removing the bookmark prunes its path from cachedPathExists.
        appState.removeBookmark(id: bookmarkID)
        #expect(appState.cachedPathExistsForTesting[bookmarkURL.path] == nil)
    }

    @MainActor
    @Test("LocalHostIdentity stale-while-revalidate returns immediately and updates AppState when host identity changes")
    func localHostIdentityStaleWhileRevalidateAndNotification() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-host-swr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let resolverCounter = LockedTestCounter()
        let resolvedBox = LockedHostIdentityValue(
            LocalHostIdentity.ResolvedBaseValues(
                hostNames: ["localhost", "swr-mac", "swr-mac.local"],
                localDNSLabel: "swr-mac",
                interfaceIPs: ["127.0.0.1", "::1", "198.51.100.77"]
            )
        )
        LocalHostIdentity.setBaseIdentityResolverForTesting {
            resolverCounter.record(isMainThread: Thread.isMainThread)
            return resolvedBox.get()
        }
        LocalHostIdentity.invalidateCache()
        defer {
            LocalHostIdentity.setBaseIdentityResolverForTesting(nil)
            LocalHostIdentity.invalidateCache()
        }

        // 1. Cold cache returns fast in-memory fallback immediately without blocking main thread.
        let coldSnapshot = LocalHostIdentity.current()
        #expect(resolverCounter.mainThreadCount == 0)
        #expect(coldSnapshot.interfaceIPs.contains("127.0.0.1"))
        #expect(!coldSnapshot.interfaceIPs.contains("198.51.100.77"))

        // Wait for background refresh to populate full identity.
        let populated = await waitUntil {
            LocalHostIdentity.current().interfaceIPs.contains("198.51.100.77")
        }
        #expect(populated == true)
        #expect(resolverCounter.mainThreadCount == 0)

        // 2. Wire AppState with a saved server targeting the new IP that will appear on the next refresh.
        var initial = UserSettings()
        initial.showRemoteLocations = true
        let targetServer = ServerConnectionConfig(name: "Dynamic Local NIC", kind: .ssh, host: "198.51.100.88")
        initial.savedServers = [targetServer]

        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let beforeNode = appState.sidebarNodes.flatMap(\.children).first(where: { $0.serverID == targetServer.id })
        #expect(beforeNode?.isLocalMachine == false)

        // 3. Expire cache, update resolver to return 198.51.100.88, and verify stale-while-revalidate.
        resolvedBox.set(
            LocalHostIdentity.ResolvedBaseValues(
                hostNames: ["localhost", "swr-mac", "swr-mac.local"],
                localDNSLabel: "swr-mac",
                interfaceIPs: ["127.0.0.1", "::1", "198.51.100.88"]
            )
        )
        LocalHostIdentity.expireCacheForTesting()

        let staleSnapshot = LocalHostIdentity.current()
        #expect(resolverCounter.mainThreadCount == 0)
        #expect(staleSnapshot.interfaceIPs.contains("198.51.100.77"))

        // Background refresh notifies AppState to rebuild sidebar and reclassify the server as local.
        let updatedClassification = await waitUntil {
            let node = appState.sidebarNodes.flatMap(\.children).first(where: { $0.serverID == targetServer.id })
            return node?.isLocalMachine == true
        }
        #expect(updatedClassification == true)
        #expect(resolverCounter.mainThreadCount == 0)
    }

    @MainActor
    @Test("SidebarView debounces rapid typing when debounce interval is enabled while keeping direct sidebarFilter synchronous")
    func sidebarViewFilterDebouncing() async {
        let state = AppState.shared
        let origFilter = state.sidebarFilter
        defer { state.sidebarFilter = origFilter }

        state.sidebarFilter = ""

        // Programmatic assignment stays synchronous.
        state.sidebarFilter = "文稿"
        #expect(state.sidebarFilter == "文稿")
        #expect(state.sidebarNodes.flatMap(\.children).contains(where: { $0.id == "loc-docs" }))
        state.sidebarFilter = ""

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 360))
        sidebar.openSearchFromTriggerForTesting()
        sidebar.searchDebounceInterval = 0.05

        var appliedSearchValues: [String] = []
        sidebar.onSearch = { query, _ in
            appliedSearchValues.append(query)
        }

        let field = sidebar.searchFieldForTesting
        field.stringValue = "下"
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.stringValue = "下载"
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))

        // Debounced: onSearch has not fired synchronously for every intermediate keystroke.
        #expect(appliedSearchValues.isEmpty)

        let debouncedApplied = await waitUntil(timeout: 0.5) {
            appliedSearchValues.last == "下载"
        }
        #expect(debouncedApplied == true)
        #expect(appliedSearchValues == ["下载"])
    }

    @MainActor
    @Test("refreshVolumesAndCloudsAsync populates cachedVolumeInfos and rebuilds sidebar volume nodes")
    func refreshVolumesAndCloudsPopulatesVolumeInfosAndSidebarNodes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-volume-refresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var initial = UserSettings()
        initial.showVolumesSection = true
        let appState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        appState.cachedVolumeInfos = []
        appState.rebuildSidebarNodes()
        #expect(appState.cachedVolumeInfos.isEmpty)
        #expect(appState.sidebarNodes.flatMap(\.children).filter { $0.kind == .volume }.isEmpty)

        appState.refreshVolumesAndCloudsAsync(force: true)

        let populated = await waitUntil(timeout: 3.0) {
            !appState.cachedVolumeInfos.isEmpty
                && appState.sidebarNodes.flatMap(\.children).contains(where: { $0.kind == .volume && $0.path == "/" })
        }
        #expect(populated == true)
        #expect(appState.cachedVolumeInfos.contains(where: { $0.isStartupDisk && $0.url.path == "/" }))
        #expect(appState.cachedPathExistsForTesting["/"] == true)
    }
}
