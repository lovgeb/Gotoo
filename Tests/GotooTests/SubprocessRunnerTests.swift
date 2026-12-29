import Foundation
import GotooAI
import Testing

@Suite("SubprocessRunner Tests")
struct SubprocessRunnerTests {

    private final class HookRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []

        func record(_ event: String) {
            lock.withLock {
                events.append(event)
            }
        }

        func snapshot() -> [String] {
            lock.withLock { events }
        }
    }

    private final class ChunkAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [Data] = []

        func append(_ chunk: Data) {
            lock.withLock {
                chunks.append(chunk)
            }
        }

        func snapshot() -> (chunkCount: Int, totalBytes: Int) {
            lock.withLock {
                (chunks.count, chunks.reduce(0) { $0 + $1.count })
            }
        }
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.withLock {
                cancelled = true
            }
        }

        func isCancelled() -> Bool {
            lock.withLock { cancelled }
        }
    }

    @Test("Captures stdout, stderr, and normal exit metadata")
    func capturesStdoutAndStderr() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'hello stdout'; printf 'hello stderr' >&2"]

        let result = try SubprocessRunner.run(process)
        #expect(result.terminationStatus == 0)
        #expect(result.terminationReason == .exit)
        #expect(result.timedOut == false)
        #expect(result.stdout == Data("hello stdout".utf8))
        #expect(result.stderr == Data("hello stderr".utf8))
    }

    @Test("Supports stderr-only capture when stdout capture is disabled")
    func capturesStderrOnlyWhenStdoutDisabled() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'ignored stdout'; printf 'captured stderr' >&2; exit 3"]
        process.standardOutput = FileHandle.nullDevice

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(captureStandardOutput: false)
        )
        #expect(result.terminationStatus == 3)
        #expect(result.terminationReason == .exit)
        #expect(result.timedOut == false)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr == Data("captured stderr".utf8))
    }

    @Test("Supports stdout-only capture when stderr capture is disabled")
    func capturesStdoutOnlyWhenStderrDisabled() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'captured stdout'; printf 'ignored stderr' >&2; exit 2"]
        process.standardError = FileHandle.nullDevice

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(captureStandardError: false)
        )
        #expect(result.terminationStatus == 2)
        #expect(result.terminationReason == .exit)
        #expect(result.timedOut == false)
        #expect(result.stdout == Data("captured stdout".utf8))
        #expect(result.stderr.isEmpty)
    }

    @Test("Supports disabling both stdout and stderr capture with nullDevice")
    func skipsAllStreamCaptureWhenBothDisabled() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'ignored stdout'; printf 'ignored stderr' >&2"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                standardInput: .nullDevice,
                captureStandardOutput: false,
                captureStandardError: false,
                timeout: SubprocessRunner.Timeout(duration: 2.0)
            )
        )
        #expect(result.terminationStatus == 0)
        #expect(result.terminationReason == .exit)
        #expect(result.timedOut == false)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr.isEmpty)
    }

    @Test("Delivers stdin data and closes write handle cleanly")
    func deliversStdinData() throws {
        let payload = Data("first line\nsecond line\n".utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(standardInput: .data(payload))
        )
        #expect(result.terminationStatus == 0)
        #expect(result.timedOut == false)
        #expect(result.stdout == payload)
        #expect(result.stderr.isEmpty)
    }

    @Test("Attaches nullDevice for stdin when configured")
    func attachesNullDeviceForStdin() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(standardInput: .nullDevice)
        )
        #expect(result.terminationStatus == 0)
        #expect(result.timedOut == false)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr.isEmpty)
    }

    @Test("Invokes beforeRun before launch and afterRun after launch")
    func invokesLifecycleHooksInOrder() throws {
        let recorder = HookRecorder()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["ok"]

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                beforeRun: { proc in
                    recorder.record(proc.isRunning ? "before:running" : "before:idle")
                },
                afterRun: { _ in
                    recorder.record("after")
                }
            )
        )
        #expect(result.terminationStatus == 0)
        #expect(result.stdout == Data("ok\n".utf8))
        #expect(recorder.snapshot() == ["before:idle", "after"])
    }

    @Test("Terminates process on timeout via SIGTERM")
    func terminatesOnTimeoutWithSIGTERM() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]

        let start = Date()
        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                timeout: SubprocessRunner.Timeout(
                    duration: 0.15,
                    terminateGracePeriod: 0.5,
                    killGracePeriod: 0.3
                )
            )
        )
        let elapsed = Date().timeIntervalSince(start)

        #expect(result.timedOut == true)
        #expect(process.isRunning == false)
        #expect(elapsed < 3.0)
    }

    @Test("Escalates to SIGKILL when process ignores SIGTERM")
    func escalatesToSIGKILLWhenSIGTERMIgnored() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "trap '' TERM; exec /bin/sleep 30"]

        let start = Date()
        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                timeout: SubprocessRunner.Timeout(
                    duration: 0.15,
                    terminateGracePeriod: 0.2,
                    killGracePeriod: 0.5
                )
            )
        )
        let elapsed = Date().timeIntervalSince(start)

        #expect(result.timedOut == true)
        #expect(result.terminationReason == .uncaughtSignal)
        #expect(process.isRunning == false)
        #expect(elapsed < 3.0)
    }

    @Test("Throws launch error for missing executable")
    func throwsLaunchErrorForMissingExecutable() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/nonexistent/gotoo-subprocess-runner-missing-binary")

        #expect(throws: (any Error).self) {
            _ = try SubprocessRunner.run(process)
        }
    }

    @Test("Drains large stdout output exceeding pipe buffer without deadlock")
    func drainsLargeOutputWithoutDeadlock() throws {
        let lineCount = 8192
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "yes '0123456789abcdef' | head -n \(lineCount)"]

        let result = try SubprocessRunner.run(process)
        #expect(result.terminationStatus == 0)
        #expect(result.timedOut == false)
        #expect(result.stdout.count == lineCount * 17)
    }

    @Test("Streams multi-chunk stdout and stderr exceeding 64 KiB read window")
    func streamsMultiChunkStdoutAndStderr() throws {
        let byteCount = 200 * 1024
        let accumulator = ChunkAccumulator()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            """
            dd if=/dev/zero bs=1024 count=200 2>/dev/null &
            p1=$!
            dd if=/dev/zero bs=1024 count=200 >&2 2>/dev/null &
            p2=$!
            wait $p1
            wait $p2
            """,
        ]

        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                timeout: SubprocessRunner.Timeout(duration: 10.0),
                onStdoutChunk: { chunk in
                    accumulator.append(chunk)
                }
            )
        )
        let streamed = accumulator.snapshot()
        #expect(result.terminationStatus == 0)
        #expect(result.timedOut == false)
        #expect(result.cancelled == false)
        #expect(result.stdout.count == byteCount)
        #expect(result.stderr.count == byteCount)
        #expect(streamed.totalBytes == byteCount)
        #expect(streamed.chunkCount >= 2)
    }

    @Test("Cancels actively streaming process cleanly without pipe read errors")
    func cancelsActivelyStreamingProcessCleanly() throws {
        let cancelFlag = CancelFlag()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while true; do dd if=/dev/zero bs=4096 count=1 2>/dev/null; dd if=/dev/zero bs=4096 count=1 >&2 2>/dev/null; done",
        ]

        let start = Date()
        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                timeout: SubprocessRunner.Timeout(
                    duration: 5.0,
                    terminateGracePeriod: 0.3,
                    killGracePeriod: 0.3
                ),
                onStdoutChunk: { _ in
                    cancelFlag.cancel()
                },
                shouldCancel: {
                    cancelFlag.isCancelled()
                }
            )
        )
        let elapsed = Date().timeIntervalSince(start)

        #expect(result.cancelled == true)
        #expect(result.timedOut == false)
        #expect(process.isRunning == false)
        #expect(elapsed < 3.0)
    }
}
