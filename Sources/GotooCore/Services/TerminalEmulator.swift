import Darwin
import Foundation

// MARK: - PTY 子进程会话

/// 基于 `openpty` + `posix_spawn` 的安全伪终端会话（不在多线程 AppKit 进程中调用 fork）。
public final class TerminalPTYSession: @unchecked Sendable {

    public var onOutput: (@Sendable (Data) -> Void)?
    public var onExit: (@Sendable (Int32) -> Void)?

    private let lock = NSLock()
    private var masterFD: Int32 = -1
    private var childPID: pid_t = -1
    private var readSource: DispatchSourceRead?
    private var _isRunning = false
    private let readQueue = DispatchQueue(label: "com.gotoo.terminal.pty", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "com.gotoo.terminal.pty.write", qos: .userInteractive)

    public init() {}

    deinit {
        terminate()
    }

    public var isRunning: Bool {
        lock.withLock { _isRunning }
    }

    /// 仅当 Shell 本身就是当前 controlling tty 的前台进程组（或在无 controlling tty 时无活跃子进程）时才认为处于空闲提示符，避免打断 vim/top/构建任务。
    public var isShellIdleAtPrompt: Bool {
        let snapshot: (fd: Int32, pid: pid_t) = lock.withLock {
            guard _isRunning, masterFD >= 0, childPID > 0 else { return (-1, -1) }
            return (masterFD, childPID)
        }
        guard snapshot.fd >= 0, snapshot.pid > 0 else { return false }

        let fg = tcgetpgrp(snapshot.fd)
        if fg > 0 {
            return fg == snapshot.pid
        }
        var childPids = [pid_t](repeating: 0, count: 16)
        let count = proc_listchildpids(snapshot.pid, &childPids, Int32(childPids.count * MemoryLayout<pid_t>.size))
        return count <= 0
    }

    public var foregroundProcessName: String? {
        let snapshot: (fd: Int32, pid: pid_t) = lock.withLock {
            guard _isRunning, masterFD >= 0, childPID > 0 else { return (-1, -1) }
            return (masterFD, childPID)
        }
        guard snapshot.fd >= 0, snapshot.pid > 0 else { return nil }
        let fg = tcgetpgrp(snapshot.fd)
        guard fg > 0, fg != snapshot.pid else { return nil }
        var nameBuf = [CChar](repeating: 0, count: 256)
        let len = proc_name(fg, &nameBuf, UInt32(nameBuf.count))
        guard len > 0 else { return nil }
        let bytes = nameBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        let raw = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    public func start(shell: String, workingDirectory: URL, cols: Int, rows: Int) throws {
        let shellURL = URL(fileURLWithPath: shell)
        let shellName = shellURL.lastPathComponent
        if shellName == "fish" || shellName == "nu" {
            try startProcess(
                executable: shell,
                arguments: ["-l"],
                argv0: shell,
                workingDirectory: workingDirectory,
                cols: cols,
                rows: rows
            )
        } else {
            try startProcess(
                executable: shell,
                arguments: [],
                argv0: "-" + shellName,
                workingDirectory: workingDirectory,
                cols: cols,
                rows: rows
            )
        }
    }

    public func startProcess(
        executable: String,
        arguments: [String],
        argv0: String? = nil,
        workingDirectory: URL,
        extraEnvironment: [String: String] = [:],
        cols: Int,
        rows: Int
    ) throws {
        terminate()

        let safeCols = UInt16(clamping: max(10, cols))
        let safeRows = UInt16(clamping: max(4, rows))
        var master: Int32 = -1
        var slave: Int32 = -1
        var ws = winsize(ws_row: safeRows, ws_col: safeCols, ws_xpixel: 0, ws_ypixel: 0)

        guard openpty(&master, &slave, nil, nil, &ws) == 0 else {
            throw FileOpError(message: "创建伪终端失败 (errno=\(errno))")
        }

        guard let slavePtr = ttyname(slave) else {
            close(master)
            close(slave)
            throw FileOpError(message: "获取伪终端设备路径失败")
        }
        let slaveName = String(cString: slavePtr)

        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
        let currentFlags = fcntl(master, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(master, F_SETFL, currentFlags | O_NONBLOCK)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, slaveName, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO)

        let fm = FileManager.default
        let cwd: String = {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: workingDirectory.path, isDirectory: &isDir), isDir.boolValue {
                return workingDirectory.path
            }
            return fm.homeDirectoryForCurrentUser.path
        }()
        if #available(macOS 26.0, *) {
            posix_spawn_file_actions_addchdir(&actions, cwd)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, cwd)
        }

        var argvStorage: [UnsafeMutablePointer<CChar>?] = [strdup(argv0 ?? executable)]
        for arg in arguments {
            argvStorage.append(strdup(arg))
        }
        argvStorage.append(nil)
        defer {
            for ptr in argvStorage { free(ptr) }
        }

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Gotoo"
        env["PWD"] = cwd
        if env["LANG"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        var envStorage: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envStorage.append(nil)
        defer {
            for ptr in envStorage { free(ptr) }
        }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &actions, &attr, &argvStorage, &envStorage)
        close(slave)

        guard spawnResult == 0, pid > 0 else {
            close(master)
            throw FileOpError(message: "启动终端进程失败 (\(executable), errno=\(spawnResult))")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: readQueue)
        source.setEventHandler { [weak self] in
            self?.drainPTYOutput(fd: master)
        }
        source.setCancelHandler {
            close(master)
        }

        lock.withLock {
            self.masterFD = master
            self.childPID = pid
            self.readSource = source
            self._isRunning = true
        }
        source.resume()
    }

    public func write(_ string: String) {
        guard !string.isEmpty, let data = string.data(using: .utf8) else { return }
        write(data)
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        writeQueue.async { [weak self] in
            guard let self else { return }
            let fd = self.lock.withLock { self._isRunning ? self.masterFD : -1 }
            guard fd >= 0 else { return }

            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var offset = 0
                var retries = 0
                while offset < rawBuffer.count {
                    let remaining = rawBuffer.count - offset
                    let n = Darwin.write(fd, base.advanced(by: offset), remaining)
                    if n > 0 {
                        offset += n
                        retries = 0
                    } else if n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                        retries += 1
                        if retries > 64 { break }
                        usleep(500)
                    } else {
                        break
                    }
                }
            }
        }
    }

    public func resize(cols: Int, rows: Int) {
        let fd = lock.withLock { _isRunning ? masterFD : -1 }
        guard fd >= 0 else { return }
        var ws = winsize(
            ws_row: UInt16(clamping: max(4, rows)),
            ws_col: UInt16(clamping: max(10, cols)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        _ = ioctl(fd, TIOCSWINSZ, &ws)
    }

    public func terminate() {
        let snapshot: (pid: pid_t, source: DispatchSourceRead?) = lock.withLock {
            let p = childPID
            let s = readSource
            childPID = -1
            masterFD = -1
            readSource = nil
            _isRunning = false
            return (p, s)
        }

        if snapshot.pid > 0 {
            _ = kill(-snapshot.pid, SIGHUP)
        }
        snapshot.source?.cancel()

        if snapshot.pid > 0 {
            let pid = snapshot.pid
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                if waitpid(pid, &status, WNOHANG) == 0 {
                    usleep(120_000)
                    if waitpid(pid, &status, WNOHANG) == 0 {
                        _ = kill(-pid, SIGTERM)
                        usleep(80_000)
                        if waitpid(pid, &status, WNOHANG) == 0 {
                            _ = kill(-pid, SIGKILL)
                            _ = waitpid(pid, &status, 0)
                        }
                    }
                }
            }
        }
    }

    private func drainPTYOutput(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 16384)
        var collected = Data()
        var reachedEOF = false

        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                collected.append(contentsOf: buf[0..<n])
                if collected.count >= 65536 {
                    let chunk = collected
                    collected.removeAll(keepingCapacity: true)
                    onOutput?(chunk)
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

        if !collected.isEmpty {
            onOutput?(collected)
        }

        if reachedEOF {
            finishSessionOnEOF(expectedFD: fd)
        }
    }

    private func finishSessionOnEOF(expectedFD: Int32) {
        let snapshot: (pid: pid_t, source: DispatchSourceRead?, shouldNotify: Bool) = lock.withLock {
            guard masterFD == expectedFD else {
                return (-1, nil, false)
            }
            let p = childPID
            let s = readSource
            childPID = -1
            masterFD = -1
            readSource = nil
            _isRunning = false
            return (p, s, true)
        }

        guard snapshot.shouldNotify else { return }
        snapshot.source?.cancel()

        let exitCallback = onExit
        let pid = snapshot.pid
        if pid > 0 {
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                if waitpid(pid, &status, WNOHANG) == 0 {
                    usleep(20_000)
                    _ = waitpid(pid, &status, WNOHANG)
                }
                let exitCode: Int32
                if (status & 0x7f) == 0 {
                    exitCode = (status >> 8) & 0xff
                } else {
                    exitCode = 128 + (status & 0x7f)
                }
                exitCallback?(exitCode)
            }
        } else {
            exitCallback?(0)
        }
    }
}

// MARK: - VT100 / ANSI 屏幕缓冲与解析状态机

public enum TerminalColor: Equatable, Sendable {
    case defaultForeground
    case defaultBackground
    case ansi(UInt8)
    case palette256(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalCell: Equatable, Sendable {
    public var character: Character
    public var fg: TerminalColor
    public var bg: TerminalColor
    public var bold: Bool
    public var dim: Bool
    public var italic: Bool
    public var underline: Bool
    public var inverse: Bool
    public var strikethrough: Bool
    public var isWideContinuation: Bool

    public init(
        character: Character = " ",
        fg: TerminalColor = .defaultForeground,
        bg: TerminalColor = .defaultBackground,
        bold: Bool = false,
        dim: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        inverse: Bool = false,
        strikethrough: Bool = false,
        isWideContinuation: Bool = false
    ) {
        self.character = character
        self.fg = fg
        self.bg = bg
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
        self.strikethrough = strikethrough
        self.isWideContinuation = isWideContinuation
    }

    public static let empty = TerminalCell()
}

public struct TerminalPosition: Equatable, Hashable, Sendable, Comparable {
    public var row: Int
    public var col: Int

    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }

    public static func < (lhs: TerminalPosition, rhs: TerminalPosition) -> Bool {
        if lhs.row != rhs.row { return lhs.row < rhs.row }
        return lhs.col < rhs.col
    }
}

public struct TerminalDirtyState: Equatable, Sendable {
    public let rows: IndexSet
    public let fullRedraw: Bool

    public init(rows: IndexSet = IndexSet(), fullRedraw: Bool = false) {
        self.rows = rows
        self.fullRedraw = fullRedraw
    }

    public var isEmpty: Bool {
        !fullRedraw && rows.isEmpty
    }
}

/// 纯 Swift 实现的 VT100 / xterm-256color / TrueColor 屏幕缓冲与转义序列解析器。
@MainActor
public final class TerminalScreenBuffer {

    private enum ParserState {
        case ground
        case escape
        case escapeIntermediate
        case csiEntry
        case oscString
        case oscEscape
        case dcsIgnored
        case dcsEscape
    }

    private struct CursorSnapshot {
        var row: Int
        var col: Int
        var fg: TerminalColor
        var bg: TerminalColor
        var bold: Bool
        var dim: Bool
        var italic: Bool
        var underline: Bool
        var inverse: Bool
        var strikethrough: Bool
        var wrapPending: Bool
    }

    public private(set) var cols: Int
    public private(set) var rows: Int
    public private(set) var cursorRow: Int = 0
    public private(set) var cursorCol: Int = 0
    public private(set) var cursorVisible: Bool = true
    public private(set) var applicationCursorKeys: Bool = false
    public private(set) var bracketedPasteMode: Bool = false
    public private(set) var usingAlternateScreen: Bool = false
    public private(set) var title: String = ""
    public private(set) var reportedDirectory: URL?
    public private(set) var reportedDirectoryHost: String?
    public private(set) var osc133InPromptInput: Bool = false
    public private(set) var osc133CommandRunning: Bool = false
    public private(set) var lastCommandExitCode: Int?

    public var onResponse: ((String) -> Void)?
    public var onTitleChanged: ((String) -> Void)?
    public var onDirectoryChanged: ((URL) -> Void)?
    public var onPromptStateChanged: ((Bool) -> Void)?
    public var onCommandFinished: ((Int?) -> Void)?

    private var scrollbackStorage: [[TerminalCell]] = []
    private var scrollbackHead: Int = 0
    public var scrollback: [[TerminalCell]] {
        scrollbackHead == 0 ? scrollbackStorage : Array(scrollbackStorage[scrollbackHead...])
    }
    public private(set) var grid: [[TerminalCell]]
    private var altGrid: [[TerminalCell]]
    public private(set) var dirtyRows = IndexSet()
    public private(set) var needsFullRedraw: Bool = false

    private let maxScrollback = 2000
    private var scrollTop: Int = 0
    private var scrollBottom: Int
    private var wrapPending: Bool = false

    private var currentFG: TerminalColor = .defaultForeground
    private var currentBG: TerminalColor = .defaultBackground
    private var bold: Bool = false
    private var dim: Bool = false
    private var italic: Bool = false
    private var underline: Bool = false
    private var inverse: Bool = false
    private var strikethrough: Bool = false

    private var mainSavedCursor = CursorSnapshot(
        row: 0, col: 0, fg: .defaultForeground, bg: .defaultBackground, bold: false, dim: false, italic: false, underline: false, inverse: false,
        strikethrough: false, wrapPending: false)
    private var altSavedCursor = CursorSnapshot(
        row: 0, col: 0, fg: .defaultForeground, bg: .defaultBackground, bold: false, dim: false, italic: false, underline: false, inverse: false,
        strikethrough: false, wrapPending: false)

    private var parserState: ParserState = .ground
    private var pendingUTF8: [UInt8] = []
    private var expectedUTF8Count: Int = 0

    private var csiPrivatePrefix: UInt8?
    private var csiParams: [Int] = []
    private var csiCurrentParam: Int?
    private var csiIntermediate: [UInt8] = []
    private var oscBytes: [UInt8] = []

    public init(cols: Int = 80, rows: Int = 24) {
        let c = max(10, cols)
        let r = max(4, rows)
        self.cols = c
        self.rows = r
        self.scrollBottom = r - 1
        let emptyRow = Array(repeating: TerminalCell.empty, count: c)
        self.grid = Array(repeating: emptyRow, count: r)
        self.altGrid = Array(repeating: emptyRow, count: r)
    }

    public var totalLineCount: Int {
        let sbCount = scrollbackStorage.count - scrollbackHead
        return usingAlternateScreen ? rows : (sbCount + rows)
    }

    public func rowCells(atCombinedIndex index: Int) -> [TerminalCell] {
        if usingAlternateScreen {
            guard index >= 0, index < grid.count else { return [] }
            return grid[index]
        }
        let sbCount = scrollbackStorage.count - scrollbackHead
        if index < sbCount {
            return index >= 0 ? scrollbackStorage[scrollbackHead + index] : []
        }
        let gridIdx = index - sbCount
        guard gridIdx >= 0, gridIdx < grid.count else { return [] }
        return grid[gridIdx]
    }

    public func consumeDirtyState() -> TerminalDirtyState {
        let state = TerminalDirtyState(rows: dirtyRows, fullRedraw: needsFullRedraw)
        dirtyRows.removeAll()
        needsFullRedraw = false
        return state
    }

    private func markRowDirty(_ row: Int) {
        guard !needsFullRedraw, row >= 0, row < rows else { return }
        dirtyRows.insert(row)
    }

    private func markRowsDirty(_ range: ClosedRange<Int>) {
        guard !needsFullRedraw else { return }
        let lo = max(0, range.lowerBound)
        let hi = min(rows - 1, range.upperBound)
        guard lo <= hi else { return }
        dirtyRows.insert(integersIn: lo...hi)
    }

    private func markFullRedraw() {
        needsFullRedraw = true
        dirtyRows.removeAll()
    }

    public func clearScreenAndScrollback() {
        if !usingAlternateScreen {
            scrollbackStorage.removeAll(keepingCapacity: false)
            scrollbackHead = 0
        }
        grid = Self.makeGrid(cols: cols, rows: rows)
        cursorRow = 0
        cursorCol = 0
        wrapPending = false
        scrollTop = 0
        scrollBottom = rows - 1
        markFullRedraw()
    }

    public func resize(cols newCols: Int, rows newRows: Int) {
        let targetCols = max(10, newCols)
        let targetRows = max(4, newRows)
        if targetCols == cols && targetRows == rows { return }

        grid = Self.resizedGrid(grid, cols: targetCols, rows: targetRows)
        altGrid = Self.resizedGrid(altGrid, cols: targetCols, rows: targetRows)

        cols = targetCols
        rows = targetRows
        scrollTop = 0
        scrollBottom = targetRows - 1
        cursorRow = max(0, min(targetRows - 1, cursorRow))
        cursorCol = max(0, min(targetCols - 1, cursorCol))
        wrapPending = false
        markFullRedraw()
    }

    public func feed(_ string: String) {
        if let data = string.data(using: .utf8) {
            feed(data)
        }
    }

    public func feed(_ data: Data) {
        for byte in data {
            processByte(byte)
        }
    }

    public func allText() -> String {
        let total = totalLineCount
        guard total > 0 else { return "" }
        return text(from: TerminalPosition(row: 0, col: 0), to: TerminalPosition(row: total - 1, col: max(0, cols - 1)))
    }

    public func currentCursorLineText() -> String {
        guard cursorRow >= 0, cursorRow < grid.count else { return "" }
        let row = grid[cursorRow]
        var str = ""
        str.reserveCapacity(row.count)
        for cell in row where !cell.isWideContinuation {
            str.append(cell.character)
        }
        while str.last == " " {
            str.removeLast()
        }
        return str
    }

    public func textBeforeCursorOnCurrentLine() -> String {
        guard cursorRow >= 0, cursorRow < grid.count else { return "" }
        let row = grid[cursorRow]
        let limit = max(0, min(cursorCol, row.count))
        guard limit > 0 else { return "" }
        var str = ""
        str.reserveCapacity(limit)
        for c in 0..<limit {
            let cell = row[c]
            if cell.isWideContinuation { continue }
            str.append(cell.character)
        }
        return str
    }

    public func text(from start: TerminalPosition, to end: TerminalPosition) -> String {
        let a = min(start, end)
        let b = max(start, end)
        let total = totalLineCount
        guard total > 0 else { return "" }
        let startRow = max(0, min(total - 1, a.row))
        let endRow = max(0, min(total - 1, b.row))

        var lines: [String] = []
        for r in startRow...endRow {
            let row = rowCells(atCombinedIndex: r)
            guard !row.isEmpty else {
                lines.append("")
                continue
            }
            let c0 = (r == startRow) ? max(0, min(row.count - 1, a.col)) : 0
            let c1 = (r == endRow) ? max(0, min(row.count - 1, b.col)) : (row.count - 1)
            if c0 > c1 {
                lines.append("")
                continue
            }
            var str = ""
            for c in c0...c1 {
                let cell = row[c]
                if cell.isWideContinuation { continue }
                str.append(cell.character)
            }
            while str.last == " " {
                str.removeLast()
            }
            lines.append(str)
        }
        return lines.joined(separator: "\n")
    }

    public static func displayWidth(of scalar: Unicode.Scalar) -> Int {
        let v = scalar.value
        if v == 0 || v == 0x200D || (v >= 0xFE00 && v <= 0xFE0F) || (v >= 0xE0100 && v <= 0xE01EF) {
            return 0
        }
        let cat = scalar.properties.generalCategory
        if cat == .nonspacingMark || cat == .enclosingMark || cat == .format {
            return 0
        }
        if v < 0x1100 { return 1 }

        if (v >= 0x1100 && v <= 0x115F) || (v == 0x2329 || v == 0x232A) || (v >= 0x2E80 && v <= 0x303E) || (v >= 0x3040 && v <= 0xA4CF)
            || (v >= 0xAC00 && v <= 0xD7A3) || (v >= 0xF900 && v <= 0xFAFF) || (v >= 0xFE10 && v <= 0xFE19) || (v >= 0xFE30 && v <= 0xFE6F)
            || (v >= 0xFF00 && v <= 0xFF60) || (v >= 0xFFE0 && v <= 0xFFE6) || (v >= 0x1F300 && v <= 0x1FAFF) || (v >= 0x20000 && v <= 0x2FFFD)
            || (v >= 0x30000 && v <= 0x3FFFD)
        {
            return 2
        }
        switch v {
        case 0x231A, 0x231B, 0x23E9...0x23F3, 0x25FD, 0x25FE, 0x2614, 0x2615,
            0x2648...0x2653, 0x267F, 0x2693, 0x26A1, 0x26AA, 0x26AB, 0x26BD,
            0x26BE, 0x26C4, 0x26C5, 0x26CE, 0x26D4, 0x26EA, 0x26F2, 0x26F3,
            0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A, 0x270B, 0x2728, 0x274C,
            0x274E, 0x2753...0x2755, 0x2757, 0x2795...0x2797, 0x27B0, 0x27BF,
            0x2B1B, 0x2B1C, 0x2B50, 0x2B55:
            return 2
        default:
            return 1
        }
    }

    // MARK: - 字节流与转义解析

    private func processByte(_ byte: UInt8) {
        switch parserState {
        case .ground:
            processGroundByte(byte)

        case .escape:
            processEscapeByte(byte)

        case .escapeIntermediate:
            if byte >= 0x20 && byte <= 0x2F {
                return
            }
            parserState = .ground

        case .csiEntry:
            processCSIByte(byte)

        case .oscString:
            if byte == 0x07 {
                commitOSC()
                parserState = .ground
            } else if byte == 0x1B {
                parserState = .oscEscape
            } else {
                if oscBytes.count < 4096 {
                    oscBytes.append(byte)
                }
            }

        case .oscEscape:
            if byte == 0x5C {  // '\'
                commitOSC()
                parserState = .ground
            } else {
                // 未正常闭合，按新 ESC 处理
                oscBytes.removeAll(keepingCapacity: true)
                parserState = .escape
                processEscapeByte(byte)
            }

        case .dcsIgnored:
            if byte == 0x07 {
                parserState = .ground
            } else if byte == 0x1B {
                parserState = .dcsEscape
            }

        case .dcsEscape:
            if byte == 0x5C {
                parserState = .ground
            } else if byte != 0x1B {
                parserState = .dcsIgnored
            }
        }
    }

    private func processGroundByte(_ byte: UInt8) {
        if byte < 0x80 {
            if !pendingUTF8.isEmpty {
                pendingUTF8.removeAll(keepingCapacity: true)
                expectedUTF8Count = 0
                putScalar(Unicode.Scalar(0xFFFD)!)
            }
            switch byte {
            case 0x1B:  // ESC
                parserState = .escape
            case 0x0D:  // CR
                cursorCol = 0
                wrapPending = false
            case 0x0A, 0x0B, 0x0C:  // LF / VT / FF
                lineFeed()
            case 0x08:  // BS
                if wrapPending {
                    wrapPending = false
                } else if cursorCol > 0 {
                    cursorCol -= 1
                }
            case 0x09:  // TAB
                wrapPending = false
                let nextStop = min(cols - 1, ((cursorCol / 8) + 1) * 8)
                cursorCol = nextStop
            case 0x07, 0x00...0x06, 0x0E...0x1A, 0x1C...0x1F, 0x7F:
                break
            default:
                if let scalar = Unicode.Scalar(Int(byte)) {
                    putScalar(scalar)
                }
            }
            return
        }

        // 多字节 UTF-8 增量解码
        if pendingUTF8.isEmpty {
            if byte >= 0xC2 && byte <= 0xDF {
                pendingUTF8 = [byte]
                expectedUTF8Count = 2
            } else if byte >= 0xE0 && byte <= 0xEF {
                pendingUTF8 = [byte]
                expectedUTF8Count = 3
            } else if byte >= 0xF0 && byte <= 0xF4 {
                pendingUTF8 = [byte]
                expectedUTF8Count = 4
            } else {
                putScalar(Unicode.Scalar(0xFFFD)!)
            }
            return
        }

        if (byte & 0xC0) != 0x80 {
            pendingUTF8.removeAll(keepingCapacity: true)
            expectedUTF8Count = 0
            putScalar(Unicode.Scalar(0xFFFD)!)
            processGroundByte(byte)
            return
        }

        pendingUTF8.append(byte)
        if pendingUTF8.count == expectedUTF8Count {
            if let str = String(bytes: pendingUTF8, encoding: .utf8) {
                for scalar in str.unicodeScalars {
                    putScalar(scalar)
                }
            } else {
                putScalar(Unicode.Scalar(0xFFFD)!)
            }
            pendingUTF8.removeAll(keepingCapacity: true)
            expectedUTF8Count = 0
        }
    }

    private func processEscapeByte(_ byte: UInt8) {
        switch byte {
        case 0x5B:  // '[' CSI
            csiPrivatePrefix = nil
            csiParams.removeAll(keepingCapacity: true)
            csiCurrentParam = nil
            csiIntermediate.removeAll(keepingCapacity: true)
            parserState = .csiEntry

        case 0x5D:  // ']' OSC
            oscBytes.removeAll(keepingCapacity: true)
            parserState = .oscString

        case 0x50, 0x58, 0x5E, 0x5F:  // DCS / SOS / PM / APC
            parserState = .dcsIgnored

        case 0x20...0x2F:  // 字符集/中间字节，例如 ESC ( B
            parserState = .escapeIntermediate

        case 0x37:  // ESC 7 (DECSC)
            saveCursor()
            parserState = .ground

        case 0x38:  // ESC 8 (DECRC)
            restoreCursor()
            parserState = .ground

        case 0x44:  // ESC D (IND)
            lineFeed()
            parserState = .ground

        case 0x45:  // ESC E (NEL)
            cursorCol = 0
            lineFeed()
            parserState = .ground

        case 0x4D:  // ESC M (RI)
            reverseIndex()
            parserState = .ground

        case 0x63:  // ESC c (RIS)
            resetTerminal()
            parserState = .ground

        default:
            parserState = .ground
        }
    }

    private func processCSIByte(_ byte: UInt8) {
        if byte == 0x1B {
            parserState = .escape
            return
        }
        if byte >= 0x30 && byte <= 0x39 {
            let digit = Int(byte - 0x30)
            csiCurrentParam = min(99999, (csiCurrentParam ?? 0) * 10 + digit)
            return
        }
        if byte == 0x3B || byte == 0x3A {  // ';' or ':'
            csiParams.append(csiCurrentParam ?? 0)
            csiCurrentParam = nil
            return
        }
        if (byte >= 0x3C && byte <= 0x3F) && csiParams.isEmpty && csiCurrentParam == nil {
            csiPrivatePrefix = byte  // '?' '>' '<' '='
            return
        }
        if byte >= 0x20 && byte <= 0x2F {
            csiIntermediate.append(byte)
            return
        }
        if byte >= 0x40 && byte <= 0x7E {
            if let cur = csiCurrentParam {
                csiParams.append(cur)
            } else if !csiParams.isEmpty {
                csiParams.append(0)
            }
            dispatchCSI(finalByte: byte)
            parserState = .ground
            return
        }
        // 非法字节复位
        parserState = .ground
    }

    private func dispatchCSI(finalByte: UInt8) {
        if csiPrivatePrefix == 0x3F {  // '?'
            dispatchPrivateMode(finalByte: finalByte)
            return
        }
        if csiPrivatePrefix != nil {
            return
        }

        let p0 = csiParams.first ?? 0
        let p0One = max(1, p0)

        switch finalByte {
        case 0x41:  // A - CUU
            cursorRow = max(0, cursorRow - p0One)
            wrapPending = false
        case 0x42:  // B - CUD
            cursorRow = min(rows - 1, cursorRow + p0One)
            wrapPending = false
        case 0x43:  // C - CUF
            cursorCol = min(cols - 1, cursorCol + p0One)
            wrapPending = false
        case 0x44:  // D - CUB
            cursorCol = max(0, cursorCol - p0One)
            wrapPending = false
        case 0x45:  // E - CNL
            cursorRow = min(rows - 1, cursorRow + p0One)
            cursorCol = 0
            wrapPending = false
        case 0x46:  // F - CPL
            cursorRow = max(0, cursorRow - p0One)
            cursorCol = 0
            wrapPending = false
        case 0x47, 0x60:  // G / ` - CHA
            cursorCol = max(0, min(cols - 1, p0One - 1))
            wrapPending = false
        case 0x48, 0x66:  // H / f - CUP
            let r = max(1, csiParams.first ?? 1)
            let c = max(1, csiParams.count >= 2 ? csiParams[1] : 1)
            cursorRow = max(0, min(rows - 1, r - 1))
            cursorCol = max(0, min(cols - 1, c - 1))
            wrapPending = false
        case 0x64:  // d - VPA
            cursorRow = max(0, min(rows - 1, p0One - 1))
            wrapPending = false
        case 0x4A:  // J - ED
            eraseInDisplay(mode: p0)
        case 0x4B:  // K - EL
            eraseInLine(mode: p0)
        case 0x58:  // X - ECH
            let count = p0One
            let endCol = min(cols, cursorCol + count)
            for c in cursorCol..<endCol {
                clearCellWithCurrentBG(row: cursorRow, col: c)
            }
        case 0x4C:  // L - IL
            insertLines(count: p0One)
        case 0x4D:  // M - DL
            deleteLines(count: p0One)
        case 0x40:  // @ - ICH
            insertChars(count: p0One)
        case 0x50:  // P - DCH
            deleteChars(count: p0One)
        case 0x53:  // S - SU
            scrollUpRegion(top: scrollTop, bottom: scrollBottom, lines: p0One, pushScrollback: !usingAlternateScreen && scrollTop == 0)
        case 0x54:  // T - SD
            scrollDownRegion(top: scrollTop, bottom: scrollBottom, lines: p0One)
        case 0x72:  // r - DECSTBM
            let top = max(1, csiParams.first ?? 1) - 1
            let bottom = max(1, (csiParams.count >= 2 && csiParams[1] > 0) ? csiParams[1] : rows) - 1
            if top < bottom && bottom < rows {
                scrollTop = top
                scrollBottom = bottom
            } else {
                scrollTop = 0
                scrollBottom = rows - 1
            }
            cursorRow = 0
            cursorCol = 0
            wrapPending = false
        case 0x73:  // s
            saveCursor()
        case 0x75:  // u
            restoreCursor()
        case 0x6E:  // n - DSR
            if p0 == 6 {
                onResponse?("\u{1b}[\(cursorRow + 1);\(cursorCol + 1)R")
            } else if p0 == 5 {
                onResponse?("\u{1b}[0n")
            }
        case 0x6D:  // m - SGR
            applySGR(csiParams.isEmpty ? [0] : csiParams)
        default:
            break
        }
    }

    private func dispatchPrivateMode(finalByte: UInt8) {
        let enable: Bool
        switch finalByte {
        case 0x68: enable = true  // 'h'
        case 0x6C: enable = false  // 'l'
        default: return
        }

        for param in (csiParams.isEmpty ? [0] : csiParams) {
            switch param {
            case 1:  // DECCKM
                applicationCursorKeys = enable
            case 25:  // DECTCEM
                cursorVisible = enable
            case 47, 1047:
                setAlternateScreen(enable, saveCursorFirst: false)
            case 1049:
                setAlternateScreen(enable, saveCursorFirst: true)
            case 2004:
                bracketedPasteMode = enable
            default:
                break
            }
        }
    }

    private func commitOSC() {
        guard !oscBytes.isEmpty, let payload = String(bytes: oscBytes, encoding: .utf8) else {
            oscBytes.removeAll(keepingCapacity: true)
            return
        }
        oscBytes.removeAll(keepingCapacity: true)

        guard let semiIdx = payload.firstIndex(of: ";") else { return }
        let codeStr = String(payload[..<semiIdx])
        let arg = String(payload[payload.index(after: semiIdx)...])

        switch codeStr {
        case "0", "2":
            if title != arg {
                title = arg
                onTitleChanged?(arg)
            }
        case "7":
            if let url = URL(string: arg), url.isFileURL {
                let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines)
                let host = (rawHost?.isEmpty == false) ? rawHost : nil
                let std = url.standardizedFileURL
                if reportedDirectory?.path != std.path || reportedDirectoryHost != host {
                    reportedDirectoryHost = host
                    reportedDirectory = std
                    onDirectoryChanged?(std)
                }
            } else if arg.hasPrefix("/") {
                let std = URL(fileURLWithPath: arg).standardizedFileURL
                if reportedDirectory?.path != std.path || reportedDirectoryHost != nil {
                    reportedDirectoryHost = nil
                    reportedDirectory = std
                    onDirectoryChanged?(std)
                }
            }
        case "133":
            let parts = arg.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            guard let subcommand = parts.first, !subcommand.isEmpty else { return }
            switch subcommand {
            case "A":
                osc133InPromptInput = false
                osc133CommandRunning = false
                onPromptStateChanged?(false)
            case "B":
                osc133InPromptInput = true
                osc133CommandRunning = false
                onPromptStateChanged?(true)
            case "C":
                osc133InPromptInput = false
                osc133CommandRunning = true
                onPromptStateChanged?(false)
            case "D":
                let code: Int? = parts.count > 1 ? Int(parts[1]) : nil
                osc133InPromptInput = false
                osc133CommandRunning = false
                lastCommandExitCode = code
                onCommandFinished?(code)
            default:
                break
            }
        default:
            break
        }
    }

    // MARK: - SGR 属性

    private func applySGR(_ params: [Int]) {
        var idx = 0
        while idx < params.count {
            let code = params[idx]
            switch code {
            case 0:
                currentFG = .defaultForeground
                currentBG = .defaultBackground
                bold = false
                dim = false
                italic = false
                underline = false
                inverse = false
                strikethrough = false
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            case 4: underline = true
            case 7: inverse = true
            case 9: strikethrough = true
            case 21, 22: bold = false; dim = false
            case 23: italic = false
            case 24: underline = false
            case 27: inverse = false
            case 29: strikethrough = false
            case 30...37:
                currentFG = .ansi(UInt8(code - 30))
            case 38:
                if idx + 1 < params.count {
                    if params[idx + 1] == 5, idx + 2 < params.count {
                        currentFG = .palette256(UInt8(clamping: params[idx + 2]))
                        idx += 2
                    } else if params[idx + 1] == 2, idx + 4 < params.count {
                        currentFG = .rgb(
                            UInt8(clamping: params[idx + 2]),
                            UInt8(clamping: params[idx + 3]),
                            UInt8(clamping: params[idx + 4])
                        )
                        idx += 4
                    }
                }
            case 39:
                currentFG = .defaultForeground
            case 40...47:
                currentBG = .ansi(UInt8(code - 40))
            case 48:
                if idx + 1 < params.count {
                    if params[idx + 1] == 5, idx + 2 < params.count {
                        currentBG = .palette256(UInt8(clamping: params[idx + 2]))
                        idx += 2
                    } else if params[idx + 1] == 2, idx + 4 < params.count {
                        currentBG = .rgb(
                            UInt8(clamping: params[idx + 2]),
                            UInt8(clamping: params[idx + 3]),
                            UInt8(clamping: params[idx + 4])
                        )
                        idx += 4
                    }
                }
            case 49:
                currentBG = .defaultBackground
            case 90...97:
                currentFG = .ansi(UInt8(8 + code - 90))
            case 100...107:
                currentBG = .ansi(UInt8(8 + code - 100))
            default:
                break
            }
            idx += 1
        }
    }

    // MARK: - 文本写入与光标 / 滚动

    private func putScalar(_ scalar: Unicode.Scalar) {
        let width = Self.displayWidth(of: scalar)
        if width == 0 {
            if !wrapPending, cursorCol > 0, !grid[cursorRow][cursorCol - 1].isWideContinuation {
                let prev = grid[cursorRow][cursorCol - 1].character
                var combined = String(prev)
                combined.unicodeScalars.append(scalar)
                if let ch = combined.first {
                    grid[cursorRow][cursorCol - 1].character = ch
                    markRowDirty(cursorRow)
                }
            }
            return
        }

        if wrapPending {
            cursorCol = 0
            lineFeed()
            wrapPending = false
        }

        if width == 2 && cursorCol == cols - 1 {
            clearCellWithCurrentBG(row: cursorRow, col: cursorCol)
            cursorCol = 0
            lineFeed()
        }

        clearWideOverlapIfNeeded(row: cursorRow, col: cursorCol, width: width)

        let cell = TerminalCell(
            character: Character(scalar),
            fg: currentFG,
            bg: currentBG,
            bold: bold,
            dim: dim,
            italic: italic,
            underline: underline,
            inverse: inverse,
            strikethrough: strikethrough,
            isWideContinuation: false
        )
        grid[cursorRow][cursorCol] = cell

        if width == 2 && cursorCol + 1 < cols {
            grid[cursorRow][cursorCol + 1] = TerminalCell(
                character: " ",
                fg: currentFG,
                bg: currentBG,
                bold: bold,
                dim: dim,
                italic: italic,
                underline: underline,
                inverse: inverse,
                strikethrough: strikethrough,
                isWideContinuation: true
            )
        }
        markRowDirty(cursorRow)

        if cursorCol + width >= cols {
            cursorCol = cols - 1
            wrapPending = true
        } else {
            cursorCol += width
        }
    }

    private func clearWideOverlapIfNeeded(row: Int, col: Int, width: Int) {
        guard row >= 0, row < rows, col >= 0, col < cols else { return }
        var modified = false
        if grid[row][col].isWideContinuation && col > 0 {
            grid[row][col - 1] = blankCellWithCurrentBG()
            grid[row][col] = blankCellWithCurrentBG()
            modified = true
        } else if col + 1 < cols && grid[row][col + 1].isWideContinuation {
            grid[row][col + 1] = blankCellWithCurrentBG()
            modified = true
        }
        if width == 2 && col + 1 < cols {
            if col + 2 < cols && grid[row][col + 2].isWideContinuation {
                grid[row][col + 2] = blankCellWithCurrentBG()
                modified = true
            }
        }
        if modified {
            markRowDirty(row)
        }
    }

    private func lineFeed() {
        wrapPending = false
        if cursorRow == scrollBottom {
            scrollUpRegion(top: scrollTop, bottom: scrollBottom, lines: 1, pushScrollback: !usingAlternateScreen && scrollTop == 0)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        wrapPending = false
        if cursorRow == scrollTop {
            scrollDownRegion(top: scrollTop, bottom: scrollBottom, lines: 1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUpRegion(top: Int, bottom: Int, lines: Int, pushScrollback: Bool) {
        let t = max(0, min(rows - 1, top))
        let b = max(t, min(rows - 1, bottom))
        let count = min(lines, b - t + 1)
        guard count > 0 else { return }

        if pushScrollback {
            for r in t..<(t + count) {
                scrollbackStorage.append(grid[r])
            }
            let sbCount = scrollbackStorage.count - scrollbackHead
            if sbCount > maxScrollback {
                scrollbackHead += (sbCount - maxScrollback)
                if scrollbackHead >= 512 && scrollbackHead * 2 >= scrollbackStorage.count {
                    scrollbackStorage.removeFirst(scrollbackHead)
                    scrollbackHead = 0
                }
            }
        }

        if t <= b - count {
            for r in t...(b - count) {
                grid[r] = grid[r + count]
            }
        }
        let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
        for r in (b - count + 1)...b {
            grid[r] = blankRow
        }
        markRowsDirty(t...b)
    }

    private func scrollDownRegion(top: Int, bottom: Int, lines: Int) {
        let t = max(0, min(rows - 1, top))
        let b = max(t, min(rows - 1, bottom))
        let count = min(lines, b - t + 1)
        guard count > 0 else { return }

        if b - count >= t {
            for r in stride(from: b, through: t + count, by: -1) {
                grid[r] = grid[r - count]
            }
        }
        let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
        for r in t..<(t + count) {
            grid[r] = blankRow
        }
        markRowsDirty(t...b)
    }

    private func eraseInDisplay(mode: Int) {
        wrapPending = false
        switch mode {
        case 0:
            eraseInLine(mode: 0)
            let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
            if cursorRow + 1 < rows {
                for r in (cursorRow + 1)..<rows {
                    grid[r] = blankRow
                }
                markRowsDirty((cursorRow + 1)...(rows - 1))
            }
        case 1:
            let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
            if cursorRow > 0 {
                for r in 0..<cursorRow {
                    grid[r] = blankRow
                }
                markRowsDirty(0...(cursorRow - 1))
            }
            eraseInLine(mode: 1)
        case 2:
            grid = Self.makeGrid(cols: cols, rows: rows, template: blankCellWithCurrentBG())
            markFullRedraw()
        case 3:
            grid = Self.makeGrid(cols: cols, rows: rows, template: blankCellWithCurrentBG())
            if !usingAlternateScreen {
                scrollbackStorage.removeAll(keepingCapacity: false)
                scrollbackHead = 0
            }
            markFullRedraw()
        default:
            break
        }
    }

    private func eraseInLine(mode: Int) {
        wrapPending = false
        switch mode {
        case 0:
            if cursorCol > 0 && grid[cursorRow][cursorCol].isWideContinuation {
                grid[cursorRow][cursorCol - 1] = blankCellWithCurrentBG()
            }
            for c in cursorCol..<cols {
                grid[cursorRow][c] = blankCellWithCurrentBG()
            }
            markRowDirty(cursorRow)
        case 1:
            if cursorCol + 1 < cols && grid[cursorRow][cursorCol + 1].isWideContinuation {
                grid[cursorRow][cursorCol + 1] = blankCellWithCurrentBG()
            }
            for c in 0...min(cols - 1, cursorCol) {
                grid[cursorRow][c] = blankCellWithCurrentBG()
            }
            markRowDirty(cursorRow)
        case 2:
            grid[cursorRow] = Array(repeating: blankCellWithCurrentBG(), count: cols)
            markRowDirty(cursorRow)
        default:
            break
        }
    }

    private func insertLines(count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        scrollDownRegion(top: cursorRow, bottom: scrollBottom, lines: count)
    }

    private func deleteLines(count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        scrollUpRegion(top: cursorRow, bottom: scrollBottom, lines: count, pushScrollback: false)
    }

    private func insertChars(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        for c in stride(from: cols - 1, through: cursorCol + n, by: -1) {
            grid[cursorRow][c] = grid[cursorRow][c - n]
        }
        for c in cursorCol..<(cursorCol + n) {
            grid[cursorRow][c] = blankCellWithCurrentBG()
        }
        markRowDirty(cursorRow)
    }

    private func deleteChars(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        for c in cursorCol..<(cols - n) {
            grid[cursorRow][c] = grid[cursorRow][c + n]
        }
        for c in (cols - n)..<cols {
            grid[cursorRow][c] = blankCellWithCurrentBG()
        }
        markRowDirty(cursorRow)
    }

    private func saveCursor() {
        let snap = CursorSnapshot(
            row: cursorRow, col: cursorCol,
            fg: currentFG, bg: currentBG,
            bold: bold, dim: dim, italic: italic, underline: underline, inverse: inverse, strikethrough: strikethrough,
            wrapPending: wrapPending
        )
        if usingAlternateScreen {
            altSavedCursor = snap
        } else {
            mainSavedCursor = snap
        }
    }

    private func restoreCursor() {
        let snap = usingAlternateScreen ? altSavedCursor : mainSavedCursor
        cursorRow = max(0, min(rows - 1, snap.row))
        cursorCol = max(0, min(cols - 1, snap.col))
        currentFG = snap.fg
        currentBG = snap.bg
        bold = snap.bold
        dim = snap.dim
        italic = snap.italic
        underline = snap.underline
        inverse = snap.inverse
        strikethrough = snap.strikethrough
        wrapPending = snap.wrapPending
    }

    private func setAlternateScreen(_ enable: Bool, saveCursorFirst: Bool) {
        if enable == usingAlternateScreen { return }
        if enable {
            if saveCursorFirst { saveCursor() }
            swap(&grid, &altGrid)
            grid = Self.makeGrid(cols: cols, rows: rows)
            usingAlternateScreen = true
            scrollTop = 0
            scrollBottom = rows - 1
            cursorRow = 0
            cursorCol = 0
            wrapPending = false
        } else {
            swap(&grid, &altGrid)
            usingAlternateScreen = false
            scrollTop = 0
            scrollBottom = rows - 1
            if saveCursorFirst {
                restoreCursor()
            } else {
                cursorRow = max(0, min(rows - 1, cursorRow))
                cursorCol = max(0, min(cols - 1, cursorCol))
            }
            wrapPending = false
        }
        markFullRedraw()
    }

    private func resetTerminal() {
        grid = Self.makeGrid(cols: cols, rows: rows)
        altGrid = Self.makeGrid(cols: cols, rows: rows)
        usingAlternateScreen = false
        scrollTop = 0
        scrollBottom = rows - 1
        cursorRow = 0
        cursorCol = 0
        cursorVisible = true
        applicationCursorKeys = false
        bracketedPasteMode = false
        wrapPending = false
        osc133InPromptInput = false
        osc133CommandRunning = false
        lastCommandExitCode = nil
        reportedDirectoryHost = nil
        applySGR([0])
        markFullRedraw()
    }

    private func clearCellWithCurrentBG(row: Int, col: Int) {
        guard row >= 0, row < rows, col >= 0, col < cols else { return }
        grid[row][col] = blankCellWithCurrentBG()
        markRowDirty(row)
    }

    private func blankCellWithCurrentBG() -> TerminalCell {
        TerminalCell(
            character: " ",
            fg: .defaultForeground,
            bg: currentBG
        )
    }

    private static func makeGrid(cols: Int, rows: Int, template: TerminalCell = .empty) -> [[TerminalCell]] {
        let row = Array(repeating: template, count: cols)
        return Array(repeating: row, count: rows)
    }

    private static func resizedGrid(_ old: [[TerminalCell]], cols: Int, rows: Int) -> [[TerminalCell]] {
        var result = makeGrid(cols: cols, rows: rows)
        let copyRows = min(rows, old.count)
        for r in 0..<copyRows {
            let copyCols = min(cols, old[r].count)
            for c in 0..<copyCols {
                result[r][c] = old[r][c]
            }
            if cols < old[r].count && cols > 0 && result[r][cols - 1].isWideContinuation {
                result[r][cols - 1] = .empty
            }
        }
        return result
    }
}
