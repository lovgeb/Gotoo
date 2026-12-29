import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("AsyncProcessRunner and BlockingIOExecutor Tests")
struct AsyncProcessRunnerAndIOBridgeTests {

    private struct SampleError: Error, Equatable {
        let code: Int
    }

    // MARK: - Helpers

    private static func makeExecutableScript(in dir: URL, name: String, body: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func makeSampleZip(in dir: URL, payloadSize: Int) throws -> URL {
        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let docsDir = srcDir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x41, count: payloadSize)
        try payload.write(to: docsDir.appendingPathComponent("large.txt"))

        let zipURL = dir.appendingPathComponent("sample.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = srcDir
        proc.arguments = ["-q", "-r", zipURL.path, "docs"]
        try proc.run()
        proc.waitUntilExit()
        try #require(proc.terminationStatus == 0)
        return zipURL
    }

    private static func bindSilentUnixListener(at socketPath: String) -> Int32? {
        unlink(socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            for (idx, byte) in pathBytes.enumerated() {
                rawBuf[idx] = UInt8(bitPattern: byte)
            }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    // MARK: - AsyncProcessRunner Tests

    @Test("AsyncProcessRunner drains large concurrent stdout and stderr without pipe deadlock")
    func largeConcurrentStdoutAndStderrNoDeadlock() async {
        // 256 KB each exceeds the 64 KB macOS pipe buffer; sequential reads would deadlock.
        let byteCount = 256 * 1024
        let script = """
            dd if=/dev/zero bs=1024 count=256 2>/dev/null &
            p1=$!
            dd if=/dev/zero bs=1024 count=256 >&2 2>/dev/null &
            p2=$!
            wait $p1
            wait $p2
            """
        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            timeoutSeconds: 10.0
        )

        #expect(result.launchError == nil)
        #expect(!result.timedOut)
        #expect(!result.cancelled)
        #expect(result.terminationStatus == 0)
        #expect(result.stdout.count == byteCount)
        #expect(result.stderr.count == byteCount)
    }

    @Test("AsyncProcessRunner enforces timeout with SIGTERM on normal process")
    func timeoutTerminatesWithSIGTERM() async {
        let start = ContinuousClock.now
        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["10"],
            timeoutSeconds: 0.2,
            terminationGraceSeconds: 0.2
        )
        let elapsed = ContinuousClock.now - start

        #expect(result.launchError == nil)
        #expect(result.timedOut)
        #expect(!result.cancelled)
        #expect(elapsed < .seconds(3))
    }

    @Test("AsyncProcessRunner escalates to SIGKILL when process ignores SIGTERM")
    func timeoutEscalatesToSIGKILL() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sigkill-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scriptURL = try Self.makeExecutableScript(
            in: tempDir,
            name: "ignore-term.sh",
            body: "#!/bin/sh\ntrap '' TERM\n/bin/sleep 15\n"
        )

        let start = ContinuousClock.now
        let result = await AsyncProcessRunner.run(
            executableURL: scriptURL,
            timeoutSeconds: 0.15,
            terminationGraceSeconds: 0.15
        )
        let elapsed = ContinuousClock.now - start

        #expect(result.launchError == nil)
        #expect(result.timedOut)
        #expect(!result.cancelled)
        #expect(elapsed < .seconds(3))
    }

    @Test("AsyncProcessRunner terminates child process promptly on Task cancellation")
    func taskCancellationTerminatesProcess() async {
        let start = ContinuousClock.now
        let task = Task {
            await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["15"],
                terminationGraceSeconds: 0.15
            )
        }

        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.value
        let elapsed = ContinuousClock.now - start

        #expect(result.launchError == nil)
        #expect(result.cancelled)
        #expect(!result.timedOut)
        #expect(elapsed < .seconds(3))
    }

    @Test("AsyncProcessRunner reports launch failure without hanging")
    func launchFailureReturnsError() async {
        let missing = URL(fileURLWithPath: "/nonexistent/gotoo-binary-\(UUID().uuidString)")
        let result = await AsyncProcessRunner.run(executableURL: missing)

        #expect(result.launchError != nil)
        #expect(!result.timedOut)
        #expect(!result.cancelled)
    }

    @Test("AsyncProcessRunner caps stdout at maxStdoutBytes and terminates producer early")
    func maxStdoutBytesTruncatesAndTerminates() async {
        let cap = 4096
        let start = ContinuousClock.now
        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=4096 2>/dev/null"],
            captureStdout: true,
            captureStderr: false,
            maxStdoutBytes: cap,
            timeoutSeconds: 10.0,
            terminationGraceSeconds: 0.2
        )
        let elapsed = ContinuousClock.now - start

        #expect(result.launchError == nil)
        #expect(!result.timedOut)
        #expect(!result.cancelled)
        #expect(result.truncatedStdout)
        #expect(result.stdout.count == cap)
        #expect(elapsed < .seconds(3))
    }

    @Test("AsyncProcessRunner cancels cleanly while child actively streams stdout and stderr")
    func taskCancellationWhileStreamingOutput() async {
        let start = ContinuousClock.now
        let script = "while true; do dd if=/dev/zero bs=4096 count=1 2>/dev/null; dd if=/dev/zero bs=4096 count=1 >&2 2>/dev/null; done"
        let task = Task {
            await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script],
                timeoutSeconds: 10.0,
                terminationGraceSeconds: 0.2
            )
        }

        try? await Task.sleep(for: .milliseconds(80))
        task.cancel()
        let result = await task.value
        let elapsed = ContinuousClock.now - start

        #expect(result.launchError == nil)
        #expect(result.cancelled)
        #expect(!result.timedOut)
        #expect(elapsed < .seconds(3))
    }

    // MARK: - BlockingIOExecutor Tests

    @Test("BlockingIOExecutor runs throwing and non-throwing closures off cooperative threads")
    func blockingIOExecutorBasicAndThrowing() async throws {
        let value = await BlockingIOExecutor.run {
            40 + 2
        }
        #expect(value == 42)

        let throwingValue = try await BlockingIOExecutor.runThrowing {
            "ok"
        }
        #expect(throwingValue == "ok")

        do {
            let _: Int = try await BlockingIOExecutor.runThrowing {
                throw SampleError(code: 7)
            }
            Issue.record("Expected SampleError to be thrown")
        } catch let err as SampleError {
            #expect(err == SampleError(code: 7))
        }
    }

    // MARK: - Service Integration Tests

    @Test("TailscaleService.fetchStatus enforces timeout without blocking cooperative threads")
    func tailscaleFetchStatusTimeout() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-ts-timeout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeCLI = try Self.makeExecutableScript(
            in: tempDir,
            name: "tailscale",
            body: "#!/bin/sh\ntrap '' TERM\n/bin/sleep 15\n"
        )

        let snapshot = await TailscaleService.fetchStatus(
            cliPath: fakeCLI.path,
            timeoutSeconds: 1.0
        )

        #expect(snapshot.source == .systemCLI)
        if case .error(let message) = snapshot.state {
            #expect(message == "获取 Tailscale 状态超时")
        } else {
            Issue.record("Expected timeout error state, got \(snapshot.state)")
        }
    }

    @Test("ArchiveBrowseService async preview honors maxBytes truncation and task cancellation")
    func archiveBrowseAsyncPreviewAndCancellation() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-archive-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let zipURL = try Self.makeSampleZip(in: tempDir, payloadSize: 128 * 1024)

        let listed = await ArchiveBrowseService.listEntriesAsync(in: zipURL)
        guard case .success(let entries) = listed else {
            Issue.record("Expected archive listing to succeed")
            return
        }
        #expect(entries.contains(where: { $0.path == "docs/large.txt" }))

        let cap = 2048
        let preview = await ArchiveBrowseService.previewDataResultAsync(
            for: "docs/large.txt",
            in: zipURL,
            maxBytes: cap
        )
        guard case .success(let previewData) = preview else {
            Issue.record("Expected archive preview to succeed")
            return
        }
        #expect(previewData.count == cap)

        let cancelledPreviewTask = Task<Result<Data, FileOpError>, Never> {
            await ArchiveBrowseService.previewDataResultAsync(for: "docs/large.txt", in: zipURL, maxBytes: cap)
        }
        cancelledPreviewTask.cancel()
        let cancelledPreview = await cancelledPreviewTask.value
        if case .success = cancelledPreview {
            Issue.record("Expected cancelled previewDataResultAsync to fail")
        }

        let cancelledListTask = Task<Result<[ArchiveEntry], FileOpError>, Never> {
            await ArchiveBrowseService.listEntriesAsync(in: zipURL)
        }
        cancelledListTask.cancel()
        let cancelledList = await cancelledListTask.value
        if case .failure(let err) = cancelledList {
            #expect(err.message == "任务已取消")
        } else {
            Issue.record("Expected cancelled listEntriesAsync to fail with cancellation message")
        }

        let extractDest = tempDir.appendingPathComponent("extracted", isDirectory: true)
        let extracted = await ArchiveBrowseService.extractSelectedAsync(["docs/large.txt"], from: zipURL, to: extractDest)
        guard case .success(let count) = extracted else {
            Issue.record("Expected extractSelectedAsync to succeed")
            return
        }
        #expect(count == 1)
        let extractedFile = extractDest.appendingPathComponent("docs/large.txt")
        #expect(FileManager.default.fileExists(atPath: extractedFile.path))
    }

    // MARK: - Concurrent Responsiveness Benchmark

    @Test("Cooperative pool stays under 50 ms scheduling latency while all five services run overlapping work")
    func cooperativePoolResponsivenessAcrossAllFiveServices() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-resp-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let slowCLI = try Self.makeExecutableScript(
            in: tempDir,
            name: "slow-tailscale",
            body: "#!/bin/sh\n/bin/sleep 0.6\nprintf '{\"BackendState\":\"Stopped\"}'\n"
        )
        let zipURL = try Self.makeSampleZip(in: tempDir, payloadSize: 64 * 1024)

        let shortSockPath = "/tmp/gt-\(UUID().uuidString.prefix(8)).sock"
        let listenerFD = Self.bindSilentUnixListener(at: shortSockPath)
        defer {
            if let fd = listenerFD {
                Darwin.close(fd)
            }
            unlink(shortSockPath)
        }

        let poolWidth = max(4, ProcessInfo.processInfo.activeProcessorCount)
        let saturatingCount = poolWidth * 2
        let remoteIdentity = LocalMachineIdentitySnapshot(
            hostNames: [],
            localDNSLabel: "",
            interfaceIPs: []
        )
        let smbConfig = ServerConnectionConfig(
            name: "BenchSMB",
            kind: .smb,
            host: "127.0.0.1",
            port: 1
        )

        let maxLatencyMs: Double = await withTaskGroup(of: Void.self) { group in
            // 1. TailscaleService.fetchStatus (AsyncProcessRunner)
            for _ in 0..<max(2, saturatingCount / 4) {
                group.addTask {
                    _ = await TailscaleService.fetchStatus(customCLIPath: slowCLI.path, timeoutSeconds: 2.0)
                }
            }

            // 2. TailscaleEmbeddedManager Unix socket I/O (BlockingIOExecutor)
            if listenerFD != nil {
                for _ in 0..<max(2, saturatingCount / 4) {
                    group.addTask {
                        _ = await TailscaleEmbeddedManager.performUnixHTTPRequestAsync(
                            socketPath: shortSockPath,
                            method: "GET",
                            path: "/v1/status",
                            body: nil,
                            timeoutSeconds: 1.0
                        )
                    }
                }
            }

            // 3. DiskImageEjectService / BlockingIOExecutor blocking workload
            for _ in 0..<max(2, saturatingCount / 4) {
                group.addTask {
                    await BlockingIOExecutor.run(qos: .userInitiated) {
                        Thread.sleep(forTimeInterval: 0.4)
                    }
                }
            }

            // 4. NetworkService.testConnection TCP reachability (BlockingIOExecutor)
            for _ in 0..<max(2, saturatingCount / 4) {
                group.addTask {
                    _ = await NetworkService.testConnection(
                        config: smbConfig,
                        password: nil,
                        localIdentity: remoteIdentity
                    )
                }
            }

            // 5. ArchiveBrowseService async listing & preview (AsyncProcessRunner)
            for _ in 0..<max(2, saturatingCount / 4) {
                group.addTask {
                    _ = await ArchiveBrowseService.listEntriesAsync(in: zipURL)
                    _ = await ArchiveBrowseService.previewDataResultAsync(
                        for: "docs/large.txt",
                        in: zipURL,
                        maxBytes: 1024
                    )
                }
            }

            // Allow background operations to enter their blocking/wait phases.
            try? await Task.sleep(for: .milliseconds(60))

            // Measure cooperative-pool scheduling latency across multiple probes.
            var peakMs = 0.0
            for _ in 0..<10 {
                let probeStart = ContinuousClock.now
                await Task(priority: .userInitiated) {
                    _ = 1 + 1
                }.value
                let duration = ContinuousClock.now - probeStart
                let ms = Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
                peakMs = max(peakMs, ms)
                try? await Task.sleep(for: .milliseconds(20))
            }

            await group.waitForAll()
            return peakMs
        }

        #expect(maxLatencyMs < 50.0, "Expected cooperative-pool scheduling latency < 50 ms, measured \(maxLatencyMs) ms")
    }
}
