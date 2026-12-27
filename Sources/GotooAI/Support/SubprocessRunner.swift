import Darwin
import Foundation

package enum SubprocessRunner {
    package enum StandardInput: Sendable {
        case inherit
        case nullDevice
        case data(Data)
    }

    package struct Timeout: Sendable {
        package let duration: TimeInterval
        package let terminateGracePeriod: TimeInterval
        package let killGracePeriod: TimeInterval

        package init(duration: TimeInterval, terminateGracePeriod: TimeInterval = 0.5, killGracePeriod: TimeInterval = 0.3) {
            self.duration = duration
            self.terminateGracePeriod = terminateGracePeriod
            self.killGracePeriod = killGracePeriod
        }
    }

    package struct Options: Sendable {
        package let standardInput: StandardInput
        package let captureStandardOutput: Bool
        package let captureStandardError: Bool
        package let timeout: Timeout?
        package let beforeRun: (@Sendable (Process) -> Void)?
        package let afterRun: (@Sendable (Process) -> Void)?
        package let onStdoutChunk: (@Sendable (Data) -> Void)?

        package init(
            standardInput: StandardInput = .inherit,
            captureStandardOutput: Bool = true,
            captureStandardError: Bool = true,
            timeout: Timeout? = nil,
            beforeRun: (@Sendable (Process) -> Void)? = nil,
            afterRun: (@Sendable (Process) -> Void)? = nil,
            onStdoutChunk: (@Sendable (Data) -> Void)? = nil
        ) {
            self.standardInput = standardInput
            self.captureStandardOutput = captureStandardOutput
            self.captureStandardError = captureStandardError
            self.timeout = timeout
            self.beforeRun = beforeRun
            self.afterRun = afterRun
            self.onStdoutChunk = onStdoutChunk
        }
    }

    package struct Result: Sendable {
        package let terminationStatus: Int32
        package let terminationReason: Process.TerminationReason
        package let stdout: Data
        package let stderr: Data
        package let timedOut: Bool

        package init(
            terminationStatus: Int32,
            terminationReason: Process.TerminationReason,
            stdout: Data,
            stderr: Data,
            timedOut: Bool
        ) {
            self.terminationStatus = terminationStatus
            self.terminationReason = terminationReason
            self.stdout = stdout
            self.stderr = stderr
            self.timedOut = timedOut
        }
    }

    package static func run(_ process: Process, options: Options = Options()) throws -> Result {
        let outPipe: Pipe? = options.captureStandardOutput ? Pipe() : nil
        let errPipe: Pipe? = options.captureStandardError ? Pipe() : nil
        if let outPipe {
            process.standardOutput = outPipe
        }
        if let errPipe {
            process.standardError = errPipe
        }

        let inPipe: Pipe?
        let stdinData: Data?
        switch options.standardInput {
        case .inherit:
            inPipe = nil
            stdinData = nil
        case .nullDevice:
            process.standardInput = FileHandle.nullDevice
            inPipe = nil
            stdinData = nil
        case .data(let data):
            let pipe = Pipe()
            process.standardInput = pipe
            inPipe = pipe
            stdinData = data
        }

        let outBox = outPipe != nil ? LockedDataBuffer() : nil
        let errBox = errPipe != nil ? LockedDataBuffer() : nil
        let outHandle = outPipe?.fileHandleForReading
        let errHandle = errPipe?.fileHandleForReading
        let drainGroup = DispatchGroup()

        if let outHandle, let outBox {
            attachDrainHandler(handle: outHandle, buffer: outBox, group: drainGroup, onChunk: options.onStdoutChunk)
        }
        if let errHandle, let errBox {
            attachDrainHandler(handle: errHandle, buffer: errBox, group: drainGroup)
        }

        let finishSem: DispatchSemaphore?
        if options.timeout != nil {
            let semaphore = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in semaphore.signal() }
            finishSem = semaphore
        } else {
            finishSem = nil
        }

        defer {
            outHandle?.readabilityHandler = nil
            errHandle?.readabilityHandler = nil
            if let outBox, outBox.finishOnce() { drainGroup.leave() }
            if let errBox, errBox.finishOnce() { drainGroup.leave() }
            try? outHandle?.close()
            try? errHandle?.close()
            try? inPipe?.fileHandleForWriting.close()
        }

        options.beforeRun?(process)

        do {
            try process.run()
        } catch {
            try? outPipe?.fileHandleForWriting.close()
            try? errPipe?.fileHandleForWriting.close()
            try? inPipe?.fileHandleForReading.close()
            throw error
        }

        options.afterRun?(process)

        if let inPipe, let stdinData {
            try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
            try? inPipe.fileHandleForWriting.close()
        }

        if let timeout = options.timeout, let finishSem {
            if finishSem.wait(timeout: .now() + timeout.duration) == .timedOut {
                let pid = process.processIdentifier
                if pid > 0 { _ = kill(pid, SIGCONT) }
                process.terminate()
                if finishSem.wait(timeout: .now() + timeout.terminateGracePeriod) == .timedOut, pid > 0 {
                    _ = kill(pid, SIGKILL)
                    _ = finishSem.wait(timeout: .now() + timeout.killGracePeriod)
                }
                outHandle?.readabilityHandler = nil
                errHandle?.readabilityHandler = nil
                let isStillRunning = process.isRunning
                return Result(
                    terminationStatus: isStillRunning ? -1 : process.terminationStatus,
                    terminationReason: isStillRunning ? .uncaughtSignal : process.terminationReason,
                    stdout: outBox?.snapshot() ?? Data(),
                    stderr: errBox?.snapshot() ?? Data(),
                    timedOut: true
                )
            }
        } else {
            process.waitUntilExit()
        }

        _ = drainGroup.wait(timeout: .now() + 2.0)
        outHandle?.readabilityHandler = nil
        errHandle?.readabilityHandler = nil
        if let outBox, outBox.finishOnce() { drainGroup.leave() }
        if let errBox, errBox.finishOnce() { drainGroup.leave() }

        if let outHandle, let outBox, let remainingOut = try? outHandle.readToEnd(), !remainingOut.isEmpty {
            outBox.append(remainingOut)
            options.onStdoutChunk?(remainingOut)
        }
        if let errHandle, let errBox, let remainingErr = try? errHandle.readToEnd(), !remainingErr.isEmpty {
            errBox.append(remainingErr)
        }

        return Result(
            terminationStatus: process.terminationStatus,
            terminationReason: process.terminationReason,
            stdout: outBox?.snapshot() ?? Data(),
            stderr: errBox?.snapshot() ?? Data(),
            timedOut: false
        )
    }

    private static func attachDrainHandler(
        handle: FileHandle,
        buffer: LockedDataBuffer,
        group: DispatchGroup,
        onChunk: (@Sendable (Data) -> Void)? = nil
    ) {
        group.enter()
        handle.readabilityHandler = { readableHandle in
            let chunk = readableHandle.availableData
            if chunk.isEmpty {
                readableHandle.readabilityHandler = nil
                if buffer.finishOnce() {
                    group.leave()
                }
            } else {
                buffer.append(chunk)
                onChunk?(chunk)
            }
        }
    }
}
