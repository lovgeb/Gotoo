import Foundation
import os

internal final class FileSystemWatchRuntime: Sendable {
    private struct State {
        var source: DispatchSourceFileSystemObject?
        var debounceWork: DispatchWorkItem?
        var rearmWork: DispatchWorkItem?
        var watchedPath: String?
        var generation: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var hasActiveSource: Bool {
        state.withLockUnchecked { $0.source != nil }
    }

    var currentGeneration: UInt64 {
        state.withLockUnchecked { $0.generation }
    }

    func matches(generation expectedGeneration: UInt64, watchedPath expectedPath: String) -> Bool {
        state.withLockUnchecked { state in
            state.generation == expectedGeneration && state.watchedPath == expectedPath
        }
    }

    func installSource(_ newSource: DispatchSourceFileSystemObject, watchedPath path: String? = nil) -> UInt64 {
        let (previous, currentToken): (DispatchSourceFileSystemObject?, UInt64) = state.withLockUnchecked { state in
            let old = state.source
            state.source = newSource
            state.watchedPath = path
            return (old, state.generation)
        }
        previous?.cancel()
        return currentToken
    }

    func replaceSourcePreservingDebounce(
        _ newSource: DispatchSourceFileSystemObject,
        expectedGeneration: UInt64
    ) -> Bool {
        let (accepted, previous): (Bool, DispatchSourceFileSystemObject?) = state.withLockUnchecked { state in
            guard state.generation == expectedGeneration else { return (false, nil) }
            let old = state.source
            state.source = newSource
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
        let (accepted, previous): (Bool, DispatchWorkItem?) = state.withLockUnchecked { state in
            guard state.generation == expectedGeneration else { return (false, nil) }
            let old = state.debounceWork
            state.debounceWork = work
            return (true, old)
        }
        previous?.cancel()
        return accepted
    }

    func replaceRearmWork(_ work: DispatchWorkItem, expectedGeneration: UInt64) -> Bool {
        let (accepted, previous): (Bool, DispatchWorkItem?) = state.withLockUnchecked { state in
            guard state.generation == expectedGeneration else { return (false, nil) }
            let old = state.rearmWork
            state.rearmWork = work
            return (true, old)
        }
        previous?.cancel()
        return accepted
    }

    func cancelAndBumpGeneration() {
        let (oldDebounce, oldRearm, oldSource): (DispatchWorkItem?, DispatchWorkItem?, DispatchSourceFileSystemObject?) = state.withLockUnchecked { state in
            state.generation &+= 1
            let d = state.debounceWork
            let r = state.rearmWork
            let s = state.source
            state.debounceWork = nil
            state.rearmWork = nil
            state.source = nil
            state.watchedPath = nil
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
