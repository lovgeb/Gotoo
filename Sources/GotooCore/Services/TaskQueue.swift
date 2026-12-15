import AppKit
import Foundation

/// 后台任务队列（复制 / 移动 / 压缩 / 解压）。
/// 完整实现 FIFO 调度、并发限制（maxConcurrent）、取消、真实子任务回调与任务窗状态刷新。
@MainActor
public final class TaskQueue {

    public static let shared = TaskQueue()

    public enum Kind: String, Sendable {
        case copy = "复制"
        case move = "移动"
        case compress = "压缩"
        case extract = "解压"
        case download = "下载"
        case upload = "上传"
    }

    public enum State: Sendable {
        case waiting
        case running
        case finished
        case cancelled
        case failed(String)

        public var isActive: Bool {
            switch self {
            case .waiting, .running: return true
            default: return false
            }
        }
    }

    public final class TaskItem: Identifiable, @unchecked Sendable {
        public let id = UUID()
        public let kind: Kind
        public let title: String
        public let destination: URL
        public let sourceDirectories: [URL]
        public var state: State = .waiting
        public var progress: Double = 0
        public var detailText: String = "等待队列"
        public var bytesCompleted: Int64 = 0
        public var bytesTotal: Int64 = 0
        public var bytesPerSecond: Double = 0
        public var startedAt: Date?
        public var finishedAt: Date?

        private let lock = NSLock()
        private var _isCancelled: Bool = false
        private var _activeProcess: Process?
        private var _cancelHook: (() -> Void)?
        private var _completedPairs: [(from: URL, to: URL)] = []
        fileprivate var workClosure: (@Sendable (TaskItem) -> OpResult)?
        fileprivate var asyncWorkClosure: (@Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)?

        public var isCancelled: Bool {
            get { lock.withLock { _isCancelled } }
            set { lock.withLock { _isCancelled = newValue } }
        }

        public var activeProcess: Process? {
            get { lock.withLock { _activeProcess } }
            set { lock.withLock { _activeProcess = newValue } }
        }

        public var cancelHook: (() -> Void)? {
            get { lock.withLock { _cancelHook } }
            set { lock.withLock { _cancelHook = newValue } }
        }

        public var completedPairs: [(from: URL, to: URL)] {
            get { lock.withLock { _completedPairs } }
            set { lock.withLock { _completedPairs = newValue } }
        }

        public init(kind: Kind, title: String, destination: URL, sourceDirectories: [URL] = []) {
            self.kind = kind
            self.title = title
            self.destination = destination
            self.sourceDirectories = sourceDirectories
        }

        public var transferSummary: String {
            guard bytesTotal > 0 else { return detailText }
            let doneStr = ByteCountFormatter.string(fromByteCount: bytesCompleted, countStyle: .file)
            let totalStr = ByteCountFormatter.string(fromByteCount: bytesTotal, countStyle: .file)
            if bytesPerSecond > 1024 {
                let speedStr = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
                return "\(doneStr) / \(totalStr) · \(speedStr)/s"
            }
            return "\(doneStr) / \(totalStr)"
        }

        public var stateText: String {
            switch state {
            case .waiting: return "等待中"
            case .running:
                return bytesTotal > 0 ? transferSummary : detailText
            case .finished: return "已完成"
            case .cancelled: return "已取消"
            case .failed(let message): return "失败：\(message)"
            }
        }

        public var durationText: String {
            guard let startedAt else { return "—" }
            let end = finishedAt ?? Date()
            return String(format: "%.1f 秒", end.timeIntervalSince(startedAt))
        }
    }

    public private(set) var tasks: [TaskItem] = []
    public var notificationService: NotificationService = .shared
    public var maxConcurrent: Int = 2 {
        didSet { pump() }
    }

    private var runningCount = 0
    private var changeListeners: [UUID: () -> Void] = [:]
    public var onDestinationUpdated: ((URL) -> Void)?
    public var onTransferCompleted: ((Kind, [(from: URL, to: URL)]) -> Void)?
    public var onTaskFailed: ((TaskItem, String) -> Void)?

    public init() {}

    @discardableResult
    public func addChangeListener(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        changeListeners[id] = listener
        return id
    }

    public func removeChangeListener(_ id: UUID) {
        changeListeners[id] = nil
    }

    private func emitChange() {
        for listener in changeListeners.values {
            listener()
        }
    }

    public var activeCount: Int {
        tasks.filter { $0.state.isActive }.count
    }

    // MARK: - 入队

    @discardableResult
    public func enqueue(
        _ items: [FileEntry],
        kind: Kind,
        destination: URL,
        conflictPolicy: ConflictPolicy = .keepBoth,
        archiveFormat: ArchiveFormat = .zip,
        archiveName: String? = nil,
        excludePatterns: [String] = [".DS_Store", "__MACOSX", "*/.DS_Store"],
        password: String? = nil
    ) -> TaskItem {
        let title = "\(kind.rawValue) \(items.count) 项 → \(destination.lastPathComponent)"
        let urls = items.map(\.url)
        var seenDirs = Set<String>()
        var sourceDirs: [URL] = []
        for u in urls where u.isFileURL {
            let parent = u.deletingLastPathComponent()
            let key = parent.standardizedFileURL.path
            if seenDirs.insert(key).inserted {
                sourceDirs.append(parent)
            }
        }
        let task = TaskItem(kind: kind, title: title, destination: destination, sourceDirectories: sourceDirs)

        task.workClosure = { taskItem in
            switch kind {
            case .copy:
                return Self.runPerItemTransfer(urls: urls, destination: destination, isMove: false, conflictPolicy: conflictPolicy, task: taskItem)
            case .move:
                return Self.runPerItemTransfer(urls: urls, destination: destination, isMove: true, conflictPolicy: conflictPolicy, task: taskItem)
            case .compress:
                let baseName = archiveName ?? (items.count == 1 ? items[0].name : "GotooArchive")
                let ext = archiveFormat.fileExtension
                let rawFileName = baseName.hasSuffix(".\(ext)") ? baseName : "\(baseName).\(ext)"
                let archiveURL = FileService.uniqueTarget(destination, rawFileName)
                return FileService.compress(
                    items,
                    to: archiveURL,
                    format: archiveFormat,
                    excludePatterns: excludePatterns,
                    password: password,
                    processHandler: { proc in
                        taskItem.activeProcess = proc
                        if taskItem.isCancelled { proc.terminate() }
                    }
                )
            case .extract:
                guard let first = items.first else { return .success(()) }
                let stem = Self.stripArchiveExtensions(first.name)
                let targetDir = FileService.uniqueTarget(destination, stem)
                return FileService.extract(
                    first,
                    to: targetDir,
                    processHandler: { proc in
                        taskItem.activeProcess = proc
                        if taskItem.isCancelled { proc.terminate() }
                    }
                )
            case .download, .upload:
                return .success(())
            }
        }

        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    /// 将远程下载/上传任务加入统一并发任务队列，支持流式字节进度汇报与取消钩子。
    @discardableResult
    public func enqueueRemoteTransfer(
        kind: Kind,
        title: String,
        destination: URL,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) -> OpResult
    ) -> TaskItem {
        let task = TaskItem(kind: kind, title: title, destination: destination)
        let accumulator = TransferAccumulator()
        task.workClosure = { [weak self] taskItem in
            let report: @Sendable (Double, Int64, Int64) -> Void = { [weak self] ratio, done, total in
                let now = Date()
                let elapsed = max(0.05, now.timeIntervalSince(accumulator.startedAt))
                let speed = done > 0 ? Double(done) / elapsed : 0
                let shouldEmit = accumulator.lock.withLock { () -> Bool in
                    if ratio < 1.0 && now.timeIntervalSince(accumulator.lastEmit) < 0.08 {
                        return false
                    }
                    accumulator.copied = done
                    accumulator.lastEmit = now
                    return true
                }
                guard shouldEmit else { return }
                DispatchQueue.main.async {
                    taskItem.progress = ratio
                    taskItem.bytesCompleted = done
                    taskItem.bytesTotal = total
                    taskItem.bytesPerSecond = speed
                    self?.emitChange()
                }
            }
            return work(taskItem, report)
        }
        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    /// 将异步远程云盘传输任务加入统一并发队列（使用 Swift Task 挂起而不阻塞 GCD 工作线程）。
    @discardableResult
    public func enqueueAsyncRemoteTransfer(
        kind: Kind,
        title: String,
        destination: URL,
        work: @escaping @Sendable (TaskItem, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult
    ) -> TaskItem {
        let task = TaskItem(kind: kind, title: title, destination: destination)
        task.asyncWorkClosure = work
        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    /// 供测试或自定义后台步骤直接入队。
    @discardableResult
    public func enqueueCustom(
        kind: Kind,
        title: String,
        destination: URL,
        work: @escaping @Sendable () -> OpResult
    ) -> TaskItem {
        let task = TaskItem(kind: kind, title: title, destination: destination)
        task.workClosure = { _ in work() }
        tasks.append(task)
        emitChange()
        pump()
        return task
    }

    private nonisolated static func stripArchiveExtensions(_ name: String) -> String {
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz"] where lower.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        return (name as NSString).deletingPathExtension
    }

    private final class TransferAccumulator: @unchecked Sendable {
        let lock = NSLock()
        var copied: Int64 = 0
        var lastEmit = Date(timeIntervalSince1970: 0)
        let startedAt = Date()
    }

    private nonisolated static func runPerItemTransfer(
        urls: [URL],
        destination: URL,
        isMove: Bool,
        conflictPolicy: ConflictPolicy,
        task: TaskItem?
    ) -> OpResult {
        guard !urls.isEmpty else { return .success(()) }
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            return .failure(FileOpError(message: "目标目录不存在：\(destination.path)"))
        }

        let sameVolumeFlags = urls.map { isMove && FileService.areOnSameVolume($0, destination) }
        let allSameVolumeMoves = sameVolumeFlags.allSatisfy { $0 }
        let totalBytes: Int64 = allSameVolumeMoves ? 0 : max(0, FileService.totalByteSize(of: urls))
        let totalCount = Double(urls.count)
        let acc = TransferAccumulator()
        var transferred: [(from: URL, to: URL)] = []
        var failures: [String] = []

        if totalBytes > 0 {
            DispatchQueue.main.async {
                guard let task, case .running = task.state else { return }
                task.bytesTotal = totalBytes
                TaskQueue.shared.emitChange()
            }
        }

        for (index, src) in urls.enumerated() {
            if let task, task.isCancelled {
                task.completedPairs = transferred
                return .failure(FileOpError(message: "任务已取消"))
            }
            if FileService.isSelfOrDescendant(source: src, destination: destination) {
                failures.append("\(src.lastPathComponent)：不能将文件夹\(isMove ? "移动" : "复制")到自身或子目录内")
                continue
            }
            let isSameParent = FileDragDrop.isSameParentDirectory(src, destination: destination)
            if isMove && isSameParent {
                continue
            }
            let target: URL
            if !isMove && isSameParent {
                target = FileService.uniqueCopyName(destination, src.lastPathComponent, fm)
            } else if let resolved = FileService.resolveTarget(destination: destination, name: src.lastPathComponent, policy: conflictPolicy, fm: fm) {
                target = resolved
            } else {
                continue
            }

            let fileName = src.lastPathComponent
            let sameVolume = sameVolumeFlags[index]

            if sameVolume {
                do {
                    if FileService.isSameFile(src, target) {
                        if src.path != target.path {
                            let tmp = target.deletingLastPathComponent().appendingPathComponent(".gotoo-tmp-\(UUID().uuidString)")
                            try fm.moveItem(at: src, to: tmp)
                            try fm.moveItem(at: tmp, to: target)
                        }
                    } else if conflictPolicy == .overwrite && FileService.itemExistsAtPath(target.path, fm: fm) {
                        let backup = target.deletingLastPathComponent().appendingPathComponent(".gotoo-tmp-\(UUID().uuidString)")
                        try fm.moveItem(at: target, to: backup)
                        do {
                            try fm.moveItem(at: src, to: target)
                            try? fm.removeItem(at: backup)
                        } catch {
                            try? fm.moveItem(at: backup, to: target)
                            throw error
                        }
                    } else {
                        try fm.moveItem(at: src, to: target)
                    }
                    transferred.append((from: src, to: target))
                    let prog = Double(index + 1) / totalCount
                    DispatchQueue.main.async {
                        guard let task, case .running = task.state else { return }
                        task.progress = prog
                        task.detailText = "\(index + 1)/\(urls.count) · \(fileName)"
                        TaskQueue.shared.emitChange()
                    }
                } catch {
                    failures.append("\(fileName)：\(error.localizedDescription)")
                }
            } else {
                if FileService.isSameFile(src, target) {
                    continue
                }
                let copyRes = FileService.copyItemWithProgress(
                    from: src,
                    to: target,
                    isCancelled: { task?.isCancelled ?? false },
                    onBytesCopied: { delta in
                        let now = Date()
                        let (bytesDone, shouldEmit, speed) = acc.lock.withLock { () -> (Int64, Bool, Double) in
                            acc.copied += delta
                            let elapsed = now.timeIntervalSince(acc.startedAt)
                            let rate = elapsed > 0.05 ? Double(acc.copied) / elapsed : 0
                            if now.timeIntervalSince(acc.lastEmit) >= 0.06 {
                                acc.lastEmit = now
                                return (acc.copied, true, rate)
                            }
                            return (acc.copied, false, rate)
                        }
                        if shouldEmit && totalBytes > 0 {
                            let prog = min(1.0, Double(bytesDone) / Double(totalBytes))
                            DispatchQueue.main.async {
                                guard let task, case .running = task.state else { return }
                                task.bytesCompleted = bytesDone
                                task.bytesPerSecond = speed
                                task.progress = prog
                                task.detailText = fileName
                                TaskQueue.shared.emitChange()
                            }
                        }
                    }
                )
                switch copyRes {
                case .success:
                    if isMove {
                        do {
                            try fm.removeItem(at: src)
                        } catch {
                            failures.append("\(fileName) 无法移除源文件：\(error.localizedDescription)")
                            continue
                        }
                    }
                    transferred.append((from: src, to: target))
                    let done = acc.lock.withLock { acc.copied }
                    let prog = totalBytes > 0 ? min(1.0, Double(done) / Double(totalBytes)) : Double(index + 1) / totalCount
                    let elapsed = Date().timeIntervalSince(acc.startedAt)
                    let speed = elapsed > 0.05 ? Double(done) / elapsed : 0
                    DispatchQueue.main.async {
                        guard let task, case .running = task.state else { return }
                        task.bytesCompleted = done
                        task.bytesPerSecond = speed
                        task.progress = prog
                        task.detailText = "\(index + 1)/\(urls.count) · \(fileName)"
                        TaskQueue.shared.emitChange()
                    }
                case .failure(let err):
                    failures.append("\(fileName)：\(err.message)")
                }
            }
        }
        task?.completedPairs = transferred
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    /// 核心调度泵：空位存在时自动启动队列里的下一个 `.waiting` 任务。
    public func pump() {
        while runningCount < maxConcurrent,
            let next = tasks.first(where: {
                if case .waiting = $0.state { return true }; return false
            })
        {
            start(next)
        }
    }

    private func start(_ task: TaskItem) {
        if let asyncClosure = task.asyncWorkClosure {
            runningCount += 1
            task.state = .running
            task.startedAt = Date()
            task.detailText = "执行中…"
            emitChange()

            let accumulator = TransferAccumulator()
            let report: @Sendable (Double, Int64, Int64) -> Void = { [weak self, weak task] ratio, done, total in
                let now = Date()
                let elapsed = max(0.05, now.timeIntervalSince(accumulator.startedAt))
                let speed = done > 0 ? Double(done) / elapsed : 0
                let shouldEmit = accumulator.lock.withLock { () -> Bool in
                    if ratio < 1.0 && now.timeIntervalSince(accumulator.lastEmit) < 0.08 {
                        return false
                    }
                    accumulator.copied = done
                    accumulator.lastEmit = now
                    return true
                }
                guard shouldEmit else { return }
                Task { @MainActor [weak self, weak task] in
                    guard let self, let task, case .running = task.state else { return }
                    task.progress = ratio
                    task.bytesCompleted = done
                    task.bytesTotal = total
                    task.bytesPerSecond = speed
                    self.emitChange()
                }
            }

            let asyncTask = Task { [weak self] in
                let result = await asyncClosure(task, report)
                await MainActor.run { [weak self] in
                    self?.completeTask(task, result: result)
                }
            }
            task.cancelHook = {
                asyncTask.cancel()
            }
            if task.isCancelled {
                asyncTask.cancel()
            }
            return
        }

        guard let closure = task.workClosure else {
            task.state = .finished
            task.progress = 1
            emitChange()
            return
        }
        runningCount += 1
        task.state = .running
        task.startedAt = Date()
        task.detailText = "执行中…"
        emitChange()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = closure(task)
            DispatchQueue.main.async { [weak self] in
                self?.completeTask(task, result: result)
            }
        }
    }

    private func completeTask(_ task: TaskItem, result: OpResult) {
        task.workClosure = nil
        task.asyncWorkClosure = nil
        task.activeProcess = nil
        task.cancelHook = nil
        task.finishedAt = Date()
        if task.isCancelled {
            task.state = .cancelled
            task.detailText = "已取消"
        } else {
            switch result {
            case .success:
                task.progress = 1
                task.state = .finished
                task.detailText = "已完成"
                let pairs = task.completedPairs
                if !pairs.isEmpty && (task.kind == .move || task.kind == .copy) {
                    onTransferCompleted?(task.kind, pairs)
                }
                notificationService.notifyTaskFinished(
                    kind: task.kind,
                    title: task.title,
                    destination: task.destination,
                    errorMessage: nil
                )
            case .failure(let err):
                task.state = .failed(err.message)
                task.detailText = err.message
                onTaskFailed?(task, err.message)
                notificationService.notifyTaskFinished(
                    kind: task.kind,
                    title: task.title,
                    destination: task.destination,
                    errorMessage: err.message
                )
            }
        }
        runningCount = max(0, runningCount - 1)
        pruneCompletedIfNeeded()
        emitChange()
        onDestinationUpdated?(task.destination)
        if task.kind == .move {
            let destPath = task.destination.standardizedFileURL.path
            for srcDir in task.sourceDirectories where srcDir.standardizedFileURL.path != destPath {
                onDestinationUpdated?(srcDir)
            }
        }
        pump()
    }

    private func pruneCompletedIfNeeded() {
        let finishedIndices = tasks.indices.filter { !tasks[$0].state.isActive }
        if finishedIndices.count > 100 {
            let excess = finishedIndices.count - 100
            let toRemove = Set(finishedIndices.prefix(excess))
            tasks = tasks.enumerated().compactMap { toRemove.contains($0.offset) ? nil : $0.element }
        }
    }

    public func cancel(_ task: TaskItem) {
        task.isCancelled = true
        switch task.state {
        case .waiting:
            task.state = .cancelled
            task.finishedAt = Date()
            task.detailText = "已取消"
            emitChange()
            pump()
        case .running:
            task.activeProcess?.terminate()
            task.cancelHook?()
            task.detailText = "正在取消…"
            emitChange()
        default:
            break
        }
    }

    public func cancelAll() {
        for task in tasks where task.state.isActive {
            cancel(task)
        }
    }

    public func clearFinished() {
        tasks.removeAll { !$0.state.isActive }
        emitChange()
    }
}

/// 任务列表窗口（带进度条、取消与全部停止按钮）。
@MainActor
public final class TaskListWindowController: NSWindowController {

    private let queue = TaskQueue.shared
    private let listCard = GotooCardView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let stopAllButton = GotooPillButton(title: "全部停止", style: .destructive)
    private let clearButton = GotooPillButton(title: "清除已完成", style: .neutral)
    private var listenerID: UUID?

    public init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "任务队列"
        window.isReleasedWhenClosed = false
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        window.minSize = NSSize(width: 520, height: 260)
        super.init(window: window)
        buildUI()
        listenerID = queue.addChangeListener { [weak self] in
            self?.refresh()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let id = listenerID {
            Task { @MainActor in
                TaskQueue.shared.removeChangeListener(id)
            }
        }
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        table.headerView = NSTableHeaderView()
        table.backgroundColor = .clear
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self

        let cols: [(String, String, CGFloat)] = [
            ("kind", "类型", 56),
            ("title", "任务", 246),
            ("progress", "进度", 120),
            ("state", "状态", 116),
            ("time", "耗时", 68),
            ("action", "", 40),
        ]
        for (id, title, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            table.addTableColumn(col)
        }

        listCard.frame = NSRect(x: 14, y: 50, width: content.bounds.width - 28, height: content.bounds.height - 62)
        listCard.autoresizingMask = [.width, .height]
        content.addSubview(listCard)

        let scroll = NSScrollView(frame: listCard.contentContainer.bounds.insetBy(dx: 2, dy: 4))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        listCard.contentContainer.addSubview(scroll)

        summaryLabel.font = DesignTokens.fontSmall()
        summaryLabel.textColor = theme.inkSecondary
        summaryLabel.frame = NSRect(x: 16, y: 17, width: 320, height: 16)
        summaryLabel.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(summaryLabel)

        stopAllButton.target = self
        stopAllButton.action = #selector(stopAll)
        stopAllButton.frame = NSRect(x: content.bounds.width - 216, y: 11, width: 92, height: 26)
        stopAllButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(stopAllButton)

        clearButton.target = self
        clearButton.action = #selector(clear)
        clearButton.frame = NSRect(x: content.bounds.width - 116, y: 11, width: 102, height: 26)
        clearButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(clearButton)

        refresh()
    }

    public func refresh() {
        table.reloadData()
        let active = queue.activeCount
        summaryLabel.stringValue = "共 \(queue.tasks.count) 个任务 · \(active) 个进行/等待中 · 最大并发 \(queue.maxConcurrent)"
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        listCard.applyTheme()
        summaryLabel.textColor = theme.inkSecondary
        stopAllButton.applyTheme()
        clearButton.applyTheme()
        table.reloadData()
    }

    @objc private func clear() { queue.clearFinished() }
    @objc private func stopAll() { queue.cancelAll() }
    @objc private func cancelRow(_ sender: NSButton) {
        guard let task = queue.tasks[safe: sender.tag] else { return }
        queue.cancel(task)
    }
}

extension TaskListWindowController: NSTableViewDataSource, NSTableViewDelegate {

    public func numberOfRows(in tableView: NSTableView) -> Int { queue.tasks.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let task = queue.tasks[safe: row] else { return nil }
        let theme = AppState.shared.resolvedTheme
        let colID = tableColumn?.identifier.rawValue ?? "title"

        if colID == "progress" {
            let cellID = NSUserInterfaceItemIdentifier("task-progress")
            let cell: NSView
            let bar: NSProgressIndicator
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil),
                let existingBar = reused.subviews.first as? NSProgressIndicator
            {
                cell = reused
                bar = existingBar
            } else {
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 30))
                cell.identifier = cellID
                bar = NSProgressIndicator(frame: NSRect(x: 6, y: 8, width: 108, height: 14))
                bar.style = .bar
                bar.minValue = 0
                bar.maxValue = 1
                bar.autoresizingMask = [.width]
                cell.addSubview(bar)
            }
            if case .running = task.state, task.progress <= 0.01 {
                bar.isIndeterminate = true
                bar.startAnimation(nil)
            } else {
                bar.stopAnimation(nil)
                bar.isIndeterminate = false
                bar.doubleValue = task.progress
            }
            return cell
        }

        if colID == "action" {
            let cellID = NSUserInterfaceItemIdentifier("task-action")
            let cell: NSView
            let btn: NSButton
            if let reused = tableView.makeView(withIdentifier: cellID, owner: nil),
                let existingBtn = reused.subviews.first as? NSButton
            {
                cell = reused
                btn = existingBtn
            } else {
                cell = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 30))
                cell.identifier = cellID
                btn = NSButton(
                    image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "取消") ?? NSImage(),
                    target: self,
                    action: #selector(cancelRow(_:))
                )
                btn.isBordered = false
                btn.frame = NSRect(x: 8, y: 5, width: 22, height: 20)
                cell.addSubview(btn)
            }
            btn.tag = row
            btn.isHidden = !task.state.isActive
            return cell
        }

        let cellID = NSUserInterfaceItemIdentifier("task-\(colID)")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView(frame: .zero)
            cell.identifier = cellID
            let label = NSTextField(labelWithString: "")
            label.isBordered = false
            label.isEditable = false
            label.drawsBackground = false
            label.isBezeled = false
            label.font = DesignTokens.fontSmall()
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 6, y: 7, width: 260, height: 16)
            label.autoresizingMask = [.width]
            cell.addSubview(label)
            cell.textField = label
        }

        switch colID {
        case "kind": cell.textField?.stringValue = task.kind.rawValue
        case "state": cell.textField?.stringValue = task.stateText
        case "time": cell.textField?.stringValue = task.durationText
        default: cell.textField?.stringValue = task.title
        }

        switch task.state {
        case .failed: cell.textField?.textColor = theme.danger
        case .finished: cell.textField?.textColor = theme.inkTertiary
        case .cancelled: cell.textField?.textColor = theme.warning
        default: cell.textField?.textColor = theme.inkPrimary
        }
        return cell
    }
}
