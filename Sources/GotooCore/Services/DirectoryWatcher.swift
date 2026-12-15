import Foundation

/// 基于 DispatchSourceFileSystemObject 的轻量目录变更监听，带防抖合并。
@MainActor
public final class DirectoryWatcher {

    private final class RuntimeState: @unchecked Sendable {
        private let lock = NSLock()
        private var source: DispatchSourceFileSystemObject?
        private var debounceWork: DispatchWorkItem?
        private var rearmWork: DispatchWorkItem?
        private var watchedPath: String?
        private var generation: UInt64 = 0

        var hasActiveSource: Bool {
            lock.withLock { source != nil }
        }

        var currentGeneration: UInt64 {
            lock.withLock { generation }
        }

        func matches(generation expectedGeneration: UInt64, watchedPath expectedPath: String) -> Bool {
            lock.withLock {
                generation == expectedGeneration && watchedPath == expectedPath
            }
        }

        func installSource(_ newSource: DispatchSourceFileSystemObject, watchedPath path: String) -> UInt64 {
            lock.withLock {
                source = newSource
                watchedPath = path
                return generation
            }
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
            let (oldDebounce, oldRearm, oldSource): (DispatchWorkItem?, DispatchWorkItem?, DispatchSourceFileSystemObject?) = lock.withLock {
                generation &+= 1
                let d = debounceWork
                let r = rearmWork
                let s = source
                debounceWork = nil
                rearmWork = nil
                source = nil
                watchedPath = nil
                return (d, r, s)
            }
            oldDebounce?.cancel()
            oldRearm?.cancel()
            oldSource?.cancel()
        }
    }

    private let state = RuntimeState()
    private let queue = DispatchQueue(label: "com.gotoo.directory-watcher", qos: .utility)
    private(set) var watchedURL: URL?

    public var isWatching: Bool { state.hasActiveSource }
    public var onChange: (() -> Void)?

    public init() {}

    deinit {
        state.cancelAndBumpGeneration()
    }

    public func watch(url: URL?) {
        if watchedURL?.standardizedFileURL.path == url?.standardizedFileURL.path, state.hasActiveSource {
            return
        }
        stop()
        guard let url, url.isFileURL else { return }

        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        watchedURL = url
        let targetURL = url
        let targetPath = url.standardizedFileURL.path
        let runtimeState = state
        let watcherQueue = queue

        let src = Self.makeWatchSource(
            descriptor: descriptor,
            targetURL: targetURL,
            targetPath: targetPath,
            runtimeState: runtimeState,
            queue: watcherQueue,
            onRearm: { [weak self] token in
                Task { @MainActor [weak self] in
                    guard let self,
                        self.state.matches(generation: token, watchedPath: targetPath),
                        self.watchedURL?.standardizedFileURL.path == targetPath
                    else { return }
                    self.stop()
                    self.watch(url: targetURL)
                }
            },
            onTrigger: { [weak self] token in
                Task { @MainActor [weak self] in
                    guard let self, self.state.currentGeneration == token else { return }
                    self.onChange?()
                }
            }
        )
        src.resume()
    }

    private nonisolated static func makeWatchSource(
        descriptor: Int32,
        targetURL: URL,
        targetPath: String,
        runtimeState: RuntimeState,
        queue: DispatchQueue,
        onRearm: @escaping @Sendable (UInt64) -> Void,
        onTrigger: @escaping @Sendable (UInt64) -> Void
    ) -> DispatchSourceFileSystemObject {
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        let token = runtimeState.installSource(src, watchedPath: targetPath)
        src.setEventHandler { [weak src] in
            guard runtimeState.currentGeneration == token else { return }
            let flags = src?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                let rearmItem = DispatchWorkItem {
                    guard runtimeState.matches(generation: token, watchedPath: targetPath) else { return }
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        onRearm(token)
                    }
                }
                if runtimeState.replaceRearmWork(rearmItem, expectedGeneration: token) {
                    queue.asyncAfter(deadline: .now() + 0.25, execute: rearmItem)
                }
            }
            let debounceItem = DispatchWorkItem {
                guard runtimeState.currentGeneration == token else { return }
                onTrigger(token)
            }
            if runtimeState.replaceDebounceWork(debounceItem, expectedGeneration: token) {
                queue.asyncAfter(deadline: .now() + 0.18, execute: debounceItem)
            }
        }
        src.setCancelHandler {
            close(descriptor)
        }
        return src
    }

    public func stop() {
        watchedURL = nil
        state.cancelAndBumpGeneration()
    }
}
