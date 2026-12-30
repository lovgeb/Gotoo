import Foundation
import os
import Testing
@testable import GotooCore

private final class SyncGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }

    @discardableResult
    func wait(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !isOpen {
            if !condition.wait(until: deadline) {
                return isOpen
            }
        }
        return true
    }
}

@Suite("FolderSync BlockingIOExecutor Offload")
struct FolderSyncBlockingIOOffloadTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeFTPConfig(basePath: String = "/remote") -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "FTP Offload Test",
            kind: .ftp,
            host: "127.0.0.1",
            port: 21,
            username: "tester",
            basePath: basePath
        )
    }

    private func makeSFTPConfig(basePath: String = "/remote") -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "SFTP Offload Test",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: basePath
        )
    }

    private func makeExecutableScript(_ content: String, in dir: URL, name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try content.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test("Concurrent blocking FTP listings exceeding cooperative pool width do not stall independent Tasks")
    func concurrentBlockingFTPOperationsDoNotStarveCooperativePool() async throws {
        let workerCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)
        let releaseGate = SyncGate()
        let timedOutWaiters = OSAllocatedUnfairLock(initialState: 0)

        let ops = FTPSyncOperations(
            listDirectory: { _, _, _, _ in
                enteredCount.withLock { $0 += 1 }
                if !releaseGate.wait(timeout: 5.0) {
                    timedOutWaiters.withLock { $0 += 1 }
                }
                return .success([])
            },
            downloadFile: { _, _, _, _, _, _ in .success(()) },
            createDirectory: { _, _, _, _ in .success(()) },
            uploadFile: { _, _, _, _, _, _ in .success(()) },
            deleteFile: { _, _, _, _, _ in .success(()) }
        )

        let endpoint = FTPSyncEndpoint(
            config: makeFTPConfig(),
            basePath: "/remote",
            password: "pw",
            operations: ops
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    _ = try await endpoint.listSnapshots(options: FolderSyncOptions(), isCancelled: { false })
                }
            }

            // Wait until all blocking FTP workers are parked on BlockingIOExecutor threads.
            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < workerCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            let entered = enteredCount.withLock { $0 }
            #expect(entered == workerCount)

            // Independent cooperative-pool work must complete promptly while all workers are blocked.
            let probeStart = ContinuousClock.now
            let probeSum = await withTaskGroup(of: Int.self, returning: Int.self) { probeGroup in
                for i in 1...16 {
                    probeGroup.addTask { i }
                }
                var sum = 0
                for await val in probeGroup {
                    sum += val
                }
                return sum
            }
            let probeElapsed = ContinuousClock.now - probeStart

            releaseGate.open()
            try await group.waitForAll()

            #expect(probeSum == 136)
            #expect(probeElapsed < .seconds(1))
            let timedOut = timedOutWaiters.withLock { $0 }
            #expect(timedOut == 0)
        }
    }

    @Test("Concurrent blocking SFTP uploads exceeding cooperative pool width do not stall independent Tasks")
    func concurrentBlockingSFTPOperationsDoNotStarveCooperativePool() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-offload")
        defer { try? FileManager.default.removeItem(at: root) }

        let localFile = root.appendingPathComponent("payload.bin")
        try Data("payload".utf8).write(to: localFile)

        let workerCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)
        let releaseGate = SyncGate()
        let timedOutWaiters = OSAllocatedUnfairLock(initialState: 0)

        let endpoint = SFTPSyncEndpoint(
            config: makeSFTPConfig(),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                singleUploadHandler: { _, _, _, _, _, _ in
                    enteredCount.withLock { $0 += 1 }
                    if !releaseGate.wait(timeout: 5.0) {
                        timedOutWaiters.withLock { $0 += 1 }
                    }
                    return .success(())
                }
            )
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<workerCount {
                group.addTask {
                    try await endpoint.uploadRemoteFile(localURL: localFile, remotePath: "/remote/file-\(idx).bin")
                }
            }

            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < workerCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            let entered = enteredCount.withLock { $0 }
            #expect(entered == workerCount)

            let probeStart = ContinuousClock.now
            let probeResult = await Task { 21 * 2 }.value
            let probeElapsed = ContinuousClock.now - probeStart

            releaseGate.open()
            try await group.waitForAll()

            #expect(probeResult == 42)
            #expect(probeElapsed < .seconds(1))
            let timedOut = timedOutWaiters.withLock { $0 }
            #expect(timedOut == 0)
        }
    }

    @Test("Task cancellation terminates active SFTP subprocess in createRemoteDirectory via ActiveProcessBox")
    func taskCancellationTerminatesSFTPCreateRemoteDirectoryProcess() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-mkdir-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let slowScript = try makeExecutableScript(
            "#!/bin/sh\nexec /bin/sleep 15\n",
            in: root,
            name: "slow-sftp.sh"
        )

        let processStarted = OSAllocatedUnfairLock(initialState: false)
        let endpoint = SFTPSyncEndpoint(
            config: makeSFTPConfig(),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: slowScript,
                onProcessCreated: { _ in
                    processStarted.withLock { $0 = true }
                }
            )
        )

        let start = ContinuousClock.now
        let task = Task {
            await endpoint.createRemoteDirectory(remotePath: "/remote/slow-dir")
        }

        let waitStart = ContinuousClock.now
        while !processStarted.withLock({ $0 }) && ContinuousClock.now - waitStart < .seconds(3) {
            try? await Task.sleep(for: .milliseconds(15))
        }
        let started = processStarted.withLock { $0 }
        #expect(started)

        task.cancel()
        await task.value
        let elapsed = ContinuousClock.now - start

        #expect(elapsed < .seconds(3))
    }

    @Test("Task cancellation propagates into blocking FTPSyncEndpoint download, upload, and delete closures")
    func taskCancellationBridgesIntoFTPOperations() async throws {
        let root = try makeTempDir(prefix: "gotoo-ftp-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let localFile = root.appendingPathComponent("upload.txt")
        try Data("hello".utf8).write(to: localFile)

        let downloadStarted = OSAllocatedUnfairLock(initialState: false)
        let downloadSawCancel = OSAllocatedUnfairLock(initialState: false)
        let uploadStarted = OSAllocatedUnfairLock(initialState: false)
        let uploadSawCancel = OSAllocatedUnfairLock(initialState: false)
        let deleteStarted = OSAllocatedUnfairLock(initialState: false)
        let deleteSawCancel = OSAllocatedUnfairLock(initialState: false)

        let ops = FTPSyncOperations(
            listDirectory: { _, _, _, _ in .success([]) },
            downloadFile: { _, _, _, _, _, isCancelled in
                downloadStarted.withLock { $0 = true }
                let deadline = Date().addingTimeInterval(3.0)
                while Date() < deadline {
                    if isCancelled() {
                        downloadSawCancel.withLock { $0 = true }
                        return .failure(FileOpError(message: "Cancelled"))
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return .success(())
            },
            createDirectory: { _, _, _, _ in .success(()) },
            uploadFile: { _, _, _, _, _, isCancelled in
                uploadStarted.withLock { $0 = true }
                let deadline = Date().addingTimeInterval(3.0)
                while Date() < deadline {
                    if isCancelled() {
                        uploadSawCancel.withLock { $0 = true }
                        return .failure(FileOpError(message: "Cancelled"))
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return .success(())
            },
            deleteFile: { _, _, _, _, isCancelled in
                deleteStarted.withLock { $0 = true }
                let deadline = Date().addingTimeInterval(3.0)
                while Date() < deadline {
                    if isCancelled() {
                        deleteSawCancel.withLock { $0 = true }
                        return .failure(FileOpError(message: "Cancelled"))
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return .success(())
            }
        )

        let endpoint = FTPSyncEndpoint(
            config: makeFTPConfig(),
            basePath: "/remote",
            password: "pw",
            operations: ops
        )

        // 1. Download cancellation
        let downloadTask = Task {
            try await endpoint.readToLocalTempFile(relativePath: "a.txt", snapshot: nil, isCancelled: { false })
        }
        while !downloadStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        downloadTask.cancel()
        do {
            let tempFile = try await downloadTask.value
            try? FileManager.default.removeItem(at: tempFile.deletingLastPathComponent())
            Issue.record("Expected cancelled FTP download to throw")
        } catch {
            let sawCancel = downloadSawCancel.withLock { $0 }
            #expect(sawCancel)
        }

        // 2. Upload cancellation
        let uploadTask = Task {
            try await endpoint.writeFromLocalFile(localFile, relativePath: "b.txt", snapshot: nil, isCancelled: { false })
        }
        while !uploadStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        uploadTask.cancel()
        do {
            try await uploadTask.value
            Issue.record("Expected cancelled FTP upload to throw")
        } catch {
            let sawCancel = uploadSawCancel.withLock { $0 }
            #expect(sawCancel)
        }

        // 3. Delete cancellation
        let deleteTask = Task {
            try await endpoint.deleteFile(relativePath: "c.txt", snapshot: nil, isCancelled: { false })
        }
        while !deleteStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        deleteTask.cancel()
        do {
            try await deleteTask.value
            Issue.record("Expected cancelled FTP delete to throw")
        } catch {
            let sawCancel = deleteSawCancel.withLock { $0 }
            #expect(sawCancel)
        }
    }

    @Test("Task cancellation stops local-to-local FolderSyncService.execute cleanly on BlockingIOExecutor")
    func taskCancellationStopsLocalToLocalExecuteLoop() async throws {
        let root = try makeTempDir(prefix: "gotoo-local-sync-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let leftDir = root.appendingPathComponent("left", isDirectory: true)
        let rightDir = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        let now = Date()
        var items: [FolderSyncItem] = []
        for idx in 0..<40 {
            let name = "file-\(idx).bin"
            try payload.write(to: leftDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(payload.count), modified: now)
            items.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        let syncItems = items
        let expectedItemCount = syncItems.count
        let taskBox = OSAllocatedUnfairLock<Task<FolderSyncExecutionResult, Never>?>(initialState: nil)
        let syncTask = Task {
            while taskBox.withLock({ $0 == nil }) {
                await Task.yield()
            }
            return await FolderSyncService.execute(
                items: syncItems,
                left: LocalSyncEndpoint(rootURL: leftDir),
                right: LocalSyncEndpoint(rootURL: rightDir),
                isCancelled: { false },
                onProgress: { progress in
                    if progress.completedCount >= 1 {
                        taskBox.withLock { $0?.cancel() }
                    }
                }
            )
        }
        taskBox.withLock { $0 = syncTask }

        let result = await syncTask.value
        #expect(result.cancelled)
        #expect(result.succeeded < expectedItemCount)
    }

    @Test("Benchmark: cooperative pool scheduling latency remains low during concurrent blocking FTP syncs")
    func benchmarkCooperativePoolSchedulingLatencyDuringConcurrentSync() async throws {
        let workerCount = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
        let blockDurationSeconds: TimeInterval = 0.35
        let enteredCount = OSAllocatedUnfairLock(initialState: 0)

        let ops = FTPSyncOperations(
            listDirectory: { _, _, _, _ in
                enteredCount.withLock { $0 += 1 }
                Thread.sleep(forTimeInterval: blockDurationSeconds)
                return .success([])
            },
            downloadFile: { _, _, _, _, _, _ in .success(()) },
            createDirectory: { _, _, _, _ in .success(()) },
            uploadFile: { _, _, _, _, _, _ in .success(()) },
            deleteFile: { _, _, _, _, _ in .success(()) }
        )

        let endpoint = FTPSyncEndpoint(
            config: makeFTPConfig(),
            basePath: "/remote",
            password: "pw",
            operations: ops
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    _ = try await endpoint.listSnapshots(options: FolderSyncOptions(), isCancelled: { false })
                }
            }

            let waitStart = ContinuousClock.now
            while enteredCount.withLock({ $0 }) < workerCount && ContinuousClock.now - waitStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let entered = enteredCount.withLock { $0 }
            #expect(entered == workerCount)

            var maxProbeLatency: Duration = .zero
            for _ in 0..<20 {
                let start = ContinuousClock.now
                _ = await Task { 1 + 1 }.value
                let latency = ContinuousClock.now - start
                if latency > maxProbeLatency {
                    maxProbeLatency = latency
                }
            }

            try await group.waitForAll()

            // If workers parked cooperative threads, probes would stall behind the 350ms blocking sleep.
            #expect(maxProbeLatency < .milliseconds(250))
        }
    }
}
