import Darwin
import Foundation
import GotooAI

internal enum ResumablePTYTransferRunner {
    enum StreamConfiguration: Sendable {
        case standardErrorPTY
        case standardOutputPTY(stdinScript: Data)
    }

    enum FailureDecision: Sendable {
        case retry
        case fail(FileOpError)
    }

    struct Attempt: Sendable {
        let executableURL: URL
        let arguments: [String]
        let environment: [String: String]?
        let streamConfiguration: StreamConfiguration
        let cleanup: (@Sendable () -> Void)?
        let onSuccessOutput: (@Sendable (String) -> Void)?
        let evaluateFailure: @Sendable (Int32, String) -> FailureDecision

        init(
            executableURL: URL,
            arguments: [String],
            environment: [String: String]? = nil,
            streamConfiguration: StreamConfiguration,
            cleanup: (@Sendable () -> Void)? = nil,
            onSuccessOutput: (@Sendable (String) -> Void)? = nil,
            evaluateFailure: @escaping @Sendable (Int32, String) -> FailureDecision
        ) {
            self.executableURL = executableURL
            self.arguments = arguments
            self.environment = environment
            self.streamConfiguration = streamConfiguration
            self.cleanup = cleanup
            self.onSuccessOutput = onSuccessOutput
            self.evaluateFailure = evaluateFailure
        }
    }

    struct Configuration: Sendable {
        let localDownloadURL: URL?
        let inactivityTimeout: TimeInterval
        let touchWatchdogOnNonProgressChunk: Bool
        let launchErrorAction: String
        let timeoutMessage: String
        let cancelledMessage: String
        let pollInterval: TimeInterval
        let terminateGracePeriod: TimeInterval
        let killGracePeriod: TimeInterval

        init(
            localDownloadURL: URL? = nil,
            inactivityTimeout: TimeInterval = 60,
            touchWatchdogOnNonProgressChunk: Bool = false,
            launchErrorAction: String,
            timeoutMessage: String,
            cancelledMessage: String,
            pollInterval: TimeInterval = 0.5,
            terminateGracePeriod: TimeInterval = 0.8,
            killGracePeriod: TimeInterval = 0.5
        ) {
            self.localDownloadURL = localDownloadURL
            self.inactivityTimeout = inactivityTimeout
            self.touchWatchdogOnNonProgressChunk = touchWatchdogOnNonProgressChunk
            self.launchErrorAction = launchErrorAction
            self.timeoutMessage = timeoutMessage
            self.cancelledMessage = cancelledMessage
            self.pollInterval = max(0.05, pollInterval)
            self.terminateGracePeriod = max(0.05, terminateGracePeriod)
            self.killGracePeriod = max(0.05, killGracePeriod)
        }
    }

    static func run(
        configuration: Configuration,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        parseProgress: (@Sendable (String) -> SFTPProgressParser.Sample?)? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        prepareAttempt: @Sendable () -> Result<Attempt, FileOpError>
    ) -> OpResult {
        while true {
            if isCancelled() {
                return .failure(FileOpError(message: configuration.cancelledMessage))
            }
            if !waitIfPaused() || isCancelled() {
                return .failure(FileOpError(message: configuration.cancelledMessage))
            }

            let attempt: Attempt
            switch prepareAttempt() {
            case .success(let prepared):
                attempt = prepared
            case .failure(let error):
                return .failure(error)
            }

            let outcome = runAttempt(
                attempt,
                configuration: configuration,
                isCancelled: isCancelled,
                isPaused: isPaused,
                parseProgress: parseProgress,
                onProgress: onProgress,
                onProcessCreated: onProcessCreated
            )
            switch outcome {
            case .retry:
                continue
            case .finished(let result):
                return result
            }
        }
    }

    private enum AttemptOutcome {
        case retry
        case finished(OpResult)
    }

    private static func runAttempt(
        _ attempt: Attempt,
        configuration: Configuration,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        parseProgress: (@Sendable (String) -> SFTPProgressParser.Sample?)?,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onProcessCreated: (@Sendable (Process) -> Void)?
    ) -> AttemptOutcome {
        defer {
            attempt.cleanup?()
        }

        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        let usePTY = (openpty(&masterFD, &slaveFD, nil, nil, &ws) == 0)
        let process = Process()
        process.executableURL = attempt.executableURL
        process.arguments = attempt.arguments
        if let environment = attempt.environment {
            process.environment = environment
        }

        let fallbackPipe: Pipe?
        let masterHandle: FileHandle
        let slaveHandle: FileHandle?
        if usePTY {
            fallbackPipe = nil
            masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
            slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)
        } else {
            let pipe = Pipe()
            fallbackPipe = pipe
            masterHandle = pipe.fileHandleForReading
            slaveHandle = nil
        }

        let inPipe: Pipe?
        let errPipe: Pipe?
        let stdinScript: Data?
        let bufferPTYOutputAsError: Bool

        switch attempt.streamConfiguration {
        case .standardErrorPTY:
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            if let slaveHandle {
                process.standardError = slaveHandle
            } else {
                process.standardError = fallbackPipe
            }
            inPipe = nil
            errPipe = nil
            stdinScript = nil
            bufferPTYOutputAsError = true
        case .standardOutputPTY(let script):
            let stdinPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardError = stderrPipe
            if let slaveHandle {
                process.standardOutput = slaveHandle
            } else {
                process.standardOutput = fallbackPipe
            }
            inPipe = stdinPipe
            errPipe = stderrPipe
            stdinScript = script
            bufferPTYOutputAsError = false
        }

        let errBox = LockedDataBuffer()
        if let errPipe {
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                errBox.append(chunk)
            }
        }

        defer {
            errPipe?.fileHandleForReading.readabilityHandler = nil
            try? errPipe?.fileHandleForReading.close()
            try? inPipe?.fileHandleForWriting.close()
            try? masterHandle.close()
            try? slaveHandle?.close()
        }

        let finishSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finishSem.signal() }

        do {
            if isCancelled() {
                errPipe?.fileHandleForReading.readabilityHandler = nil
                try? errPipe?.fileHandleForReading.close()
                try? errPipe?.fileHandleForWriting.close()
                try? inPipe?.fileHandleForReading.close()
                try? inPipe?.fileHandleForWriting.close()
                try? fallbackPipe?.fileHandleForWriting.close()
                return .finished(.failure(FileOpError(message: configuration.cancelledMessage)))
            }
            try process.run()
            onProcessCreated?(process)
            if let slaveHandle {
                try? slaveHandle.close()
            }
        } catch {
            errPipe?.fileHandleForReading.readabilityHandler = nil
            try? errPipe?.fileHandleForReading.close()
            try? errPipe?.fileHandleForWriting.close()
            try? inPipe?.fileHandleForReading.close()
            try? inPipe?.fileHandleForWriting.close()
            try? fallbackPipe?.fileHandleForWriting.close()
            try? masterHandle.close()
            try? slaveHandle?.close()
            return .finished(.failure(FileOpError.from(error, action: configuration.launchErrorAction)))
        }

        let watchdog = TransferInactivityWatchdog(inactivityTimeout: configuration.inactivityTimeout)
        let readFD = masterHandle.fileDescriptor
        let readDoneSem = DispatchSemaphore(value: 0)
        let touchOnNonProgress = configuration.touchWatchdogOnNonProgressChunk

        DispatchQueue.global(qos: .utility).async {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(readFD, &buffer, buffer.count)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                let chunk = Data(bytes: buffer, count: n)
                if bufferPTYOutputAsError {
                    errBox.append(chunk)
                }
                if let text = String(data: chunk, encoding: .utf8),
                    let sample = parseProgress?(text)
                {
                    watchdog.recordBytes(sample.transferredBytes)
                    onProgress?(sample.fraction, sample.transferredBytes, sample.estimatedTotalBytes)
                } else if touchOnNonProgress {
                    watchdog.touch()
                }
            }
            readDoneSem.signal()
        }

        if let inPipe, let stdinScript {
            try? inPipe.fileHandleForWriting.write(contentsOf: stdinScript)
            try? inPipe.fileHandleForWriting.close()
        }

        var timedOut = false
        var wasPaused = false
        while finishSem.wait(timeout: .now() + configuration.pollInterval) == .timedOut {
            if isCancelled() {
                process.terminate()
                _ = finishSem.wait(timeout: .now() + 1.0)
                break
            }
            let pausedNow = isPaused()
            if pausedNow && !wasPaused {
                wasPaused = true
                watchdog.pause()
                process.terminate()
                _ = finishSem.wait(timeout: .now() + 1.0)
                break
            } else if !pausedNow && wasPaused {
                wasPaused = false
                watchdog.resume()
            }
            if let localDownloadURL = configuration.localDownloadURL,
                let localSize = try? FileManager.default.attributesOfItem(atPath: localDownloadURL.path)[.size] as? Int64,
                localSize > 0
            {
                watchdog.recordBytes(localSize)
            }
            if watchdog.hasTimedOut() {
                timedOut = true
                process.terminate()
                if finishSem.wait(timeout: .now() + configuration.terminateGracePeriod) == .timedOut {
                    let pid = process.processIdentifier
                    if pid > 0 {
                        _ = kill(pid, SIGKILL)
                        _ = finishSem.wait(timeout: .now() + configuration.killGracePeriod)
                    }
                }
                break
            }
        }

        _ = readDoneSem.wait(timeout: .now() + 1.0)
        if let errPipe {
            errPipe.fileHandleForReading.readabilityHandler = nil
            errBox.append((try? errPipe.fileHandleForReading.readToEnd()) ?? Data())
            try? errPipe.fileHandleForReading.close()
        }
        try? masterHandle.close()

        if isCancelled() {
            return .finished(.failure(FileOpError(message: configuration.cancelledMessage)))
        }
        if wasPaused || isPaused() {
            return .retry
        }
        if timedOut {
            return .finished(.failure(FileOpError(message: configuration.timeoutMessage)))
        }
        if process.terminationStatus == 0 {
            if let onSuccessOutput = attempt.onSuccessOutput {
                let output = String(data: errBox.snapshot(), encoding: .utf8) ?? ""
                onSuccessOutput(output)
            }
            return .finished(.success(()))
        }

        let errorOutput = String(data: errBox.snapshot(), encoding: .utf8) ?? ""
        switch attempt.evaluateFailure(process.terminationStatus, errorOutput) {
        case .retry:
            return .retry
        case .fail(let error):
            return .finished(.failure(error))
        }
    }
}
