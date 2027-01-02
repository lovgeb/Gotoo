import AppKit
import Foundation

/// 可注入的无障碍语音播报投递协议，封装 `NSAccessibility.post(element:notification:userInfo:)`。
@MainActor
public protocol AccessibilityAnnouncementPosting: AnyObject {
    func postAnnouncement(
        _ message: String,
        priority: NSAccessibilityPriorityLevel,
        element: Any?
    )
}

/// 系统默认无障碍播报器：在不改变键盘焦点的前提下向当前活动窗口或 `NSApp` 投递 `.announcementRequested`。
@MainActor
public final class SystemAccessibilityAnnouncementPoster: AccessibilityAnnouncementPosting {
    public init() {}

    public func postAnnouncement(
        _ message: String,
        priority: NSAccessibilityPriorityLevel,
        element: Any?
    ) {
        let target: Any
        if let element {
            target = element
        } else if let keyWindow = NSApp?.keyWindow {
            target = keyWindow
        } else if let mainWindow = NSApp?.mainWindow {
            target = mainWindow
        } else if let app = NSApp {
            target = app
        } else {
            return
        }

        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: message,
            .priority: priority.rawValue,
        ]
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: userInfo
        )
    }
}

/// 可取消的延迟调度句柄。
@MainActor
public protocol AccessibilityScheduledWork: AnyObject {
    func cancel()
}

/// 可注入的延迟调度器协议，便于单元测试以确定性虚拟时钟验证防抖与闪屏抑制逻辑。
@MainActor
public protocol AccessibilityAnnouncementScheduling: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AccessibilityScheduledWork
}

/// 基于 Swift Concurrency `Task` 的默认主线程调度器，符合 Swift 6 严格并发隔离。
@MainActor
public final class TaskAccessibilityScheduler: AccessibilityAnnouncementScheduling {
    private final class WorkToken: AccessibilityScheduledWork {
        private var task: Task<Void, Never>?

        init(task: Task<Void, Never>) {
            self.task = task
        }

        func cancel() {
            task?.cancel()
            task = nil
        }
    }

    public init() {}

    public func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AccessibilityScheduledWork {
        let clampedDelay = max(0, delay)
        let task = Task { @MainActor in
            if clampedDelay > 0 {
                try? await Task.sleep(for: .seconds(clampedDelay))
            }
            guard !Task.isCancelled else { return }
            action()
        }
        return WorkToken(task: task)
    }
}

/// 远程文件夹大小计算的四个无障碍播报状态（WCAG 2.2 SC 4.1.3：ARIA19 / ARIA22 / ARIA23）。
public enum RemoteFolderSizeAnnouncementState: Equatable, Sendable {
    case started
    case cancelled
    case completed(formattedSize: String, itemCount: Int?)
    case failed(message: String)
}

/// 相互隔离的无障碍语音播报通道。
public enum AccessibilityAnnouncementChannel: String, CaseIterable, Hashable, Sendable {
    case status
    case tasks
    case commandPalette
    case commandPaletteAIStatus
    case folderBrief
    case ghostDiff
    case aiExecutionError
    case aiActivity
    case dedupeStudio
    case folderSync
    case fileTools
    case transactionTimeline
    case batchRename
    case autoInbox
    case cloudDrive
    case quickFilter
    case bottomAIPanel
    case goToFolder
    case smartClean
    case terminalCompletion
    case stash
    case fileList
    case welcome
    case bookmarkImport
    case markdownEditor
    case markdownPeek
    case inWindowPeek
    case smartFolderBuilder
    case sshHostKey
    case paneLoadState
    case protocolTranscript
    case workspaceSwitcher
    case projectHub
    case folderNote
    case fileDiff
    case fileGallery
    case fontPicker
    case bookmarks
    case quickLaunch
    case hexViewer

    /// 各通道默认防抖时间间隔（秒）。
    public var defaultDebounceInterval: TimeInterval {
        switch self {
        case .status: return 0.15
        case .tasks: return 0
        case .commandPalette: return 0.25
        case .commandPaletteAIStatus: return 0.15
        case .folderBrief: return 0.20
        case .ghostDiff: return 0.20
        case .aiExecutionError: return 0.20
        case .aiActivity: return 0
        case .dedupeStudio: return 0.20
        case .folderSync: return 0.20
        case .fileTools: return 0.25
        case .transactionTimeline: return 0.15
        case .batchRename: return 0.25
        case .autoInbox: return 0.30
        case .cloudDrive: return 0.15
        case .quickFilter: return 0.25
        case .bottomAIPanel: return 0.15
        case .goToFolder: return 0.20
        case .smartClean: return 0.20
        case .terminalCompletion: return 0.25
        case .stash: return 0.15
        case .fileList: return 0.15
        case .welcome: return 0.15
        case .bookmarkImport: return 0.15
        case .markdownEditor: return 0.15
        case .markdownPeek: return 0.15
        case .inWindowPeek: return 0.15
        case .smartFolderBuilder: return 0.15
        case .sshHostKey: return 0.15
        case .paneLoadState: return 0.20
        case .protocolTranscript: return 0.15
        case .workspaceSwitcher: return 0.20
        case .projectHub: return 0.20
        case .folderNote: return 0.15
        case .fileDiff: return 0.15
        case .fileGallery: return 0.15
        case .fontPicker: return 0.20
        case .bookmarks: return 0.20
        case .quickLaunch: return 0.15
        case .hexViewer: return 0.15
        }
    }
}

/// 集中式无障碍语音播报服务（WCAG 2.2 SC 4.1.3 / ARIA19 / ARIA22 / ARIA23 / SCR14）。
///
/// 负责：
/// - 将状态严重度映射到 `NSAccessibilityPriorityLevel`（`.error -> .high`, `.success -> .medium`, `.info -> .low`）
/// - 分通道防抖合并高频更新，`.high` 优先级错误立即直通绕过防抖
/// - 同一通道 2 秒窗口内抑制连续重复消息
/// - 尊重用户「非必要后台低优先级播报」偏好设置
@MainActor
public final class AccessibilityAnnouncementService {

    public static let shared = AccessibilityAnnouncementService()
    public static let defaultDeduplicationWindow: TimeInterval = 2.0

    private final class DeferredScheduledWork: AccessibilityScheduledWork {
        private var underlying: AccessibilityScheduledWork?
        private var isCancelled = false

        func attach(_ work: AccessibilityScheduledWork) {
            if isCancelled {
                work.cancel()
            } else {
                underlying = work
            }
        }

        func cancel() {
            isCancelled = true
            underlying?.cancel()
            underlying = nil
        }
    }

    private struct PendingAnnouncement {
        let id: UUID
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?
        let work: AccessibilityScheduledWork
    }

    private struct DeliveredAnnouncement {
        let message: String
        let timestamp: Date
    }

    private let poster: AccessibilityAnnouncementPosting
    private let scheduler: AccessibilityAnnouncementScheduling
    private let nowProvider: () -> Date
    private let isLowPriorityEnabled: () -> Bool
    public let deduplicationWindow: TimeInterval

    private var pendingByChannel: [AccessibilityAnnouncementChannel: PendingAnnouncement] = [:]
    private var lastDeliveredByChannel: [AccessibilityAnnouncementChannel: DeliveredAnnouncement] = [:]

    public init(
        poster: AccessibilityAnnouncementPosting = SystemAccessibilityAnnouncementPoster(),
        scheduler: AccessibilityAnnouncementScheduling = TaskAccessibilityScheduler(),
        nowProvider: @escaping () -> Date = { Date() },
        deduplicationWindow: TimeInterval = AccessibilityAnnouncementService.defaultDeduplicationWindow,
        isLowPriorityEnabled: @escaping () -> Bool = { AppState.shared.settings.enableBackgroundAccessibilityAnnouncements }
    ) {
        self.poster = poster
        self.scheduler = scheduler
        self.nowProvider = nowProvider
        self.deduplicationWindow = max(0, deduplicationWindow)
        self.isLowPriorityEnabled = isLowPriorityEnabled
    }

    /// 按 ARIA19 / ARIA22 将状态严重度映射到 VoiceOver 播报优先级。
    public static func priority(for severity: StatusSeverity) -> NSAccessibilityPriorityLevel {
        switch severity {
        case .error: return .high
        case .success: return .medium
        case .info: return .low
        }
    }

    /// 过滤状态栏已省略的冗余目录项目计数摘要，避免切换目录时重复播报。
    public static func isRedundantItemCountSummary(
        _ message: String,
        severity: StatusSeverity,
        paneSummaryText: String? = nil
    ) -> Bool {
        guard severity == .info else { return false }
        if let paneSummaryText, !paneSummaryText.isEmpty, message == paneSummaryText {
            return true
        }
        return message.contains("个项目 ·")
            || message.contains("项 ·")
            || message == "1 个项目"
            || message.hasSuffix(" 个项目")
            || message.hasSuffix(" 项")
    }

    /// 返回当前服务时钟时间，供视图层进行节流区间比较。
    public func now() -> Date {
        nowProvider()
    }

    /// 复用服务内部调度器安排延迟任务（如 AI 微光线 400ms 闪屏抑制）。
    public func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AccessibilityScheduledWork {
        scheduler.schedule(after: delay, action: action)
    }

    /// 按 ARIA19 / ARIA22 / ARIA23 将远程文件夹大小计算状态映射到 VoiceOver 播报优先级。
    public static func remoteFolderSizePriority(
        for state: RemoteFolderSizeAnnouncementState
    ) -> NSAccessibilityPriorityLevel {
        switch state {
        case .started, .cancelled:
            return .low
        case .completed:
            return .medium
        case .failed:
            return .high
        }
    }

    /// 生成远程文件夹大小计算各状态的本地化无障碍播报文案。
    public static func remoteFolderSizeMessage(
        for state: RemoteFolderSizeAnnouncementState
    ) -> String {
        switch state {
        case .started:
            return GotooL10n.text(
                "preview.remoteSize.calculating",
                defaultValue: "Calculating remote folder size…"
            )
        case .cancelled:
            return GotooL10n.text(
                "remoteSize.error.cancelled",
                defaultValue: "Remote folder size calculation was cancelled"
            )
        case .completed(let formattedSize, let itemCount):
            if let itemCount {
                return String(
                    format: GotooL10n.text(
                        "remoteSize.announcement.completedWithItems",
                        defaultValue: "Remote folder size: %@ (%d items)"
                    ),
                    formattedSize,
                    itemCount
                )
            }
            return String(
                format: GotooL10n.text(
                    "remoteSize.announcement.completed",
                    defaultValue: "Remote folder size: %@"
                ),
                formattedSize
            )
        case .failed(let message):
            return message
        }
    }

    /// 远程文件夹大小计算统一语音播报入口（检查器与文件简介共享，不移动键盘焦点）。
    public func announceRemoteFolderSize(
        _ state: RemoteFolderSizeAnnouncementState,
        channel: AccessibilityAnnouncementChannel = .fileTools,
        debounceInterval: TimeInterval? = nil,
        element: Any? = nil
    ) {
        announce(
            Self.remoteFolderSizeMessage(for: state),
            priority: Self.remoteFolderSizePriority(for: state),
            channel: channel,
            debounceInterval: debounceInterval,
            element: element
        )
    }

    /// 便捷入口：将 `AppState.setStatus` 的消息按严重度映射到优先级并投递至 `.status` 通道。
    public func announceStatus(
        _ message: String,
        severity: StatusSeverity,
        element: Any? = nil
    ) {
        announce(
            message,
            priority: Self.priority(for: severity),
            channel: .status,
            element: element
        )
    }

    /// 投递无障碍播报。`.high` 优先级立即绕过防抖；其余优先级按通道防抖并在 2 秒内抑制连续重复消息。
    public func announce(
        _ message: String,
        priority: NSAccessibilityPriorityLevel,
        channel: AccessibilityAnnouncementChannel,
        debounceInterval: TimeInterval? = nil,
        element: Any? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if priority == .low && !isLowPriorityEnabled() {
            cancelPending(for: channel)
            return
        }

        cancelPending(for: channel)

        let effectiveDebounce =
            priority == .high
            ? 0
            : max(0, debounceInterval ?? channel.defaultDebounceInterval)

        if effectiveDebounce <= 0 {
            deliver(message: trimmed, priority: priority, channel: channel, element: element)
            return
        }

        let tokenID = UUID()
        let workBox = DeferredScheduledWork()
        pendingByChannel[channel] = PendingAnnouncement(
            id: tokenID,
            message: trimmed,
            priority: priority,
            element: element,
            work: workBox
        )
        let work = scheduler.schedule(after: effectiveDebounce) { [weak self] in
            self?.flushPending(for: channel, expectedID: tokenID)
        }
        workBox.attach(work)
    }

    /// 取消指定通道上尚未触发的防抖播报。
    public func cancelPending(for channel: AccessibilityAnnouncementChannel) {
        if let pending = pendingByChannel.removeValue(forKey: channel) {
            pending.work.cancel()
        }
    }

    /// 取消所有通道上尚未触发的防抖播报。
    public func cancelAll() {
        for pending in pendingByChannel.values {
            pending.work.cancel()
        }
        pendingByChannel.removeAll()
    }

    /// 清空全部挂起任务与去重历史（主要用于测试隔离）。
    public func reset() {
        cancelAll()
        lastDeliveredByChannel.removeAll()
    }

    private func flushPending(for channel: AccessibilityAnnouncementChannel, expectedID: UUID) {
        guard let pending = pendingByChannel[channel], pending.id == expectedID else { return }
        pendingByChannel.removeValue(forKey: channel)

        if pending.priority == .low && !isLowPriorityEnabled() {
            return
        }
        deliver(
            message: pending.message,
            priority: pending.priority,
            channel: channel,
            element: pending.element
        )
    }

    private func deliver(
        message: String,
        priority: NSAccessibilityPriorityLevel,
        channel: AccessibilityAnnouncementChannel,
        element: Any?
    ) {
        let currentTime = nowProvider()
        if let last = lastDeliveredByChannel[channel],
            last.message == message,
            currentTime.timeIntervalSince(last.timestamp) < deduplicationWindow
        {
            return
        }
        lastDeliveredByChannel[channel] = DeliveredAnnouncement(
            message: message,
            timestamp: currentTime
        )
        poster.postAnnouncement(message, priority: priority, element: element)
    }
}

@MainActor
public extension NSTextField {
    /// 同步更新状态标签文案与 VoiceOver 无障碍播报，确保视觉文本与语音提示不漂移。
    func setAccessibleStatus(
        _ message: String,
        priority: NSAccessibilityPriorityLevel,
        channel: AccessibilityAnnouncementChannel,
        service: AccessibilityAnnouncementService = .shared,
        debounceInterval: TimeInterval? = nil,
        element: Any? = nil,
        announcementMessage: String? = nil,
        announce: Bool = true
    ) {
        stringValue = message
        guard announce else { return }
        let spoken = announcementMessage ?? message
        service.announce(
            spoken,
            priority: priority,
            channel: channel,
            debounceInterval: debounceInterval,
            element: element ?? window ?? self
        )
    }
}
