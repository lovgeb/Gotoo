import Foundation
import Testing
@testable import GotooCore

@Suite("FileSystemWatchRuntime Tests")
struct FileSystemWatchRuntimeTests {

    private func makeTempFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-fs-watch-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("watched.txt")
        try Data("seed".utf8).write(to: file)
        return file
    }

    private func makeFileSource(
        at url: URL,
        queue: DispatchQueue,
        onCancel: @escaping @Sendable () -> Void
    ) throws -> DispatchSourceFileSystemObject {
        let fd = open(url.path, O_EVTONLY)
        try #require(fd >= 0)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        source.setCancelHandler {
            close(fd)
            onCancel()
        }
        return source
    }

    @Test("installSource defensively cancels prior dispatch source and updates watchedPath")
    func installSourceCancelsPriorSource() throws {
        let file = try makeTempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let queue = DispatchQueue(label: "com.gotoo.tests.fs-watch-runtime.install", qos: .utility)
        let runtime = FileSystemWatchRuntime()
        let firstCanceled = DispatchSemaphore(value: 0)
        let secondCanceled = DispatchSemaphore(value: 0)

        let source1 = try makeFileSource(at: file, queue: queue) {
            firstCanceled.signal()
        }
        let source2 = try makeFileSource(at: file, queue: queue) {
            secondCanceled.signal()
        }

        let token1 = runtime.installSource(source1, watchedPath: "/tmp/path-a")
        source1.resume()
        #expect(runtime.hasActiveSource)
        #expect(token1 == runtime.currentGeneration)
        #expect(runtime.matches(generation: token1, watchedPath: "/tmp/path-a"))
        #expect(!runtime.matches(generation: token1, watchedPath: "/tmp/path-b"))

        let token2 = runtime.installSource(source2, watchedPath: "/tmp/path-b")
        source2.resume()
        #expect(token2 == token1)
        #expect(source1.isCancelled)
        #expect(!source2.isCancelled)
        #expect(firstCanceled.wait(timeout: .now() + 2) == .success)
        #expect(runtime.hasActiveSource)
        #expect(runtime.matches(generation: token2, watchedPath: "/tmp/path-b"))
        #expect(!runtime.matches(generation: token2, watchedPath: "/tmp/path-a"))

        runtime.cancelAndBumpGeneration()
        #expect(secondCanceled.wait(timeout: .now() + 2) == .success)
    }

    @Test("cancelAndBumpGeneration invalidates generation and cancels source and pending work")
    func cancelAndBumpGenerationInvalidatesState() throws {
        let file = try makeTempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let queue = DispatchQueue(label: "com.gotoo.tests.fs-watch-runtime.cancel", qos: .utility)
        let runtime = FileSystemWatchRuntime()
        let sourceCanceled = DispatchSemaphore(value: 0)

        let source = try makeFileSource(at: file, queue: queue) {
            sourceCanceled.signal()
        }
        let token = runtime.installSource(source, watchedPath: file.path)
        source.resume()

        let debounceWork = DispatchWorkItem {}
        let rearmWork = DispatchWorkItem {}
        #expect(runtime.replaceDebounceWork(debounceWork, expectedGeneration: token))
        #expect(runtime.replaceRearmWork(rearmWork, expectedGeneration: token))

        runtime.cancelAndBumpGeneration()

        #expect(!runtime.hasActiveSource)
        #expect(runtime.currentGeneration == token &+ 1)
        #expect(!runtime.matches(generation: token, watchedPath: file.path))
        #expect(source.isCancelled)
        #expect(debounceWork.isCancelled)
        #expect(rearmWork.isCancelled)
        #expect(sourceCanceled.wait(timeout: .now() + 2) == .success)

        // Stale generation tokens are rejected after cancellation.
        #expect(!runtime.replaceDebounceWork(DispatchWorkItem {}, expectedGeneration: token))
        #expect(!runtime.replaceRearmWork(DispatchWorkItem {}, expectedGeneration: token))
    }

    @Test("replaceSourcePreservingDebounce keeps pending debounce work and rejects stale generations")
    func replaceSourcePreservingDebounceBehavior() throws {
        let file = try makeTempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let queue = DispatchQueue(label: "com.gotoo.tests.fs-watch-runtime.replace", qos: .utility)
        let runtime = FileSystemWatchRuntime()
        let firstCanceled = DispatchSemaphore(value: 0)
        let secondCanceled = DispatchSemaphore(value: 0)
        let staleCanceled = DispatchSemaphore(value: 0)

        let source1 = try makeFileSource(at: file, queue: queue) {
            firstCanceled.signal()
        }
        let token = runtime.installSource(source1, watchedPath: file.path)
        source1.resume()

        let pendingDebounce = DispatchWorkItem {}
        #expect(runtime.replaceDebounceWork(pendingDebounce, expectedGeneration: token))

        let source2 = try makeFileSource(at: file, queue: queue) {
            secondCanceled.signal()
        }
        #expect(runtime.replaceSourcePreservingDebounce(source2, expectedGeneration: token))
        source2.resume()

        #expect(source1.isCancelled)
        #expect(firstCanceled.wait(timeout: .now() + 2) == .success)
        #expect(!source2.isCancelled)
        #expect(!pendingDebounce.isCancelled)
        #expect(runtime.hasActiveSource)
        #expect(runtime.matches(generation: token, watchedPath: file.path))

        // Bumping generation cancels source2 and pendingDebounce, then rejects a stale replacement.
        runtime.cancelAndBumpGeneration()
        #expect(secondCanceled.wait(timeout: .now() + 2) == .success)
        #expect(pendingDebounce.isCancelled)

        let staleSource = try makeFileSource(at: file, queue: queue) {
            staleCanceled.signal()
        }
        #expect(!runtime.replaceSourcePreservingDebounce(staleSource, expectedGeneration: token))
        #expect(staleSource.isCancelled)
        #expect(!runtime.hasActiveSource)
        staleSource.resume()
        #expect(staleCanceled.wait(timeout: .now() + 2) == .success)
    }

    @Test("replaceDebounceWork and replaceRearmWork cancel superseded work items")
    func replaceWorkCancelsPreviousWork() {
        let runtime = FileSystemWatchRuntime()
        let token = runtime.currentGeneration

        let debounce1 = DispatchWorkItem {}
        let debounce2 = DispatchWorkItem {}
        #expect(runtime.replaceDebounceWork(debounce1, expectedGeneration: token))
        #expect(runtime.replaceDebounceWork(debounce2, expectedGeneration: token))
        #expect(debounce1.isCancelled)
        #expect(!debounce2.isCancelled)

        let rearm1 = DispatchWorkItem {}
        let rearm2 = DispatchWorkItem {}
        #expect(runtime.replaceRearmWork(rearm1, expectedGeneration: token))
        #expect(runtime.replaceRearmWork(rearm2, expectedGeneration: token))
        #expect(rearm1.isCancelled)
        #expect(!rearm2.isCancelled)

        runtime.cancelAndBumpGeneration()
        #expect(debounce2.isCancelled)
        #expect(rearm2.isCancelled)
    }
}
