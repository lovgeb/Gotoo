import Foundation
import Testing
@testable import GotooCore

@Suite("ResumablePTYTransferRunner Tests")
struct ResumablePTYTransferRunnerTests {

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        @discardableResult
        func increment() -> Int {
            lock.withLock {
                count += 1
                return count
            }
        }

        func value() -> Int {
            lock.withLock { count }
        }
    }

    private final class LockedBool: @unchecked Sendable {
        private let lock = NSLock()
        private var flag: Bool

        init(_ initial: Bool = false) {
            self.flag = initial
        }

        func set(_ newValue: Bool) {
            lock.withLock { flag = newValue }
        }

        func get() -> Bool {
            lock.withLock { flag }
        }
    }

    private final class LockedProgressRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [(Double, Int64, Int64)] = []

        func record(fraction: Double, transferred: Int64, total: Int64) {
            lock.withLock {
                samples.append((fraction, transferred, total))
            }
        }

        func snapshot() -> [(Double, Int64, Int64)] {
            lock.withLock { samples }
        }
    }

    private final class LockedProcessRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: [Process] = []

        func append(_ process: Process) {
            lock.withLock {
                processes.append(process)
            }
        }

        func snapshot() -> [Process] {
            lock.withLock { processes }
        }
    }

    private final class LockedStringBox: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""

        func set(_ value: String) {
            lock.withLock { text = value }
        }

        func get() -> String {
            lock.withLock { text }
        }
    }

    private final class PauseController: @unchecked Sendable {
        private let lock = NSLock()
        private let resumeSem = DispatchSemaphore(value: 0)
        private var paused = false

        func pause() {
            lock.withLock { paused = true }
        }

        func resume() {
            let shouldSignal: Bool = lock.withLock {
                guard paused else { return false }
                paused = false
                return true
            }
            if shouldSignal {
                resumeSem.signal()
            }
        }

        func isPaused() -> Bool {
            lock.withLock { paused }
        }

        func waitIfPaused() -> Bool {
            while isPaused() {
                _ = resumeSem.wait(timeout: .now() + 0.05)
            }
            return true
        }
    }

    @Test("stdout PTY mode delivers stdin script and invokes progress callback")
    func stdoutPTYDeliversStdinAndParsesProgress() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-pty-stdout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capturedStdinURL = tempDir.appendingPathComponent("stdin.txt")
        let expectedScript = "get /remote/archive.tar.gz /tmp/archive.tar.gz\nbye\n"
        let progressRecorder = LockedProgressRecorder()
        let knownTotal: Int64 = 256 * 1024 * 1024

        let result = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                touchWatchdogOnNonProgressChunk: true,
                launchErrorAction: "launch stdout test",
                timeoutMessage: "stdout timeout",
                cancelledMessage: "cancelled"
            ),
            parseProgress: { text in
                SFTPProgressParser.parseLatestSample(from: text, knownTotalBytes: knownTotal)
            },
            onProgress: { fraction, transferred, total in
                progressRecorder.record(fraction: fraction, transferred: transferred, total: total)
            }
        ) {
            let shellScript = """
                cat > "$1"
                printf 'archive.tar.gz   50%%  128MB  12.4MB/s   00:10 ETA\\r\\n'
                """
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", shellScript, "sh", capturedStdinURL.path],
                    streamConfiguration: .standardOutputPTY(stdinScript: Data(expectedScript.utf8)),
                    evaluateFailure: { status, err in
                        .fail(FileOpError(message: "unexpected exit \(status): \(err)"))
                    }
                )
            )
        }

        if case .failure(let error) = result {
            Issue.record("Expected success, got failure: \(error.message)")
        }

        let capturedStdin = try String(contentsOf: capturedStdinURL, encoding: .utf8)
        #expect(capturedStdin == expectedScript)

        let samples = progressRecorder.snapshot()
        #expect(!samples.isEmpty)
        let last = samples.last
        #expect(last?.0 == 0.5)
        #expect(last?.1 == Int64(128 * 1024 * 1024))
        #expect(last?.2 == knownTotal)
    }

    @Test("stderr PTY mode parses progress and forwards buffered stderr on failure")
    func stderrPTYParsesProgressAndBuffersErrors() {
        let progressRecorder = LockedProgressRecorder()

        let successResult = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                touchWatchdogOnNonProgressChunk: false,
                launchErrorAction: "launch stderr test",
                timeoutMessage: "stderr timeout",
                cancelledMessage: "cancelled"
            ),
            parseProgress: { text in
                FTPService.parseCurlProgress(from: text, isUpload: false, knownTotalBytes: 0)
            },
            onProgress: { fraction, transferred, total in
                progressRecorder.record(fraction: fraction, transferred: transferred, total: total)
            }
        ) {
            let shellScript = """
                if [ -n "$(cat)" ]; then exit 99; fi
                printf ' 50  200M   50  100M    0     0  10.0M      0  0:00:20  0:00:10  0:00:10 10.0M\\r\\n' >&2
                """
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", shellScript],
                    streamConfiguration: .standardErrorPTY,
                    evaluateFailure: { status, err in
                        .fail(FileOpError(message: "unexpected exit \(status): \(err)"))
                    }
                )
            )
        }

        if case .failure(let error) = successResult {
            Issue.record("Expected success, got failure: \(error.message)")
        }

        let samples = progressRecorder.snapshot()
        #expect(!samples.isEmpty)
        #expect(samples.last?.0 == 0.5)

        let observedStatus = LockedCounter()
        let observedErr = LockedStringBox()
        let failureResult = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                touchWatchdogOnNonProgressChunk: false,
                launchErrorAction: "launch stderr failure test",
                timeoutMessage: "stderr timeout",
                cancelledMessage: "cancelled"
            )
        ) {
            .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "printf 'curl: (67) Access denied\\n' >&2; exit 67"],
                    streamConfiguration: .standardErrorPTY,
                    evaluateFailure: { status, err in
                        if status == 67 {
                            observedStatus.increment()
                        }
                        observedErr.set(err)
                        return .fail(FileOpError(message: FTPService.friendlyFTPErrorMessage(from: err, fallback: "fallback")))
                    }
                )
            )
        }

        #expect(observedStatus.value() == 1)
        #expect(observedErr.get().contains("curl: (67) Access denied"))
        if case .failure(let error) = failureResult {
            #expect(error.message == "FTP 登录认证失败：请检查用户名或密码")
        } else {
            Issue.record("Expected failure result for non-zero stderr PTY exit")
        }
    }

    @Test("Pauses active transfer, terminates subprocess, and resumes on retry attempt")
    func pausesAndResumesTransfer() {
        let attempts = LockedCounter()
        let cleanups = LockedCounter()
        let processes = LockedProcessRecorder()
        let pauseController = PauseController()

        let result = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                touchWatchdogOnNonProgressChunk: false,
                launchErrorAction: "launch pause test",
                timeoutMessage: "pause timeout",
                cancelledMessage: "cancelled",
                pollInterval: 0.05
            ),
            isPaused: { pauseController.isPaused() },
            waitIfPaused: { pauseController.waitIfPaused() },
            onProcessCreated: { process in
                processes.append(process)
            }
        ) {
            let attemptNumber = attempts.increment()
            if attemptNumber == 1 {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
                    pauseController.pause()
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
                    pauseController.resume()
                }
            }
            let command = attemptNumber == 1 ? "sleep 10" : "exit 0"
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", command],
                    streamConfiguration: .standardErrorPTY,
                    cleanup: {
                        cleanups.increment()
                    },
                    evaluateFailure: { status, err in
                        .fail(FileOpError(message: "unexpected exit \(status): \(err)"))
                    }
                )
            )
        }

        if case .failure(let error) = result {
            Issue.record("Expected pause/resume to succeed, got failure: \(error.message)")
        }
        #expect(attempts.value() == 2)
        #expect(cleanups.value() == 2)
        let launched = processes.snapshot()
        #expect(launched.count == 2)
        #expect(launched.first?.isRunning == false)
    }

    @Test("Cancels before launch and mid-transfer with configured cancellation message")
    func cancelsBeforeLaunchAndMidTransfer() {
        let preLaunchAttempts = LockedCounter()
        let preLaunchResult = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                launchErrorAction: "launch cancel test",
                timeoutMessage: "cancel timeout",
                cancelledMessage: "任务已取消"
            ),
            isCancelled: { true }
        ) {
            preLaunchAttempts.increment()
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "exit 0"],
                    streamConfiguration: .standardErrorPTY,
                    evaluateFailure: { _, _ in .fail(FileOpError(message: "unexpected")) }
                )
            )
        }

        #expect(preLaunchAttempts.value() == 0)
        if case .failure(let error) = preLaunchResult {
            #expect(error.message == "任务已取消")
        } else {
            Issue.record("Expected pre-launch cancellation failure")
        }

        let cancelled = LockedBool(false)
        let processes = LockedProcessRecorder()
        let start = Date()
        let midTransferResult = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                launchErrorAction: "launch cancel test",
                timeoutMessage: "cancel timeout",
                cancelledMessage: "任务已取消",
                pollInterval: 0.05
            ),
            isCancelled: { cancelled.get() },
            onProcessCreated: { process in
                processes.append(process)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
                    cancelled.set(true)
                }
            }
        ) {
            .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "sleep 10"],
                    streamConfiguration: .standardErrorPTY,
                    evaluateFailure: { _, _ in .fail(FileOpError(message: "unexpected")) }
                )
            )
        }
        let elapsed = Date().timeIntervalSince(start)

        if case .failure(let error) = midTransferResult {
            #expect(error.message == "任务已取消")
        } else {
            Issue.record("Expected mid-transfer cancellation failure")
        }
        #expect(processes.snapshot().first?.isRunning == false)
        #expect(elapsed < 4.0)
    }

    @Test("Escalates hung inactivity timeout from SIGTERM to SIGKILL")
    func escalatesInactivityTimeoutToSIGKILL() {
        let processes = LockedProcessRecorder()
        let start = Date()

        let result = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 1.0,
                touchWatchdogOnNonProgressChunk: false,
                launchErrorAction: "launch timeout test",
                timeoutMessage: "FTP 传输无响应超时（长时间无数据传输）",
                cancelledMessage: "cancelled",
                pollInterval: 0.1,
                terminateGracePeriod: 0.2,
                killGracePeriod: 0.5
            ),
            onProcessCreated: { process in
                processes.append(process)
            }
        ) {
            .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"],
                    streamConfiguration: .standardErrorPTY,
                    evaluateFailure: { _, _ in .fail(FileOpError(message: "unexpected")) }
                )
            )
        }
        let elapsed = Date().timeIntervalSince(start)

        if case .failure(let error) = result {
            #expect(error.message == "FTP 传输无响应超时（长时间无数据传输）")
        } else {
            Issue.record("Expected inactivity timeout failure")
        }
        #expect(processes.snapshot().first?.isRunning == false)
        #expect(elapsed >= 0.9)
        #expect(elapsed < 5.0)
    }

    @Test("Supports one-shot retry decision hook with per-attempt cleanup")
    func supportsOneShotRetryDecisionAndCleanup() {
        let attempts = LockedCounter()
        let cleanups = LockedCounter()
        let retryAvailable = LockedBool(true)
        let observedErr = LockedStringBox()

        let result = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                touchWatchdogOnNonProgressChunk: true,
                launchErrorAction: "launch retry test",
                timeoutMessage: "retry timeout",
                cancelledMessage: "cancelled"
            )
        ) {
            let attemptNumber = attempts.increment()
            let command =
                attemptNumber == 1
                ? "printf 'mux_client_request_session: read from master failed\\n' >&2; exit 255"
                : "exit 0"
            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", command],
                    streamConfiguration: .standardOutputPTY(stdinScript: Data("bye\n".utf8)),
                    cleanup: {
                        cleanups.increment()
                    },
                    evaluateFailure: { _, errOut in
                        observedErr.set(errOut)
                        if SSHControlMasterPool.isStaleControlSocketError(errOut), retryAvailable.get() {
                            retryAvailable.set(false)
                            return .retry
                        }
                        return .fail(FileOpError(message: "non-retryable: \(errOut)"))
                    }
                )
            )
        }

        if case .failure(let error) = result {
            Issue.record("Expected one-shot retry to succeed, got failure: \(error.message)")
        }
        #expect(attempts.value() == 2)
        #expect(cleanups.value() == 2)
        #expect(observedErr.get().contains("mux_client_request_session"))
    }

    @Test("Returns launch failure error and runs cleanup for missing executable")
    func returnsLaunchFailureAndRunsCleanup() {
        let cleanups = LockedCounter()

        let result = ResumablePTYTransferRunner.run(
            configuration: ResumablePTYTransferRunner.Configuration(
                inactivityTimeout: 10,
                launchErrorAction: "启动测试传输",
                timeoutMessage: "timeout",
                cancelledMessage: "cancelled"
            )
        ) {
            .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: "/nonexistent/gotoo-pty-runner-missing-binary"),
                    arguments: [],
                    streamConfiguration: .standardErrorPTY,
                    cleanup: {
                        cleanups.increment()
                    },
                    evaluateFailure: { _, _ in .fail(FileOpError(message: "unexpected")) }
                )
            )
        }

        #expect(cleanups.value() == 1)
        if case .failure(let error) = result {
            #expect(error.message.contains("启动测试传输"))
        } else {
            Issue.record("Expected launch failure for missing executable")
        }
    }
}
