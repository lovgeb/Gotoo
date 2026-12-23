import Foundation

internal final class FileSystemWatchRuntime: @unchecked Sendable {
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

    func installSource(_ newSource: DispatchSourceFileSystemObject, watchedPath path: String? = nil) -> UInt64 {
        let (previous, currentToken): (DispatchSourceFileSystemObject?, UInt64) = lock.withLock {
            let old = source
            source = newSource
            watchedPath = path
            return (old, generation)
        }
        previous?.cancel()
        return currentToken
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

    nonisolated static func makeWatchSource(
        descriptor: Int32,
        targetURL: URL,
        runtimeState: FileSystemWatchRuntime,
        token: UInt64,
        expectedWatchedPath: String? = nil,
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
                    if let expectedWatchedPath {
                        guard runtimeState.matches(generation: token, watchedPath: expectedWatchedPath) else { return }
                    } else {
                        guard runtimeState.currentGeneration == token else { return }
                    }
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
