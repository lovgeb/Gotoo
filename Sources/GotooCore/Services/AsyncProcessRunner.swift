import Darwin
import Foundation
import GotooAI
import os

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

private final class PTYCancellationBridge: Sendable {
    private struct State {
        var cancelled = false
        var process: Process?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var isCancelled: Bool {
        state.withLockUnchecked { $0.cancelled }
    }

    func attachProcess(_ process: Process) {
        let shouldTerminate = state.withLockUnchecked { state -> Bool in
            state.process = process
            return state.cancelled
        }
        if shouldTerminate {
            process.terminate()
        }
    }

    func cancel() {
        let proc = state.withLockUnchecked { state -> Process? in
            state.cancelled = true
            return state.process
        }
        proc?.terminate()
    }
}

private final class ProcessRunCoordinator: @unchecked Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        var started = false
        var resumed = false
        var processTerminated = false
        var stdoutEOF: Bool
        var stderrEOF: Bool
        var timedOut = false
        var cancelled = false
        var truncatedStdout = false
        var launchError: (any Error)?
        var terminationStatus: Int32 = -1
        var stdoutData = Data()
        var stderrData = Data()
        var killScheduled = false
    }

    private let process: Process
    private let stdinPipe: Pipe?
    private let stdinData: Data?
    private let stdoutPipe: Pipe?
    private let stderrPipe: Pipe?
    private let maxStdoutBytes: Int?
    private let terminationGraceSeconds: TimeInterval
    private let escalationQueue: DispatchQueue
    private let state: OSAllocatedUnfairLock<State>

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
        self.state = OSAllocatedUnfairLock(
            initialState: State(stdoutEOF: !captureStdout, stderrEOF: !captureStderr)
        )
    }

    func start(continuation: CheckedContinuation<Void, Never>) {
        let shouldAbortBeforeLaunch = state.withLock { state -> Bool in
            state.continuation = continuation
            if state.cancelled || state.timedOut {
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
            let cont = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.launchError = error
                return takeContinuationLocked(&state)
            }
            cleanupHandlers()
            cont?.resume()
            return
        }

        if let stdinPipe, let stdinData {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
            try? stdinPipe.fileHandleForWriting.close()
        }

        let actionAfterLaunch = state.withLock { state -> (shouldTerminate: Bool, pid: Int32) in
            state.started = true
            if state.cancelled || state.timedOut || state.truncatedStdout {
                return (true, process.processIdentifier)
            }
            return (false, 0)
        }

        if actionAfterLaunch.shouldTerminate {
            terminateAndScheduleEscalation(pid: actionAfterLaunch.pid)
        }
    }

    func handleTimeout(graceSeconds: TimeInterval) async {
        let pidToKill = state.withLock { state -> Int32? in
            if state.resumed || state.processTerminated || state.cancelled || state.timedOut {
                return nil
            }
            state.timedOut = true
            state.stdoutEOF = true
            state.stderrEOF = true
            return state.started ? process.processIdentifier : nil
        }

        guard let pid = pidToKill else {
            let shouldResumeEarly = state.withLock { !$0.started && !$0.resumed && $0.timedOut }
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

        let stillRunning = state.withLock { !$0.processTerminated && !$0.resumed }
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
        let action = state.withLock { state -> (shouldTerminate: Bool, shouldResumeImmediately: Bool, pid: Int32) in
            if state.resumed || state.processTerminated {
                return (false, false, 0)
            }
            state.cancelled = true
            state.stdoutEOF = true
            state.stderrEOF = true
            if state.started {
                return (true, false, process.processIdentifier)
            }
            return (false, state.continuation != nil, 0)
        }

        if action.shouldResumeImmediately {
            resumeIfNeeded()
            return
        }

        if action.shouldTerminate {
            clearReadabilityHandlers()
            terminateAndScheduleEscalation(pid: action.pid)
        }
    }

    func finishAndBuildResult() -> AsyncProcessResult {
        cleanupHandlers()
        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()
        return state.withLock { state in
            AsyncProcessResult(
                terminationStatus: state.terminationStatus,
                stdout: state.stdoutData,
                stderr: state.stderrData,
                timedOut: state.timedOut,
                cancelled: state.cancelled,
                truncatedStdout: state.truncatedStdout,
                launchError: state.launchError
            )
        }
    }

    private func handleStdoutReadable(_ handle: FileHandle) {
        guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
            handle.readabilityHandler = nil
            let cont = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.stdoutEOF = true
                return takeContinuationIfCompleteLocked(&state)
            }
            cont?.resume()
            return
        }

        let truncationAction = state.withLock { state -> (didTruncate: Bool, pid: Int32, cont: CheckedContinuation<Void, Never>?) in
            if state.timedOut || state.cancelled || state.truncatedStdout {
                return (false, 0, nil)
            }
            if let limit = maxStdoutBytes {
                let remaining = max(0, limit - state.stdoutData.count)
                if remaining > 0 {
                    if chunk.count <= remaining {
                        state.stdoutData.append(chunk)
                    } else {
                        state.stdoutData.append(chunk.prefix(remaining))
                    }
                }
                if state.stdoutData.count >= limit {
                    state.truncatedStdout = true
                    state.stdoutEOF = true
                    state.stderrEOF = true
                    let cont = takeContinuationIfCompleteLocked(&state)
                    return (true, state.started ? process.processIdentifier : 0, cont)
                }
            } else {
                state.stdoutData.append(chunk)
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
            let cont = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.stderrEOF = true
                return takeContinuationIfCompleteLocked(&state)
            }
            cont?.resume()
            return
        }

        state.withLock { state in
            if !state.timedOut && !state.cancelled && !state.truncatedStdout {
                state.stderrData.append(chunk)
            }
        }
    }

    private func handleProcessTerminated(status: Int32) {
        let decision = state.withLock { state -> (cont: CheckedContinuation<Void, Never>?, needDrainFallback: Bool) in
            state.processTerminated = true
            state.terminationStatus = status
            if let cont = takeContinuationIfCompleteLocked(&state) {
                return (cont, false)
            }
            return (nil, !state.resumed)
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

        let shouldSchedule = state.withLock { state -> Bool in
            if state.killScheduled || state.processTerminated || state.resumed {
                return false
            }
            state.killScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        let grace = terminationGraceSeconds
        escalationQueue.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self else { return }
            let stillRunning = self.state.withLock { !$0.processTerminated && !$0.resumed }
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
        let cont = state.withLock { state in
            takeContinuationLocked(&state)
        }
        cont?.resume()
    }

    private func takeContinuationIfCompleteLocked(_ state: inout State) -> CheckedContinuation<Void, Never>? {
        guard state.processTerminated, state.stdoutEOF, state.stderrEOF else { return nil }
        return takeContinuationLocked(&state)
    }

    private func takeContinuationLocked(_ state: inout State) -> CheckedContinuation<Void, Never>? {
        guard !state.resumed, let cont = state.continuation else { return nil }
        state.resumed = true
        state.continuation = nil
        return cont
    }
}
