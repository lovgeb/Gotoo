import Darwin
import Foundation

internal enum SubprocessRunner {
    enum StandardInput: Sendable {
        case inherit
        case nullDevice
        case data(Data)
    }

    struct Timeout: Sendable {
        let duration: TimeInterval
        let terminateGracePeriod: TimeInterval
        let killGracePeriod: TimeInterval

        init(duration: TimeInterval, terminateGracePeriod: TimeInterval = 0.5, killGracePeriod: TimeInterval = 0.3) {
            self.duration = duration
            self.terminateGracePeriod = terminateGracePeriod
            self.killGracePeriod = killGracePeriod
        }
    }

    struct Options: Sendable {
        let standardInput: StandardInput
        let captureStandardOutput: Bool
        let timeout: Timeout?
        let beforeRun: (@Sendable (Process) -> Void)?
        let afterRun: (@Sendable (Process) -> Void)?
        let onStdoutChunk: (@Sendable (Data) -> Void)?

        init(
            standardInput: StandardInput = .inherit,
            captureStandardOutput: Bool = true,
            timeout: Timeout? = nil,
            beforeRun: (@Sendable (Process) -> Void)? = nil,
            afterRun: (@Sendable (Process) -> Void)? = nil,
            onStdoutChunk: (@Sendable (Data) -> Void)? = nil
        ) {
            self.standardInput = standardInput
            self.captureStandardOutput = captureStandardOutput
            self.timeout = timeout
            self.beforeRun = beforeRun
            self.afterRun = afterRun
            self.onStdoutChunk = onStdoutChunk
        }
    }

    struct Result: Sendable {
        let terminationStatus: Int32
        let terminationReason: Process.TerminationReason
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
    }

    static func run(_ process: Process, options: Options = Options()) throws -> Result {
        let outPipe: Pipe? = options.captureStandardOutput ? Pipe() : nil
        let errPipe = Pipe()
        if let outPipe {
            process.standardOutput = outPipe
        }
        process.standardError = errPipe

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
        let errBox = LockedDataBuffer()
        let outHandle = outPipe?.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let drainGroup = DispatchGroup()

        if let outHandle, let outBox {
            attachDrainHandler(handle: outHandle, buffer: outBox, group: drainGroup, onChunk: options.onStdoutChunk)
        }
        attachDrainHandler(handle: errHandle, buffer: errBox, group: drainGroup)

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
            errHandle.readabilityHandler = nil
            if let outBox, outBox.finishOnce() { drainGroup.leave() }
            if errBox.finishOnce() { drainGroup.leave() }
            try? outHandle?.close()
            try? errHandle.close()
            try? inPipe?.fileHandleForWriting.close()
        }

        options.beforeRun?(process)

        do {
            try process.run()
        } catch {
            try? outPipe?.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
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
                errHandle.readabilityHandler = nil
                let isStillRunning = process.isRunning
                return Result(
                    terminationStatus: isStillRunning ? -1 : process.terminationStatus,
                    terminationReason: isStillRunning ? .uncaughtSignal : process.terminationReason,
                    stdout: outBox?.snapshot() ?? Data(),
                    stderr: errBox.snapshot(),
                    timedOut: true
                )
            }
        } else {
            process.waitUntilExit()
        }

        _ = drainGroup.wait(timeout: .now() + 2.0)
        outHandle?.readabilityHandler = nil
        errHandle.readabilityHandler = nil
        if let outBox, outBox.finishOnce() { drainGroup.leave() }
        if errBox.finishOnce() { drainGroup.leave() }

        if let outHandle, let outBox, let remainingOut = try? outHandle.readToEnd(), !remainingOut.isEmpty {
            outBox.append(remainingOut)
            options.onStdoutChunk?(remainingOut)
        }
        if let remainingErr = try? errHandle.readToEnd(), !remainingErr.isEmpty {
            errBox.append(remainingErr)
        }

        return Result(
            terminationStatus: process.terminationStatus,
            terminationReason: process.terminationReason,
            stdout: outBox?.snapshot() ?? Data(),
            stderr: errBox.snapshot(),
            timedOut: false
        )
    }

    enum PTYPasswordMode: Sendable, Equatable {
        /// Single password prompt (e.g. `unzip`, `7zz`, `unar`, `lsar`).
        /// Sends the password at most once and sends EOF on repeated prompts to fail fast on wrong passwords.
        case singlePrompt
        /// Two-step confirmation prompt (e.g. `zip -e`: `Enter password:` followed by `Verify password:`).
        case confirmPrompt
    }

    enum PTYPasswordPromptAction: Sendable, Equatable {
        case none
        case sendPassword
        case sendEOF
    }

    struct PTYPasswordPromptTracker: Sendable {
        let mode: PTYPasswordMode
        private var scanOffset = 0
        private var confirmStage = 0
        private(set) var sentPasswordCount = 0
        private(set) var sentEOFCount = 0

        init(mode: PTYPasswordMode) {
            self.mode = mode
        }

        var isConfirmCompleted: Bool {
            mode == .confirmPrompt && confirmStage >= 2
        }

        mutating func nextAction(for output: Data) -> PTYPasswordPromptAction {
            guard output.count > scanOffset else { return .none }
            let deltaText = String(decoding: output[scanOffset...], as: UTF8.self)

            switch mode {
            case .confirmPrompt:
                if confirmStage == 0, deltaText.contains("Enter password:") {
                    scanOffset = output.count
                    confirmStage = 1
                    sentPasswordCount += 1
                    return .sendPassword
                }
                if confirmStage == 1, deltaText.contains("Verify password:") {
                    scanOffset = output.count
                    confirmStage = 2
                    sentPasswordCount += 1
                    return .sendPassword
                }
                return .none

            case .singlePrompt:
                guard Self.containsSinglePasswordPrompt(deltaText) else {
                    return .none
                }
                scanOffset = output.count
                if sentPasswordCount == 0 {
                    sentPasswordCount = 1
                    return .sendPassword
                }
                sentEOFCount += 1
                return .sendEOF
            }
        }

        internal static func containsSinglePasswordPrompt(_ text: String) -> Bool {
            let normalized =
                text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = rawLine.trimmingCharacters(in: .whitespaces).lowercased()
                guard line.hasSuffix(":") else { continue }
                if line.contains("password") || line.contains("passphrase") || line.contains("reenter") {
                    return true
                }
            }
            return false
        }
    }

    struct PTYPasswordRequest: Sendable {
        let executableURL: URL
        let arguments: [String]
        let password: String
        let mode: PTYPasswordMode
        let environment: [String: String]?
        let currentDirectoryURL: URL?
        let captureStdout: Bool
        let maxStdoutBytes: Int?
        let promptTimeout: TimeInterval
        let beforeRun: (@Sendable (Process) -> Void)?
        let shouldCancel: (@Sendable () -> Bool)?

        init(
            executableURL: URL,
            arguments: [String],
            password: String,
            mode: PTYPasswordMode,
            environment: [String: String]? = nil,
            currentDirectoryURL: URL? = nil,
            captureStdout: Bool = true,
            maxStdoutBytes: Int? = nil,
            promptTimeout: TimeInterval = 15.0,
            beforeRun: (@Sendable (Process) -> Void)? = nil,
            shouldCancel: (@Sendable () -> Bool)? = nil
        ) {
            self.executableURL = executableURL
            self.arguments = arguments
            self.password = password
            self.mode = mode
            self.environment = environment
            self.currentDirectoryURL = currentDirectoryURL
            self.captureStdout = captureStdout
            self.maxStdoutBytes = maxStdoutBytes
            self.promptTimeout = promptTimeout
            self.beforeRun = beforeRun
            self.shouldCancel = shouldCancel
        }
    }

    struct PTYPasswordResult: Sendable {
        let terminationStatus: Int32
        let terminationReason: Process.TerminationReason
        let stdout: Data
        let stderr: Data
        let timedOutWaitingForPrompt: Bool
        let cancelled: Bool
        let truncatedStdout: Bool
    }

    enum PTYSpawnError: Error, LocalizedError, Sendable {
        case openPTYFailed(errno: Int32)
        case ttyNameFailed
        case pipeFailed(errno: Int32)
        case spawnFailed(errno: Int32)

        var errorDescription: String? {
            switch self {
            case .openPTYFailed(let err):
                return "Failed to create pseudoterminal (errno=\(err))"
            case .ttyNameFailed:
                return "Failed to get pseudoterminal device path"
            case .pipeFailed(let err):
                return "Failed to create stdout pipe (errno=\(err))"
            case .spawnFailed(let err):
                return "Failed to launch subprocess (errno=\(err))"
            }
        }
    }

    static func sanitizePTYErrorOutput(_ raw: String) -> String {
        let normalized =
            raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cleanedLines =
            normalized
            .components(separatedBy: "\n")
            .map { line -> String in
                var sanitized = line
                for prompt in ["Enter password:", "Verify password:"] {
                    sanitized = sanitized.replacingOccurrences(of: prompt, with: "")
                }
                return sanitized.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
        return cleanedLines.joined(separator: "\n")
    }

    static func runWithPTYPassword(_ request: PTYPasswordRequest) throws -> PTYPasswordResult {
        if request.shouldCancel?() == true {
            return PTYPasswordResult(
                terminationStatus: -1,
                terminationReason: .uncaughtSignal,
                stdout: Data(),
                stderr: Data(),
                timedOutWaitingForPrompt: false,
                cancelled: true,
                truncatedStdout: false
            )
        }

        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else {
            throw PTYSpawnError.openPTYFailed(errno: errno)
        }

        var masterOpen = true
        var slave: Int32 = -1
        var slaveOpen = false
        var stdoutReadFd: Int32 = -1
        var stdoutWriteFd: Int32 = -1
        defer {
            if slaveOpen, slave >= 0 {
                Darwin.close(slave)
            }
            if masterOpen, master >= 0 {
                Darwin.close(master)
            }
            if stdoutReadFd >= 0 {
                Darwin.close(stdoutReadFd)
            }
            if stdoutWriteFd >= 0 {
                Darwin.close(stdoutWriteFd)
            }
        }

        guard grantpt(master) == 0, unlockpt(master) == 0 else {
            throw PTYSpawnError.openPTYFailed(errno: errno)
        }
        guard let slavePtr = ptsname(master) else {
            throw PTYSpawnError.ttyNameFailed
        }
        let slaveName = String(cString: slavePtr)

        // Open slave with O_NOCTTY so the parent process never steals the controlling terminal.
        slave = Darwin.open(slaveName, O_RDWR | O_NOCTTY)
        guard slave >= 0 else {
            throw PTYSpawnError.openPTYFailed(errno: errno)
        }
        slaveOpen = true

        // Disable PTY echo before spawning so the password is never echoed into captured output.
        var tio = termios()
        if tcgetattr(slave, &tio) == 0 {
            tio.c_lflag &= ~tcflag_t(ECHO)
            _ = tcsetattr(slave, TCSANOW, &tio)
        }

        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
        let currentMasterFlags = fcntl(master, F_GETFL)
        if currentMasterFlags >= 0 {
            _ = fcntl(master, F_SETFL, currentMasterFlags | O_NONBLOCK)
        }

        let binaryStdoutFd: Int32 = 3
        if request.captureStdout {
            var pipeFds: [Int32] = [-1, -1]
            guard Darwin.pipe(&pipeFds) == 0 else {
                throw PTYSpawnError.pipeFailed(errno: errno)
            }
            stdoutReadFd = pipeFds[0]
            stdoutWriteFd = pipeFds[1]
            _ = fcntl(stdoutReadFd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(stdoutWriteFd, F_SETFD, FD_CLOEXEC)
            if stdoutWriteFd == binaryStdoutFd {
                let relocated = fcntl(stdoutWriteFd, F_DUPFD_CLOEXEC, binaryStdoutFd + 1)
                guard relocated >= 0 else {
                    throw PTYSpawnError.pipeFailed(errno: errno)
                }
                Darwin.close(stdoutWriteFd)
                stdoutWriteFd = relocated
            }
            let readFlags = fcntl(stdoutReadFd, F_GETFL)
            if readFlags >= 0 {
                _ = fcntl(stdoutReadFd, F_SETFL, readFlags | O_NONBLOCK)
            }
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        // Spawn via /usr/bin/script so the child acquires a real controlling terminal (/dev/tty)
        // on macOS while inheriting our outer no-echo PTY termios.
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, slaveName, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO)
        if request.captureStdout {
            posix_spawn_file_actions_adddup2(&actions, stdoutWriteFd, binaryStdoutFd)
            if stdoutReadFd != binaryStdoutFd {
                posix_spawn_file_actions_addclose(&actions, stdoutReadFd)
            }
            posix_spawn_file_actions_addclose(&actions, stdoutWriteFd)
        }

        if let cwd = request.currentDirectoryURL?.path {
            if #available(macOS 26.0, *) {
                posix_spawn_file_actions_addchdir(&actions, cwd)
            } else {
                posix_spawn_file_actions_addchdir_np(&actions, cwd)
            }
        }

        let scriptPath = "/usr/bin/script"
        let executablePath = request.executableURL.path
        var argvStorage: [UnsafeMutablePointer<CChar>?] = [
            strdup(scriptPath),
            strdup("-q"),
            strdup("/dev/null"),
        ]
        if request.captureStdout {
            argvStorage.append(contentsOf: [
                strdup("/bin/sh"),
                strdup("-c"),
                strdup(#"exec "$@" 1>&3 3>&-"#),
                strdup("_"),
                strdup(executablePath),
            ])
        } else {
            argvStorage.append(strdup(executablePath))
        }
        for arg in request.arguments {
            argvStorage.append(strdup(arg))
        }
        argvStorage.append(nil)
        defer {
            for ptr in argvStorage { free(ptr) }
        }

        var env = request.environment ?? ProcessInfo.processInfo.environment
        if let cwd = request.currentDirectoryURL?.path {
            env["PWD"] = cwd
        }
        var envStorage: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envStorage.append(nil)
        defer {
            for ptr in envStorage { free(ptr) }
        }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, scriptPath, &actions, &attr, &argvStorage, &envStorage)
        Darwin.close(slave)
        slaveOpen = false
        if stdoutWriteFd >= 0 {
            Darwin.close(stdoutWriteFd)
            stdoutWriteFd = -1
        }

        guard spawnResult == 0, pid > 0 else {
            throw PTYSpawnError.spawnFailed(errno: spawnResult)
        }

        let proxy = PTYProcessProxy(
            executableURL: request.executableURL,
            arguments: request.arguments,
            currentDirectoryURL: request.currentDirectoryURL,
            pid: pid
        )
        request.beforeRun?(proxy)

        var passwordLine = Data((request.password + "\n").utf8)
        let eofBytes = Data([0x04, 0x0a])
        defer {
            if !passwordLine.isEmpty {
                passwordLine.resetBytes(in: 0..<passwordLine.count)
            }
        }

        var ptyOutput = Data()
        var stdoutData = Data()
        var promptTracker = PTYPasswordPromptTracker(mode: request.mode)
        let promptWaitStart = Date()
        var status: Int32 = 0
        var childReaped = false
        var timedOutWaitingForPrompt = false
        var eofSentAt: Date?
        var cancelled = false
        var truncatedStdout = false
        var ptyEOF = false
        var stdoutEOF = !request.captureStdout
        let readBufferSize = 4096
        var readBuffer = [UInt8](repeating: 0, count: readBufferSize)

        func drainNonBlocking(fd: Int32, into buffer: inout Data, maxBytes: Int? = nil) -> (reachedEOF: Bool, reachedLimit: Bool) {
            var reachedEOF = false
            var reachedLimit = false
            while true {
                if let limit = maxBytes, buffer.count >= limit {
                    reachedLimit = true
                    break
                }
                let toRead: Int
                if let limit = maxBytes {
                    toRead = min(readBufferSize, limit - buffer.count)
                } else {
                    toRead = readBufferSize
                }
                let n = Darwin.read(fd, &readBuffer, toRead)
                if n > 0 {
                    buffer.append(contentsOf: readBuffer[0..<n])
                    if let limit = maxBytes, buffer.count >= limit {
                        reachedLimit = true
                        break
                    }
                } else if n == 0 {
                    reachedEOF = true
                    break
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                        break
                    }
                    reachedEOF = true
                    break
                }
            }
            return (reachedEOF, reachedLimit)
        }

        while true {
            if request.shouldCancel?() == true || proxy.wasTerminationRequested {
                cancelled = true
                break
            }

            var pollfds: [pollfd] = []
            var masterIndex: Int?
            var stdoutIndex: Int?
            if !ptyEOF {
                masterIndex = pollfds.count
                pollfds.append(pollfd(fd: master, events: Int16(POLLIN), revents: 0))
            }
            if !stdoutEOF && stdoutReadFd >= 0 {
                stdoutIndex = pollfds.count
                pollfds.append(pollfd(fd: stdoutReadFd, events: Int16(POLLIN), revents: 0))
            }

            if !pollfds.isEmpty {
                let pollTimeoutMs: Int32 = promptTracker.isConfirmCompleted ? 200 : 100
                let ready = poll(&pollfds, nfds_t(pollfds.count), pollTimeoutMs)
                if ready > 0 {
                    if let idx = masterIndex {
                        let revents = pollfds[idx].revents
                        if (revents & Int16(POLLIN)) != 0 {
                            let drained = drainNonBlocking(fd: master, into: &ptyOutput)
                            if drained.reachedEOF {
                                ptyEOF = true
                            }
                        }
                        if (revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                            _ = drainNonBlocking(fd: master, into: &ptyOutput)
                            ptyEOF = true
                        }
                    }
                    if let idx = stdoutIndex {
                        let revents = pollfds[idx].revents
                        if (revents & Int16(POLLIN)) != 0 {
                            let drained = drainNonBlocking(fd: stdoutReadFd, into: &stdoutData, maxBytes: request.maxStdoutBytes)
                            if drained.reachedLimit {
                                truncatedStdout = true
                                break
                            }
                            if drained.reachedEOF {
                                stdoutEOF = true
                            }
                        }
                        if (revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                            let drained = drainNonBlocking(fd: stdoutReadFd, into: &stdoutData, maxBytes: request.maxStdoutBytes)
                            if drained.reachedLimit {
                                truncatedStdout = true
                                break
                            }
                            stdoutEOF = true
                        }
                    }
                } else if ready < 0 && errno != EINTR {
                    ptyEOF = true
                    stdoutEOF = true
                }
            }

            if !ptyOutput.isEmpty {
                while true {
                    let action = promptTracker.nextAction(for: ptyOutput)
                    switch action {
                    case .none:
                        break
                    case .sendPassword:
                        if !writeAllToPTY(fd: master, data: passwordLine) {
                            ptyEOF = true
                        }
                        continue
                    case .sendEOF:
                        if promptTracker.sentEOFCount >= 3 {
                            ptyEOF = true
                            break
                        }
                        if eofSentAt == nil {
                            eofSentAt = Date()
                        }
                        if !writeAllToPTY(fd: master, data: eofBytes) {
                            ptyEOF = true
                        }
                        continue
                    }
                    break
                }
            }

            if promptTracker.sentEOFCount >= 3 {
                break
            }

            if !childReaped {
                let waitResult = waitpid(pid, &status, WNOHANG)
                if waitResult == pid {
                    childReaped = true
                    if !ptyEOF {
                        _ = drainNonBlocking(fd: master, into: &ptyOutput)
                        ptyEOF = true
                    }
                    if !stdoutEOF && stdoutReadFd >= 0 {
                        let drained = drainNonBlocking(fd: stdoutReadFd, into: &stdoutData, maxBytes: request.maxStdoutBytes)
                        if drained.reachedLimit {
                            truncatedStdout = true
                        }
                        stdoutEOF = true
                    }
                    break
                }
            }

            if ptyEOF && stdoutEOF {
                break
            }

            if request.mode == .confirmPrompt
                && !promptTracker.isConfirmCompleted
                && Date().timeIntervalSince(promptWaitStart) >= request.promptTimeout
            {
                timedOutWaitingForPrompt = true
                break
            }

            if let eofSentAt, Date().timeIntervalSince(eofSentAt) >= 2.0 {
                break
            }
        }

        if masterOpen {
            Darwin.close(master)
            masterOpen = false
        }
        if stdoutReadFd >= 0 {
            Darwin.close(stdoutReadFd)
            stdoutReadFd = -1
        }

        if timedOutWaitingForPrompt || cancelled || truncatedStdout || promptTracker.sentEOFCount >= 3 || eofSentAt != nil {
            if !childReaped {
                terminateAndReapChild(pid: pid, status: &status)
                childReaped = true
            }
        } else if !childReaped {
            reapChildProcess(pid: pid, status: &status)
            childReaped = true
        }
        proxy.markExited()

        let signalNumber = status & 0x7f
        let terminatedBySignal = signalNumber != 0 && signalNumber != 0x7f
        let exitCode = (status >> 8) & 0xff
        let terminationReason: Process.TerminationReason = terminatedBySignal ? .uncaughtSignal : .exit
        let wasCancelled = cancelled || proxy.wasTerminationRequested

        return PTYPasswordResult(
            terminationStatus: terminatedBySignal ? signalNumber : exitCode,
            terminationReason: terminationReason,
            stdout: stdoutData,
            stderr: ptyOutput,
            timedOutWaitingForPrompt: timedOutWaitingForPrompt,
            cancelled: wasCancelled,
            truncatedStdout: truncatedStdout
        )
    }

    private final class PTYProcessProxy: Process, @unchecked Sendable {
        private let lock = NSLock()
        private var _executableURL: URL?
        private var _arguments: [String]?
        private var _currentDirectoryURL: URL?
        private let _pid: Int32
        private var _isRunning = true
        private var _terminationRequested = false

        init(executableURL: URL, arguments: [String], currentDirectoryURL: URL?, pid: pid_t) {
            self._executableURL = executableURL
            self._arguments = arguments
            self._currentDirectoryURL = currentDirectoryURL
            self._pid = pid
            super.init()
        }

        override var executableURL: URL? {
            get { lock.withLock { _executableURL } }
            set { lock.withLock { _executableURL = newValue } }
        }

        override var arguments: [String]? {
            get { lock.withLock { _arguments } }
            set { lock.withLock { _arguments = newValue } }
        }

        override var currentDirectoryURL: URL? {
            get { lock.withLock { _currentDirectoryURL } }
            set { lock.withLock { _currentDirectoryURL = newValue } }
        }

        override var processIdentifier: Int32 {
            _pid
        }

        override var isRunning: Bool {
            lock.withLock { _isRunning }
        }

        var wasTerminationRequested: Bool {
            lock.withLock { _terminationRequested }
        }

        func markExited() {
            lock.withLock { _isRunning = false }
        }

        override func terminate() {
            let shouldKill = lock.withLock { () -> Bool in
                _terminationRequested = true
                return _isRunning && _pid > 0
            }
            if shouldKill {
                _ = kill(_pid, SIGTERM)
            }
        }

        override func interrupt() {
            let shouldKill = lock.withLock { _isRunning && _pid > 0 }
            if shouldKill {
                _ = kill(_pid, SIGINT)
            }
        }

        override func suspend() -> Bool {
            let shouldKill = lock.withLock { _isRunning && _pid > 0 }
            guard shouldKill else { return false }
            return kill(_pid, SIGSTOP) == 0
        }

        override func resume() -> Bool {
            let shouldKill = lock.withLock { _isRunning && _pid > 0 }
            guard shouldKill else { return false }
            return kill(_pid, SIGCONT) == 0
        }
    }

    private static func writeAllToPTY(fd: Int32, data: Data, timeoutSeconds: TimeInterval = 5.0) -> Bool {
        guard !data.isEmpty else { return true }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var offset = 0
            while offset < rawBuffer.count {
                let remaining = rawBuffer.count - offset
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    let remainingTime = deadline.timeIntervalSinceNow
                    guard remainingTime > 0 else { return false }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let timeoutMs = Int32(min(max(remainingTime * 1000, 1), 200))
                    let ready = poll(&pfd, 1, timeoutMs)
                    if ready < 0 && errno != EINTR {
                        return false
                    }
                    if ready > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        return false
                    }
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static func reapChildProcess(pid: pid_t, status: inout Int32) {
        while true {
            let result = waitpid(pid, &status, 0)
            if result == -1 && errno == EINTR {
                continue
            }
            break
        }
    }

    private static func terminateAndReapChild(pid: pid_t, status: inout Int32) {
        _ = kill(pid, SIGTERM)
        for _ in 0..<20 {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result == -1 && errno != EINTR) {
                return
            }
            usleep(50_000)
        }
        _ = kill(pid, SIGKILL)
        reapChildProcess(pid: pid, status: &status)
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
