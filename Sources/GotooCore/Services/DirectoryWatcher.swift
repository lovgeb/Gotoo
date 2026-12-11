import Foundation

/// 基于 DispatchSourceFileSystemObject 的轻量目录变更监听，带防抖合并。
@MainActor
public final class DirectoryWatcher {

    private final class RuntimeState: @unchecked Sendable {
        private let lock = NSLock()
        private var source: DispatchSourceFileSystemObject?
        private var debounceWork: DispatchWorkItem?
        private var generation: UInt64 = 0

        var hasActiveSource: Bool {
            lock.withLock { source != nil }
        }

        var currentGeneration: UInt64 {
            lock.withLock { generation }
        }

        func installSource(_ newSource: DispatchSourceFileSystemObject) -> UInt64 {
            lock.withLock {
                source = newSource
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

        func cancelAndBumpGeneration() {
            let (oldWork, oldSource): (DispatchWorkItem?, DispatchSourceFileSystemObject?) = lock.withLock {
                generation &+= 1
                let w = debounceWork
                let s = source
                debounceWork = nil
                source = nil
                return (w, s)
            }
            oldWork?.cancel()
            oldSource?.cancel()
        }
    }

    private let state = RuntimeState()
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

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: DispatchQueue.main
        )
        let token = state.installSource(src)
        src.setEventHandler { [weak self, weak src] in
            guard let self, self.state.currentGeneration == token else { return }
            let flags = src?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.rearmAfterRecreate(expectedGeneration: token)
            }
            self.scheduleNotification(expectedGeneration: token)
        }
        src.setCancelHandler { [descriptor] in
            close(descriptor)
        }
        src.resume()
    }

    public func stop() {
        watchedURL = nil
        state.cancelAndBumpGeneration()
    }

    private func rearmAfterRecreate(expectedGeneration: UInt64) {
        guard let targetURL = watchedURL else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self,
                  self.state.currentGeneration == expectedGeneration,
                  self.watchedURL?.standardizedFileURL.path == targetURL.standardizedFileURL.path else { return }
            if FileManager.default.fileExists(atPath: targetURL.path) {
                self.stop()
                self.watch(url: targetURL)
            }
        }
    }

    private func scheduleNotification(expectedGeneration: UInt64) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state.currentGeneration == expectedGeneration else { return }
            self.onChange?()
        }
        guard state.replaceDebounceWork(work, expectedGeneration: expectedGeneration) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}
