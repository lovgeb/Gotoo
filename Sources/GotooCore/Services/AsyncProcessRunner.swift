import Darwin
import Foundation
import GotooAI

/// Result produced by `AsyncProcessRunner.run`.
public struct AsyncProcessResult: Sendable {
    public let terminationStatus: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool
    public let cancelled: Bool
    public let truncatedStdout: Bool
    public let launchError: (any Error)?

    public init(
        terminationStatus: Int32,
        stdout: Data,
        stderr: Data,
        timedOut: Bool = false,
        cancelled: Bool = false,
        truncatedStdout: Bool = false,
        launchError: (any Error)? = nil
    ) {
        self.terminationStatus = terminationStatus
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.truncatedStdout = truncatedStdout
        self.launchError = launchError
    }
}

/// Runs `Foundation.Process` asynchronously without blocking Swift Concurrency cooperative threads.
///
/// Uses `Process.terminationHandler` with `withCheckedContinuation`, drains stdout and stderr
/// concurrently with `FileHandle.readabilityHandler`, supports byte-capped stdout streaming,
/// enforces timeouts via `Task.sleep` with `SIGTERM` -> `SIGKILL` escalation, and terminates
/// child processes promptly on `Task` cancellation.
public enum AsyncProcessRunner {
    private static let escalationQueue = DispatchQueue(
        label: "com.gotoo.async-process-runner.escalation",
        qos: .utility,
        attributes: .concurrent
    )

    public static func run(
        executableURL: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        stdinData: Data? = nil,
        captureStdout: Bool = true,
        captureStderr: Bool = true,
        useNullStdin: Bool = false,
        maxStdoutBytes: Int? = nil,
        timeoutSeconds: TimeInterval? = nil,
        terminationGraceSeconds: TimeInterval = 0.5
    ) async -> AsyncProcessResult {
        if Task.isCancelled {
            return AsyncProcessResult(
                terminationStatus: -1,
                stdout: Data(),
                stderr: Data(),
                cancelled: true
            )
        }

        let coordinator = ProcessRunCoordinator(
            executableURL: executableURL,
            arguments: arguments,
            environment: environment,
            currentDirectoryURL: currentDirectoryURL,
            stdinData: stdinData,
            captureStdout: captureStdout,
            captureStderr: captureStderr,
            useNullStdin: useNullStdin,
            maxStdoutBytes: maxStdoutBytes,
            terminationGraceSeconds: max(0.05, terminationGraceSeconds),
            escalationQueue: escalationQueue
        )

        var timeoutTask: Task<Void, Never>?
        if let timeoutSeconds {
            let clampedTimeout = max(0.05, timeoutSeconds)
            let graceSeconds = max(0.05, terminationGraceSeconds)
            timeoutTask = Task {
                do {
                    try await Task.sleep(for: .seconds(clampedTimeout))
                } catch {
                    return
                }
                await coordinator.handleTimeout(graceSeconds: graceSeconds)
            }
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                coordinator.start(continuation: continuation)
            }
        } onCancel: {
            coordinator.handleCancellation()
        }

        timeoutTask?.cancel()
        return coordinator.finishAndBuildResult()
    }

    /// Runs `AsyncProcessRunner.run` while also polling a synchronous `isCancelled` callback so callers
    /// using `CancellationToken` (in addition to `Task` cancellation) terminate child processes promptly.
    internal static func runCancellable(
        executableURL: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        stdinData: Data? = nil,
        captureStdout: Bool = true,
        captureStderr: Bool = true,
        useNullStdin: Bool = false,
        maxStdoutBytes: Int? = nil,
        timeoutSeconds: TimeInterval? = nil,
        terminationGraceSeconds: TimeInterval = 0.5,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> AsyncProcessResult {
        if Task.isCancelled || isCancelled() {
            return AsyncProcessResult(
                terminationStatus: -1,
                stdout: Data(),
                stderr: Data(),
                cancelled: true
            )
        }

        let processTask = Task {
            await run(
                executableURL: executableURL,
                arguments: arguments,
                environment: environment,
                currentDirectoryURL: currentDirectoryURL,
                stdinData: stdinData,
                captureStdout: captureStdout,
                captureStderr: captureStderr,
                useNullStdin: useNullStdin,
                maxStdoutBytes: maxStdoutBytes,
                timeoutSeconds: timeoutSeconds,
                terminationGraceSeconds: terminationGraceSeconds
            )
        }
        let watcherTask = Task {
            while !Task.isCancelled {
                if isCancelled() {
                    processTask.cancel()
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(25))
                } catch {
                    return
                }
            }
        }
        defer { watcherTask.cancel() }

        return await withTaskCancellationHandler {
            await processTask.value
        } onCancel: {
            processTask.cancel()
            watcherTask.cancel()
        }
    }

    internal static func runWithPTYPassword(
        executableURL: URL,
        arguments: [String] = [],
        password: String,
        mode: SubprocessRunner.PTYPasswordMode,
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        captureStdout: Bool = true,
        maxStdoutBytes: Int? = nil,
        promptTimeout: TimeInterval = 15.0
    ) async -> AsyncProcessResult {
        if Task.isCancelled {
            return AsyncProcessResult(
                terminationStatus: -1,
                stdout: Data(),
                stderr: Data(),
                cancelled: true
            )
        }

        let cancellationBridge = PTYCancellationBridge()
        let request = SubprocessRunner.PTYPasswordRequest(
            executableURL: executableURL,
            arguments: arguments,
            password: password,
            mode: mode,
            environment: environment,
            currentDirectoryURL: currentDirectoryURL,
            captureStdout: captureStdout,
            maxStdoutBytes: maxStdoutBytes,
            promptTimeout: promptTimeout,
            beforeRun: { process in
                cancellationBridge.attachProcess(process)
            },
            shouldCancel: {
                cancellationBridge.isCancelled
            }
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                escalationQueue.async {
                    do {
                        let result = try SubprocessRunner.runWithPTYPassword(request)
                        continuation.resume(
                            returning: AsyncProcessResult(
                                terminationStatus: result.terminationStatus,
                                stdout: result.stdout,
                                stderr: result.stderr,
                                timedOut: result.timedOutWaitingForPrompt,
                                cancelled: result.cancelled || cancellationBridge.isCancelled,
                                truncatedStdout: result.truncatedStdout
                            )
                        )
                    } catch {
                        continuation.resume(
                            returning: AsyncProcessResult(
                                terminationStatus: -1,
                                stdout: Data(),
                                stderr: Data(),
                                cancelled: cancellationBridge.isCancelled,
                                launchError: error
                            )
                        )
                    }
                }
            }
        } onCancel: {
            cancellationBridge.cancel()
        }
    }
}

private final class PTYCancellationBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func attachProcess(_ process: Process) {
        let shouldTerminate: Bool = lock.withLock {
            self.process = process
            return cancelled
        }
        if shouldTerminate {
            process.terminate()
        }
    }

    func cancel() {
        let proc: Process? = lock.withLock {
            cancelled = true
            return process
        }
        proc?.terminate()
    }
}

private final class ProcessRunCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let stdinPipe: Pipe?
    private let stdinData: Data?
    private let stdoutPipe: Pipe?
    private let stderrPipe: Pipe?
    private let maxStdoutBytes: Int?
    private let terminationGraceSeconds: TimeInterval
    private let escalationQueue: DispatchQueue

    private var continuation: CheckedContinuation<Void, Never>?
    private var started = false
    private var resumed = false
    private var processTerminated = false
    private var stdoutEOF: Bool
    private var stderrEOF: Bool
    private var timedOut = false
    private var cancelled = false
    private var truncatedStdout = false
    private var launchError: (any Error)?
    private var terminationStatus: Int32 = -1
    private var stdoutData = Data()
    private var stderrData = Data()
    private var killScheduled = false

    init(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]?,
        currentDirectoryURL: URL?,
        stdinData: Data?,
        captureStdout: Bool,
        captureStderr: Bool,
        useNullStdin: Bool,
        maxStdoutBytes: Int?,
        terminationGraceSeconds: TimeInterval,
        escalationQueue: DispatchQueue
    ) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        if let environment {
            proc.environment = environment
        }
        if let currentDirectoryURL {
            proc.currentDirectoryURL = currentDirectoryURL
        }

        let inPipe: Pipe? = stdinData != nil ? Pipe() : nil
        if let inPipe {
            proc.standardInput = inPipe
        } else if useNullStdin {
            proc.standardInput = FileHandle.nullDevice
        }
        let outPipe: Pipe? = captureStdout ? Pipe() : nil
        let errPipe: Pipe? = captureStderr ? Pipe() : nil
        proc.standardOutput = outPipe ?? FileHandle.nullDevice
        proc.standardError = errPipe ?? FileHandle.nullDevice

        self.process = proc
        self.stdinPipe = inPipe
        self.stdinData = stdinData
        self.stdoutPipe = outPipe
        self.stderrPipe = errPipe
        self.maxStdoutBytes = maxStdoutBytes
        self.terminationGraceSeconds = terminationGraceSeconds
        self.escalationQueue = escalationQueue
        self.stdoutEOF = !captureStdout
        self.stderrEOF = !captureStderr
    }

    func start(continuation: CheckedContinuation<Void, Never>) {
        let shouldAbortBeforeLaunch: Bool = lock.withLock {
            self.continuation = continuation
            if cancelled || timedOut {
                return true
            }
            return false
        }

        if shouldAbortBeforeLaunch {
            resumeIfNeeded()
            return
        }

        if let outHandle = stdoutPipe?.fileHandleForReading {
            outHandle.readabilityHandler = { [weak self] handle in
                self?.handleStdoutReadable(handle)
            }
        }

        if let errHandle = stderrPipe?.fileHandleForReading {
            errHandle.readabilityHandler = { [weak self] handle in
                self?.handleStderrReadable(handle)
            }
        }

        process.terminationHandler = { [weak self] proc in
            self?.handleProcessTerminated(status: proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                launchError = error
                return takeContinuationLocked()
            }
            cleanupHandlers()
            cont?.resume()
            return
        }

        if let stdinPipe, let stdinData {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
            try? stdinPipe.fileHandleForWriting.close()
        }

        let actionAfterLaunch: (shouldTerminate: Bool, pid: Int32) = lock.withLock {
            started = true
            if cancelled || timedOut || truncatedStdout {
                return (true, process.processIdentifier)
            }
            return (false, 0)
        }

        if actionAfterLaunch.shouldTerminate {
            terminateAndScheduleEscalation(pid: actionAfterLaunch.pid)
        }
    }

    func handleTimeout(graceSeconds: TimeInterval) async {
        let pidToKill: Int32? = lock.withLock {
            if resumed || processTerminated || cancelled || timedOut {
                return nil
            }
            timedOut = true
            stdoutEOF = true
            stderrEOF = true
            return started ? process.processIdentifier : nil
        }

        guard let pid = pidToKill else {
            let shouldResumeEarly: Bool = lock.withLock { !started && !resumed && timedOut }
            if shouldResumeEarly {
                resumeIfNeeded()
            }
            return
        }

        clearReadabilityHandlers()
        if process.isRunning {
            process.terminate()
        }

        do {
            try await Task.sleep(for: .seconds(graceSeconds))
        } catch {
            return
        }

        let stillRunning: Bool = lock.withLock { !processTerminated && !resumed }
        if stillRunning {
            if pid > 0 {
                _ = kill(pid, SIGKILL)
            }
            do {
                try await Task.sleep(for: .seconds(0.3))
            } catch {
                return
            }
            resumeIfNeeded()
        }
    }

    func handleCancellation() {
        let state: (shouldTerminate: Bool, shouldResumeImmediately: Bool, pid: Int32) = lock.withLock {
            if resumed || processTerminated {
                return (false, false, 0)
            }
            cancelled = true
            stdoutEOF = true
            stderrEOF = true
            if started {
                return (true, false, process.processIdentifier)
            }
            return (false, continuation != nil, 0)
        }

        if state.shouldResumeImmediately {
            resumeIfNeeded()
            return
        }

        if state.shouldTerminate {
            clearReadabilityHandlers()
            terminateAndScheduleEscalation(pid: state.pid)
        }
    }

    func finishAndBuildResult() -> AsyncProcessResult {
        cleanupHandlers()
        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()
        return lock.withLock {
            AsyncProcessResult(
                terminationStatus: terminationStatus,
                stdout: stdoutData,
                stderr: stderrData,
                timedOut: timedOut,
                cancelled: cancelled,
                truncatedStdout: truncatedStdout,
                launchError: launchError
            )
        }
    }

    private func handleStdoutReadable(_ handle: FileHandle) {
        guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
            handle.readabilityHandler = nil
            let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                stdoutEOF = true
                return takeContinuationIfCompleteLocked()
            }
            cont?.resume()
            return
        }

        let truncationAction: (didTruncate: Bool, pid: Int32, cont: CheckedContinuation<Void, Never>?) = lock.withLock {
            if timedOut || cancelled || truncatedStdout {
                return (false, 0, nil)
            }
            if let limit = maxStdoutBytes {
                let remaining = max(0, limit - stdoutData.count)
                if remaining > 0 {
                    if chunk.count <= remaining {
                        stdoutData.append(chunk)
                    } else {
                        stdoutData.append(chunk.prefix(remaining))
                    }
                }
                if stdoutData.count >= limit {
                    truncatedStdout = true
                    stdoutEOF = true
                    stderrEOF = true
                    let cont = takeContinuationIfCompleteLocked()
                    return (true, started ? process.processIdentifier : 0, cont)
                }
            } else {
                stdoutData.append(chunk)
            }
            return (false, 0, nil)
        }

        if truncationAction.didTruncate {
            handle.readabilityHandler = nil
            stderrPipe?.fileHandleForReading.readabilityHandler = nil
            if let cont = truncationAction.cont {
                cont.resume()
            } else if truncationAction.pid > 0 {
                terminateAndScheduleEscalation(pid: truncationAction.pid)
            }
        }
    }

    private func handleStderrReadable(_ handle: FileHandle) {
        guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
            handle.readabilityHandler = nil
            let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                stderrEOF = true
                return takeContinuationIfCompleteLocked()
            }
            cont?.resume()
            return
        }

        lock.withLock {
            if !timedOut && !cancelled && !truncatedStdout {
                stderrData.append(chunk)
            }
        }
    }

    private func handleProcessTerminated(status: Int32) {
        let decision: (cont: CheckedContinuation<Void, Never>?, needDrainFallback: Bool) = lock.withLock {
            processTerminated = true
            terminationStatus = status
            if let cont = takeContinuationIfCompleteLocked() {
                return (cont, false)
            }
            return (nil, !resumed)
        }

        if let cont = decision.cont {
            cont.resume()
            return
        }

        if decision.needDrainFallback {
            escalationQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.clearReadabilityHandlers()
                self.resumeIfNeeded()
            }
        }
    }

    private func terminateAndScheduleEscalation(pid: Int32) {
        if process.isRunning {
            process.terminate()
        }

        let shouldSchedule: Bool = lock.withLock {
            if killScheduled || processTerminated || resumed {
                return false
            }
            killScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        let grace = terminationGraceSeconds
        escalationQueue.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self else { return }
            let stillRunning: Bool = self.lock.withLock { !self.processTerminated && !self.resumed }
            guard stillRunning else { return }
            if pid > 0 {
                _ = kill(pid, SIGKILL)
            }
            self.escalationQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.resumeIfNeeded()
            }
        }
    }

    private func clearReadabilityHandlers() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
    }

    private func cleanupHandlers() {
        clearReadabilityHandlers()
        process.terminationHandler = nil
    }

    private func resumeIfNeeded() {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            takeContinuationLocked()
        }
        cont?.resume()
    }

    private func takeContinuationIfCompleteLocked() -> CheckedContinuation<Void, Never>? {
        guard processTerminated, stdoutEOF, stderrEOF else { return nil }
        return takeContinuationLocked()
    }

    private func takeContinuationLocked() -> CheckedContinuation<Void, Never>? {
        guard !resumed, let cont = continuation else { return nil }
        resumed = true
        continuation = nil
        return cont
    }
}
