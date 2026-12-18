import Darwin
import Foundation

public enum RemoteEditTarget: Sendable {
    case sftp(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case webdav(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case ftp(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    )
    case cloud(
        account: CloudDriveAccount,
        parentFolderID: String,
        filename: String,
        mimeType: String?
    )
}

public struct RemoteEditSession: Sendable {
    public let id: UUID
    public let paneID: UUID
    public let localURL: URL
    public let displayName: String
    public let target: RemoteEditTarget
    public let isCachedInRemotePreviewCache: Bool

    public init(
        id: UUID = UUID(),
        paneID: UUID,
        localURL: URL,
        displayName: String,
        target: RemoteEditTarget,
        isCachedInRemotePreviewCache: Bool
    ) {
        self.id = id
        self.paneID = paneID
        self.localURL = localURL.standardizedFileURL
        self.displayName = displayName
        self.target = target
        self.isCachedInRemotePreviewCache = isCachedInRemotePreviewCache
    }
}

/// 基于 `DispatchSourceFileSystemObject` 的远程文件编辑回传监听器：
/// 支持防抖合并、外部编辑器原子替换（rename/delete）自动重挂，以及窗格/应用退出清理。
@MainActor
public final class RemoteEditSessionWatcher {
    public static let shared = RemoteEditSessionWatcher()

    private struct FileFingerprint: Equatable, Sendable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64

        static func capture(atPath path: String) -> FileFingerprint? {
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            #if canImport(Darwin)
                let sec = st.st_mtimespec.tv_sec
                let nsec = st.st_mtimespec.tv_nsec
            #else
                let sec = st.st_mtim.tv_sec
                let nsec = st.st_mtim.tv_nsec
            #endif
            return FileFingerprint(
                mtimeSec: sec,
                mtimeNsec: nsec,
                size: Int64(st.st_size),
                inode: UInt64(st.st_ino)
            )
        }
    }

    private final class WatchRuntimeState: @unchecked Sendable {
        private let lock = NSLock()
        private var source: DispatchSourceFileSystemObject?
        private var debounceWork: DispatchWorkItem?
        private var rearmWork: DispatchWorkItem?
        private var generation: UInt64 = 0

        var hasActiveSource: Bool {
            lock.withLock { source != nil }
        }

        var currentGeneration: UInt64 {
            lock.withLock { generation }
        }

        func installSource(_ newSource: DispatchSourceFileSystemObject) -> UInt64 {
            let previous: DispatchSourceFileSystemObject? = lock.withLock {
                let old = source
                source = newSource
                return old
            }
            previous?.cancel()
            return currentGeneration
        }

        func replaceSourcePreservingDebounce(
            _ newSource: DispatchSourceFileSystemObject,
            expectedGeneration: UInt64
        ) -> Bool {
            let (accepted, previous): (Bool, DispatchSourceFileSystemObject?) = lock.withLock {
                guard generation == expectedGeneration else { return (false, nil) }
                let old = source
                source = newSource
                return (true, old)
            }
            if accepted {
                previous?.cancel()
            } else {
                newSource.cancel()
            }
            return accepted
        }

        func replaceDebounceWork(_ work: DispatchWorkItem, expectedGeneration: UInt64) -> Bool {
            let (accepted, previous): (Bool, DispatchWorkItem?) = lock.withLock {
                guard generation == expectedGeneration else { return (false, nil) }
                let old = debounceWork
                debounceWork = work
                return (true, old)
            }
            previous?.cancel()
            return accepted
        }

        func replaceRearmWork(_ work: DispatchWorkItem, expectedGeneration: UInt64) -> Bool {
            let (accepted, previous): (Bool, DispatchWorkItem?) = lock.withLock {
                guard generation == expectedGeneration else { return (false, nil) }
                let old = rearmWork
                rearmWork = work
                return (true, old)
            }
            previous?.cancel()
            return accepted
        }

        func cancelAndBumpGeneration() {
            let (oldDebounce, oldRearm, oldSource):
                (
                    DispatchWorkItem?,
                    DispatchWorkItem?,
                    DispatchSourceFileSystemObject?
                ) = lock.withLock {
                    generation &+= 1
                    let d = debounceWork
                    let r = rearmWork
                    let s = source
                    debounceWork = nil
                    rearmWork = nil
                    source = nil
                    return (d, r, s)
                }
            oldDebounce?.cancel()
            oldRearm?.cancel()
            oldSource?.cancel()
        }
    }

    private final class RuntimeStateRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [String: WatchRuntimeState] = [:]

        func set(_ state: WatchRuntimeState, forPath path: String) {
            let previous: WatchRuntimeState? = lock.withLock {
                let old = states[path]
                states[path] = state
                return old
            }
            previous?.cancelAndBumpGeneration()
        }

        func remove(forPath path: String) {
            let removed: WatchRuntimeState? = lock.withLock {
                states.removeValue(forKey: path)
            }
            removed?.cancelAndBumpGeneration()
        }

        func cancelAll() {
            let all: [WatchRuntimeState] = lock.withLock {
                let values = Array(states.values)
                states.removeAll()
                return values
            }
            for state in all {
                state.cancelAndBumpGeneration()
            }
        }
    }

    private final class WatchedEntry {
        let session: RemoteEditSession
        let runtimeState = WatchRuntimeState()
        var lastFingerprint: FileFingerprint?

        init(session: RemoteEditSession, initialFingerprint: FileFingerprint?) {
            self.session = session
            self.lastFingerprint = initialFingerprint
        }
    }

    private let queue = DispatchQueue(label: "com.gotoo.remote-edit-watcher", qos: .utility)
    private let previewCache: RemotePreviewCache
    private let stateRegistry = RuntimeStateRegistry()
    public let debounceInterval: TimeInterval
    public let rearmDelay: TimeInterval
    private var entriesByPath: [String: WatchedEntry] = [:]

    public var onSaveDetected: ((RemoteEditSession) -> Void)?

    public init(
        previewCache: RemotePreviewCache = .shared,
        debounceInterval: TimeInterval = 0.45,
        rearmDelay: TimeInterval = 0.2
    ) {
        self.previewCache = previewCache
        self.debounceInterval = max(0.05, debounceInterval)
        self.rearmDelay = max(0.05, rearmDelay)
    }

    deinit {
        stateRegistry.cancelAll()
    }

    public var activeSessionCount: Int {
        entriesByPath.count
    }

    public var trackedPaneIDs: Set<UUID> {
        Set(entriesByPath.values.map(\.session.paneID))
    }

    public func isWatching(url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return entriesByPath[path]?.runtimeState.hasActiveSource == true
    }

    public func register(session: RemoteEditSession) {
        let targetURL = session.localURL.standardizedFileURL
        let targetPath = targetURL.path
        stopSession(for: targetURL)

        let descriptor = open(targetPath, O_EVTONLY)
        guard descriptor >= 0 else { return }

        if session.isCachedInRemotePreviewCache {
            previewCache.pinForEditSession(fileURL: targetURL)
        }

        let initialFP = FileFingerprint.capture(atPath: targetPath)
        let watched = WatchedEntry(session: session, initialFingerprint: initialFP)
        entriesByPath[targetPath] = watched
        stateRegistry.set(watched.runtimeState, forPath: targetPath)

        let runtimeState = watched.runtimeState
        let token = runtimeState.currentGeneration
        let src = Self.makeWatchSource(
            descriptor: descriptor,
            targetURL: targetURL,
            runtimeState: runtimeState,
            token: token,
            queue: queue,
            debounceInterval: debounceInterval,
            rearmDelay: rearmDelay,
            onRearm: { [weak self] expectedToken in
                Task { @MainActor [weak self] in
                    self?.rearmEntry(atPath: targetPath, expectedToken: expectedToken)
                }
            },
            onTrigger: { [weak self] expectedToken in
                Task { @MainActor [weak self] in
                    self?.handleDebouncedSave(atPath: targetPath, expectedToken: expectedToken)
                }
            }
        )
        _ = runtimeState.installSource(src)
        src.resume()
    }

    public func stopSession(for localURL: URL) {
        let path = localURL.standardizedFileURL.path
        guard let existing = entriesByPath.removeValue(forKey: path) else { return }
        stateRegistry.remove(forPath: path)
        existing.runtimeState.cancelAndBumpGeneration()
        if existing.session.isCachedInRemotePreviewCache {
            previewCache.unpinEditSession(fileURL: existing.session.localURL)
        }
    }

    public func stopSessions(forPane paneID: UUID) {
        let matchingPaths = entriesByPath.compactMap { entry -> String? in
            entry.value.session.paneID == paneID ? entry.key : nil
        }
        for path in matchingPaths {
            if let removed = entriesByPath.removeValue(forKey: path) {
                stateRegistry.remove(forPath: path)
                removed.runtimeState.cancelAndBumpGeneration()
                if removed.session.isCachedInRemotePreviewCache {
                    previewCache.unpinEditSession(fileURL: removed.session.localURL)
                }
            }
        }
    }

    public func stopAll() {
        let allEntries = Array(entriesByPath.values)
        entriesByPath.removeAll()
        stateRegistry.cancelAll()
        for entry in allEntries {
            entry.runtimeState.cancelAndBumpGeneration()
            if entry.session.isCachedInRemotePreviewCache {
                previewCache.unpinEditSession(fileURL: entry.session.localURL)
            }
        }
    }

    private func rearmEntry(atPath targetPath: String, expectedToken: UInt64) {
        guard let watched = entriesByPath[targetPath],
            watched.runtimeState.currentGeneration == expectedToken
        else {
            return
        }
        let targetURL = watched.session.localURL
        let descriptor = open(targetPath, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let runtimeState = watched.runtimeState
        let src = Self.makeWatchSource(
            descriptor: descriptor,
            targetURL: targetURL,
            runtimeState: runtimeState,
            token: expectedToken,
            queue: queue,
            debounceInterval: debounceInterval,
            rearmDelay: rearmDelay,
            onRearm: { [weak self] token in
                Task { @MainActor [weak self] in
                    self?.rearmEntry(atPath: targetPath, expectedToken: token)
                }
            },
            onTrigger: { [weak self] token in
                Task { @MainActor [weak self] in
                    self?.handleDebouncedSave(atPath: targetPath, expectedToken: token)
                }
            }
        )
        if runtimeState.replaceSourcePreservingDebounce(src, expectedGeneration: expectedToken) {
            src.resume()
        }
    }

    private func handleDebouncedSave(atPath targetPath: String, expectedToken: UInt64) {
        guard let watched = entriesByPath[targetPath],
            watched.runtimeState.currentGeneration == expectedToken
        else {
            return
        }
        guard FileManager.default.fileExists(atPath: targetPath),
            let currentFP = FileFingerprint.capture(atPath: targetPath)
        else {
            return
        }
        if watched.lastFingerprint == currentFP {
            return
        }
        watched.lastFingerprint = currentFP
        onSaveDetected?(watched.session)
    }

    private nonisolated static func makeWatchSource(
        descriptor: Int32,
        targetURL: URL,
        runtimeState: WatchRuntimeState,
        token: UInt64,
        queue: DispatchQueue,
        debounceInterval: TimeInterval,
        rearmDelay: TimeInterval,
        onRearm: @escaping @Sendable (UInt64) -> Void,
        onTrigger: @escaping @Sendable (UInt64) -> Void
    ) -> DispatchSourceFileSystemObject {
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak src] in
            guard runtimeState.currentGeneration == token else { return }
            let flags = src?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                let rearmItem = DispatchWorkItem {
                    guard runtimeState.currentGeneration == token else { return }
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        onRearm(token)
                    }
                }
                if runtimeState.replaceRearmWork(rearmItem, expectedGeneration: token) {
                    queue.asyncAfter(deadline: .now() + rearmDelay, execute: rearmItem)
                }
            }
            let debounceItem = DispatchWorkItem {
                guard runtimeState.currentGeneration == token else { return }
                onTrigger(token)
            }
            if runtimeState.replaceDebounceWork(debounceItem, expectedGeneration: token) {
                queue.asyncAfter(deadline: .now() + debounceInterval, execute: debounceItem)
            }
        }
        src.setCancelHandler {
            close(descriptor)
        }
        return src
    }
}
