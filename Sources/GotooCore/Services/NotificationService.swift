import AppKit
import Foundation
import UserNotifications

/// 插件提醒策略快照，供插件运行时查询当前用户提醒授权与免打扰状态。
public struct PluginReminderPolicySnapshot: Sendable, Equatable {
    public let allowPluginReminders: Bool
    public let style: ReminderDeliveryStyle
    public let inQuietHours: Bool

    public init(allowPluginReminders: Bool, style: ReminderDeliveryStyle, inQuietHours: Bool) {
        self.allowPluginReminders = allowPluginReminders
        self.style = style
        self.inQuietHours = inQuietHours
    }
}

/// 插件提醒投递结果。
public struct PluginReminderDeliveryResult: Sendable, Equatable {
    public let delivered: Bool
    public let reason: String?

    public init(delivered: Bool, reason: String? = nil) {
        self.delivered = delivered
        self.reason = reason
    }
}

/// 通知领域分类，用于在系统通知中心按线程与副标题区分文件任务、远程连接、AI 自动化与插件提醒。
public enum NotificationCategory: String, Codable, Sendable, Equatable, CaseIterable {
    case localFile
    case remoteServer
    case aiAutomation
    case plugin

    public var threadIdentifier: String {
        "gotoo.\(rawValue)"
    }

    public var defaultSubtitle: String {
        switch self {
        case .localFile: return "文件任务"
        case .remoteServer: return "远程连接与服务器"
        case .aiAutomation: return "AI 自动化"
        case .plugin: return "插件提醒"
        }
    }
}

/// 用户点击系统通知横幅后的精确应用内导航目标。
public enum NotificationActivationAction: Sendable, Equatable {
    case revealURL(URL)
    case openTerminal
    case openAIInbox
    case openAITimeline
    case openGhostDiff
    case openTailscalePreferences
    case openTasks
    case openSyncPreset(UUID)
    case openConnectServer
}

/// 通知路由决策结果，区分静默屏蔽、仅更新角标/符号、状态栏与角标提示、以及系统通知中心投递。
public enum NotificationRoutingDecision: Sendable, Equatable {
    case suppressed(reason: String)
    case badgeOnly
    case inAppStatusAndBadge
    case systemNotification

    public var deliversSystemNotification: Bool {
        self == .systemNotification
    }
}

/// 本地通知投递载荷（严格 Sendable，避免跨并发域传递非 Sendable 的 UNNotificationRequest）。
public struct NotificationPayload: Sendable, Equatable {
    public let identifier: String
    public let category: NotificationCategory
    public let title: String
    public let subtitle: String?
    public let body: String
    public let threadIdentifier: String?
    public let silentSound: Bool
    public let revealURL: URL?
    public let activationAction: NotificationActivationAction?

    public var resolvedSubtitle: String {
        subtitle ?? category.defaultSubtitle
    }

    public var resolvedThreadIdentifier: String {
        threadIdentifier ?? category.threadIdentifier
    }

    public init(
        identifier: String = UUID().uuidString,
        category: NotificationCategory = .localFile,
        title: String,
        subtitle: String? = nil,
        body: String,
        threadIdentifier: String? = nil,
        silentSound: Bool = false,
        revealURL: URL? = nil,
        activationAction: NotificationActivationAction? = nil
    ) {
        self.identifier = identifier
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.threadIdentifier = threadIdentifier
        self.silentSound = silentSound
        self.revealURL = revealURL
        self.activationAction = activationAction
    }
}

/// 可注入的通知底层投递协议，便于单元测试隔离系统 UNUserNotificationCenter。
public protocol NotificationDelivering: Sendable {
    func requestAuthorizationIfNeeded() async
    func deliver(_ payload: NotificationPayload) async
}

/// 基于 Apple UserNotifications 框架的默认系统通知投递实现。
public struct SystemNotificationDelivery: NotificationDelivering, Sendable {
    public static let revealPathUserInfoKey = "gotoo.revealPath"
    public static let activationKindUserInfoKey = "gotoo.activationKind"
    public static let syncPresetIDUserInfoKey = "gotoo.syncPresetID"

    public init() {}

    public func requestAuthorizationIfNeeded() async {
        guard NotificationService.isSystemNotificationCenterAvailable() else { return }
        await Self.requestSystemAuthorizationIfNeeded()
    }

    public func deliver(_ payload: NotificationPayload) async {
        guard NotificationService.isSystemNotificationCenterAvailable() else { return }
        await Self.deliverSystemNotification(payload)
    }

    private static func requestSystemAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    private static func deliverSystemNotification(_ payload: NotificationPayload) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let authorized: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            authorized = true
        case .notDetermined:
            authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .denied:
            authorized = false
        @unknown default:
            authorized = false
        }
        guard authorized else { return }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.resolvedSubtitle
        content.body = payload.body
        content.threadIdentifier = payload.resolvedThreadIdentifier
        content.sound = payload.silentSound ? nil : .default

        var userInfo: [AnyHashable: Any] = [:]
        if let action = payload.activationAction {
            switch action {
            case .revealURL(let url):
                userInfo[activationKindUserInfoKey] = "revealURL"
                if url.isFileURL {
                    userInfo[revealPathUserInfoKey] = url.standardizedFileURL.path
                }
            case .openTerminal:
                userInfo[activationKindUserInfoKey] = "openTerminal"
            case .openAIInbox:
                userInfo[activationKindUserInfoKey] = "openAIInbox"
            case .openAITimeline:
                userInfo[activationKindUserInfoKey] = "openAITimeline"
            case .openGhostDiff:
                userInfo[activationKindUserInfoKey] = "openGhostDiff"
            case .openTailscalePreferences:
                userInfo[activationKindUserInfoKey] = "openTailscalePreferences"
            case .openTasks:
                userInfo[activationKindUserInfoKey] = "openTasks"
            case .openSyncPreset(let presetID):
                userInfo[activationKindUserInfoKey] = "openSyncPreset"
                userInfo[syncPresetIDUserInfoKey] = presetID.uuidString
            case .openConnectServer:
                userInfo[activationKindUserInfoKey] = "openConnectServer"
            }
        } else if let revealURL = payload.revealURL, revealURL.isFileURL {
            userInfo[revealPathUserInfoKey] = revealURL.standardizedFileURL.path
        }
        if !userInfo.isEmpty {
            content.userInfo = userInfo
        }

        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

/// 原生 macOS 通知服务：封装 UNUserNotificationCenter 代理、懒授权、免打扰时段评估与分层低打扰投递路由。
@MainActor
public final class NotificationService: NSObject, UNUserNotificationCenterDelegate {

    public static let shared = NotificationService()
    public static let longLocalTaskDurationThreshold: TimeInterval = 15.0

    public var onActivateRevealURL: ((URL) -> Void)?
    public var onActivateAction: ((NotificationActivationAction) -> Void)?
    public var onPluginInAppReminder: ((String, String, String, String, URL?) -> Void)?
    public var onPluginBadgeReminder: ((String, String, String, String, URL?) -> Void)?

    private let delivery: any NotificationDelivering
    private let settingsProvider: @MainActor () -> NotificationSettings
    private let calendar: Calendar
    private let nowProvider: @MainActor () -> Date
    private let isAppActiveProvider: @MainActor () -> Bool

    public init(
        delivery: any NotificationDelivering = SystemNotificationDelivery(),
        settingsProvider: @escaping @MainActor () -> NotificationSettings = { AppState.shared.settings.notifications },
        calendar: Calendar = .current,
        nowProvider: @escaping @MainActor () -> Date = { Date() },
        isAppActiveProvider: @escaping @MainActor () -> Bool = { NSApp?.isActive ?? false }
    ) {
        self.delivery = delivery
        self.settingsProvider = settingsProvider
        self.calendar = calendar
        self.nowProvider = nowProvider
        self.isAppActiveProvider = isAppActiveProvider
        super.init()
    }

    /// 仅在已打包的 .app 运行环境且非 XCTest 环境下才允许访问 UNUserNotificationCenter.current()，
    /// 避免在未打包二进制或 `swift test` 中触发系统断言崩溃。
    nonisolated public static func isSystemNotificationCenterAvailable(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard environment["XCTestConfigurationFilePath"] == nil else {
            return false
        }
        guard let bundleIdentifier, !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }

    /// 注册为系统通知中心代理，使应用处于前台时仍可展示通知横幅（冷启动时不请求权限）。
    public func registerDelegate() {
        guard Self.isSystemNotificationCenterAvailable() else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// 在用户首次开启通知开关或首次触发通知时懒请求系统通知权限。
    public func requestAuthorizationIfNeeded() {
        let delivery = self.delivery
        Task {
            await delivery.requestAuthorizationIfNeeded()
        }
    }

    /// 评估给定时间点是否处于用户配置的免打扰时段（支持跨午夜区间，如 22:00 至 08:00）。
    nonisolated public static func isInQuietHours(
        settings: NotificationSettings,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard settings.quietHoursEnabled else { return false }
        let start = min(23, max(0, settings.quietHoursStartHour))
        let end = min(23, max(0, settings.quietHoursEndHour))
        guard start != end else { return false }
        let hour = calendar.component(.hour, from: date)
        if start < end {
            return hour >= start && hour < end
        }
        return hour >= start || hour < end
    }

    /// 路由任务队列完成或失败通知：
    /// 1. 本地文件移动永远静默（不弹窗打扰）；
    /// 2. 常规耗时短的本地复制/压缩/解压不弹系统横幅；
    /// 3. 远程传输与长耗时后台任务按前景抑制、免打扰与远程开关分层投递。
    @discardableResult
    public func routeTaskFinished(
        kind: TaskQueue.Kind,
        title: String,
        destination: URL,
        errorMessage: String?,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false,
        isRemoteTransfer: Bool = false,
        isSilentAutoSaveBack: Bool = false,
        durationSeconds: TimeInterval? = nil
    ) -> NotificationRoutingDecision {
        let isRemote = isRemoteTransfer || kind == .download || kind == .upload
        if !isRemote && kind == .move {
            return .suppressed(reason: "local_move_silent")
        }

        let settings = overrideSettings ?? settingsProvider()
        let now = overrideDate ?? nowProvider()
        let isError = (errorMessage?.isEmpty == false)
        let safeRevealURL = destination.isFileURL ? destination.standardizedFileURL : nil

        if isSilentAutoSaveBack {
            guard isError, let errorMessage else {
                return .inAppStatusAndBadge
            }
            guard settings.notifyOnRemoteEvents else {
                return .suppressed(reason: "disabled_by_user")
            }
            if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
                return .suppressed(reason: "quiet_hours")
            }
            if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
                return .inAppStatusAndBadge
            }
            let payload = NotificationPayload(
                category: .remoteServer,
                title: "\(kind.rawValue)失败",
                subtitle: "远程编辑回传",
                body: "\(title)：\(errorMessage)",
                silentSound: false,
                revealURL: safeRevealURL,
                activationAction: .openTasks
            )
            dispatchDelivery(payload)
            return .systemNotification
        }

        if isRemote {
            guard settings.notifyOnRemoteEvents && (isError || settings.notifyOnTaskCompletion) else {
                return .suppressed(reason: "disabled_by_user")
            }
            if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
                return .suppressed(reason: "quiet_hours")
            }
            if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
                return .inAppStatusAndBadge
            }
            let notificationTitle: String
            let notificationBody: String
            if let errorMessage, !errorMessage.isEmpty {
                notificationTitle = "\(kind.rawValue)失败"
                notificationBody = "\(title)：\(errorMessage)"
            } else {
                notificationTitle = "\(kind.rawValue)已完成"
                let destName = destination.lastPathComponent
                if !destName.isEmpty && !title.contains(destName) {
                    notificationBody = "\(title) → \(destName)"
                } else {
                    notificationBody = title
                }
            }
            let activation: NotificationActivationAction =
                isError ? .openTasks : (safeRevealURL.map { .revealURL($0) } ?? .openTasks)
            let payload = NotificationPayload(
                category: .remoteServer,
                title: notificationTitle,
                subtitle: "远程传输",
                body: notificationBody,
                silentSound: !isError,
                revealURL: safeRevealURL,
                activationAction: activation
            )
            dispatchDelivery(payload)
            return .systemNotification
        }

        guard settings.notifyOnTaskCompletion else {
            return .suppressed(reason: "disabled_by_user")
        }

        if !isError {
            guard (durationSeconds ?? 0) >= Self.longLocalTaskDurationThreshold else {
                return .suppressed(reason: "routine_local_task_silent")
            }
        }

        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return .suppressed(reason: "quiet_hours")
        }
        if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
            return .inAppStatusAndBadge
        }

        let notificationTitle: String
        let notificationBody: String
        if let errorMessage, !errorMessage.isEmpty {
            notificationTitle = "\(kind.rawValue)失败"
            notificationBody = "\(title)：\(errorMessage)"
        } else {
            notificationTitle = "\(kind.rawValue)已完成"
            let destName = destination.lastPathComponent
            if !destName.isEmpty && !title.contains(destName) {
                notificationBody = "\(title) → \(destName)"
            } else {
                notificationBody = title
            }
        }

        let payload = NotificationPayload(
            category: .localFile,
            title: notificationTitle,
            subtitle: "文件任务",
            body: notificationBody,
            silentSound: !isError,
            revealURL: safeRevealURL,
            activationAction: isError ? .openTasks : safeRevealURL.map { .revealURL($0) }
        )
        dispatchDelivery(payload)
        return .systemNotification
    }

    /// 路由任务队列完成或失败通知。返回是否已派发系统通知中心投递。
    @discardableResult
    public func notifyTaskFinished(
        kind: TaskQueue.Kind,
        title: String,
        destination: URL,
        errorMessage: String?,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false,
        isRemoteTransfer: Bool = false,
        isSilentAutoSaveBack: Bool = false,
        durationSeconds: TimeInterval? = nil
    ) -> Bool {
        routeTaskFinished(
            kind: kind,
            title: title,
            destination: destination,
            errorMessage: errorMessage,
            settings: overrideSettings,
            at: overrideDate,
            isUrgent: isUrgent,
            isRemoteTransfer: isRemoteTransfer,
            isSilentAutoSaveBack: isSilentAutoSaveBack,
            durationSeconds: durationSeconds
        ).deliversSystemNotification
    }

    /// 路由任务队列清空后的单条汇总完成通知，点击横幅后激活任务队列窗口。
    @discardableResult
    public func notifyQueueDrained(
        completedCount: Int,
        failedCount: Int,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> NotificationRoutingDecision {
        let safeCompleted = max(0, completedCount)
        let safeFailed = max(0, failedCount)
        guard safeCompleted + safeFailed > 0 else {
            return .suppressed(reason: "empty_queue_drain")
        }

        let settings = overrideSettings ?? settingsProvider()
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return .suppressed(reason: "quiet_hours")
        }

        let title = GotooL10n.text(
            "taskQueue.notification.queueFinishedTitle",
            defaultValue: "Transfer Queue Completed"
        )
        let subtitle = GotooL10n.text(
            "taskQueue.window.title",
            defaultValue: "Transfer Queue"
        )
        let body: String
        if safeFailed > 0 && safeCompleted > 0 {
            body = String(
                format: GotooL10n.text(
                    "taskQueue.notification.queueFinishedMixedBodyFormat",
                    defaultValue: "%lld completed, %lld failed"
                ),
                Int64(safeCompleted),
                Int64(safeFailed)
            )
        } else if safeFailed > 0 {
            body = String(
                format: GotooL10n.text(
                    "taskQueue.notification.queueFinishedFailedBodyFormat",
                    defaultValue: "%lld transfer(s) failed"
                ),
                Int64(safeFailed)
            )
        } else {
            body = String(
                format: GotooL10n.text(
                    "taskQueue.notification.queueFinishedSuccessBodyFormat",
                    defaultValue: "%lld transfer(s) completed"
                ),
                Int64(safeCompleted)
            )
        }

        let payload = NotificationPayload(
            category: .localFile,
            title: title,
            subtitle: subtitle,
            body: body,
            silentSound: false,
            activationAction: .openTasks
        )
        dispatchDelivery(payload)
        return .systemNotification
    }

    /// 路由远程连接、服务器、Tailscale 与 SSH 状态通知。
    @discardableResult
    public func notifyRemoteEvent(
        eventTitle: String,
        body: String,
        subtitle: String = "远程服务器",
        isError: Bool,
        requiresUserAction: Bool = false,
        activationAction: NotificationActivationAction? = nil,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> NotificationRoutingDecision {
        let settings = overrideSettings ?? settingsProvider()
        guard settings.notifyOnRemoteEvents else {
            return .badgeOnly
        }
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return .badgeOnly
        }
        if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
            return .inAppStatusAndBadge
        }

        let payload = NotificationPayload(
            category: .remoteServer,
            title: eventTitle,
            subtitle: subtitle,
            body: body,
            silentSound: !(isError || requiresUserAction || isUrgent),
            activationAction: activationAction
        )
        dispatchDelivery(payload)
        return .systemNotification
    }

    /// Routes headless Synclet completion, blocked remote deletion, and error notifications without stealing focus.
    @discardableResult
    public func notifySyncletEvent(
        title: String,
        body: String,
        isRemote: Bool,
        isError: Bool = false,
        requiresUserAction: Bool = false,
        presetID: UUID? = nil,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> NotificationRoutingDecision {
        let settings = overrideSettings ?? settingsProvider()
        if isRemote {
            guard settings.notifyOnRemoteEvents else { return .badgeOnly }
        } else {
            guard settings.notifyOnTaskCompletion else { return .badgeOnly }
        }
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return .badgeOnly
        }
        if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
            return .inAppStatusAndBadge
        }

        let payload = NotificationPayload(
            category: isRemote ? .remoteServer : .localFile,
            title: title,
            subtitle: GotooL10n.text("synclet.notification.subtitle", defaultValue: "Synclet"),
            body: body,
            silentSound: !(isError || requiresUserAction || isUrgent),
            activationAction: presetID.map { .openSyncPreset($0) }
        )
        dispatchDelivery(payload)
        return .systemNotification
    }

    /// 路由 AI 自动化动作（自动收件箱、外部 MCP 代理待审批计划等）通知。
    /// 常规静默自动执行始终仅更新徽标/数字标识；仅在失败或需要人工确认时触发提醒。
    @discardableResult
    public func notifyAIAutomationEvent(
        title: String,
        body: String,
        subtitle: String = "AI 自动化",
        isError: Bool = false,
        requiresUserAction: Bool = false,
        activationAction: NotificationActivationAction? = nil,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> NotificationRoutingDecision {
        guard isError || requiresUserAction || isUrgent else {
            return .badgeOnly
        }
        let settings = overrideSettings ?? settingsProvider()
        guard settings.notifyOnAIAutomation else {
            return .badgeOnly
        }
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return .badgeOnly
        }
        if !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
            return .inAppStatusAndBadge
        }

        let payload = NotificationPayload(
            category: .aiAutomation,
            title: title,
            subtitle: subtitle,
            body: body,
            silentSound: !(isError || requiresUserAction || isUrgent),
            activationAction: activationAction
        )
        dispatchDelivery(payload)
        return .systemNotification
    }

    /// 路由安装包自动安装结果通知。返回是否已派发投递。
    @discardableResult
    public func notifyAutoInstallFinished(
        results: [AppInstallResult],
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> Bool {
        guard !results.isEmpty else { return false }
        let settings = overrideSettings ?? settingsProvider()
        guard settings.notifyOnAutoInstall else { return false }
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return false
        }

        let installedAppNames = results.flatMap(\.installedAppNames)
        let installedAppURLs = results.flatMap(\.installedAppURLs)
        let okCount = results.filter(\.succeeded).count
        let failCount = results.count - okCount

        if failCount == 0 && !isUrgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider() {
            return false
        }

        let notificationTitle: String
        let notificationBody: String
        let revealURL: URL?

        if results.count == 1, let only = results.first {
            notificationTitle = only.succeeded ? "应用自动安装完成" : "应用自动安装失败"
            notificationBody = only.summaryMessage
            revealURL =
                only.succeeded
                ? (only.installedAppURLs.first ?? AppInstallerService.defaultApplicationsDirectory)
                : only.sourceURL
        } else if failCount == 0 {
            notificationTitle = "应用自动安装完成"
            let appList = installedAppNames.joined(separator: "、")
            notificationBody = "已自动安装 \(installedAppNames.count) 个应用到「应用程序」：\(appList)"
            revealURL = installedAppURLs.first ?? AppInstallerService.defaultApplicationsDirectory
        } else if okCount == 0 {
            notificationTitle = "应用自动安装失败"
            notificationBody = results.first?.errorMessage ?? "安装包自动安装失败"
            revealURL = results.first?.sourceURL
        } else {
            notificationTitle = "应用自动安装部分完成"
            notificationBody = "已安装 \(okCount) 个安装包，\(failCount) 个失败"
            revealURL = installedAppURLs.first ?? AppInstallerService.defaultApplicationsDirectory
        }

        let safeRevealURL = (revealURL?.isFileURL == true) ? revealURL?.standardizedFileURL : nil
        let payload = NotificationPayload(
            category: .aiAutomation,
            title: notificationTitle,
            subtitle: "自动安装",
            body: notificationBody,
            silentSound: failCount == 0,
            revealURL: safeRevealURL,
            activationAction: safeRevealURL.map { .revealURL($0) }
        )
        dispatchDelivery(payload)
        return true
    }

    /// 返回当前插件提醒策略快照（总开关、投递样式与免打扰时段状态）。
    public func pluginReminderPolicy(
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil
    ) -> PluginReminderPolicySnapshot {
        let settings = overrideSettings ?? settingsProvider()
        let now = overrideDate ?? nowProvider()
        return PluginReminderPolicySnapshot(
            allowPluginReminders: settings.allowPluginReminders,
            style: settings.reminderDeliveryStyle,
            inQuietHours: Self.isInQuietHours(settings: settings, at: now, calendar: calendar)
        )
    }

    /// 路由插件主动发起的提醒：遵循插件提醒开关、免打扰时段、前景抑制与投递样式。
    @discardableResult
    public func notifyPluginReminder(
        pluginID: String,
        pluginName: String,
        title: String,
        body: String,
        revealURL: URL? = nil,
        urgent: Bool = false,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil
    ) -> PluginReminderDeliveryResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty || !cleanBody.isEmpty else {
            return PluginReminderDeliveryResult(delivered: false, reason: "empty_content")
        }

        let settings = overrideSettings ?? settingsProvider()
        guard settings.allowPluginReminders else {
            return PluginReminderDeliveryResult(delivered: false, reason: "disabled_by_user")
        }

        let now = overrideDate ?? nowProvider()
        if !urgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return PluginReminderDeliveryResult(delivered: false, reason: "quiet_hours")
        }

        let safeRevealURL = (revealURL?.isFileURL == true) ? revealURL?.standardizedFileURL : nil
        let resolvedName = pluginName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = cleanTitle.isEmpty ? (resolvedName.isEmpty ? pluginID : resolvedName) : cleanTitle
        let pluginSubtitle = resolvedName.isEmpty ? "插件提醒" : "插件 · \(resolvedName)"
        let suppressSystemBanner = !urgent && settings.suppressSystemNotificationsWhenActive && isAppActiveProvider()

        switch settings.reminderDeliveryStyle {
        case .bubbleAndSystem:
            onPluginInAppReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            if suppressSystemBanner {
                onPluginBadgeReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            } else {
                let payload = NotificationPayload(
                    category: .plugin,
                    title: resolvedTitle,
                    subtitle: pluginSubtitle,
                    body: cleanBody,
                    silentSound: !urgent,
                    revealURL: safeRevealURL,
                    activationAction: safeRevealURL.map { .revealURL($0) }
                )
                dispatchDelivery(payload)
            }
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        case .systemOnly:
            if suppressSystemBanner {
                onPluginBadgeReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            } else {
                let payload = NotificationPayload(
                    category: .plugin,
                    title: resolvedTitle,
                    subtitle: pluginSubtitle,
                    body: cleanBody,
                    silentSound: !urgent,
                    revealURL: safeRevealURL,
                    activationAction: safeRevealURL.map { .revealURL($0) }
                )
                dispatchDelivery(payload)
            }
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        case .bubbleOnly:
            onPluginInAppReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        case .badgeOnly:
            onPluginBadgeReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        }
    }

    /// 处理通知横幅点击后的激活与精确路由。
    public func handleNotificationActivation(
        revealPath: String?,
        activationKind: String? = nil,
        syncPresetID: String? = nil
    ) {
        let resolvedAction: NotificationActivationAction?
        switch activationKind {
        case "openTerminal":
            resolvedAction = .openTerminal
        case "openAIInbox":
            resolvedAction = .openAIInbox
        case "openAITimeline":
            resolvedAction = .openAITimeline
        case "openGhostDiff":
            resolvedAction = .openGhostDiff
        case "openTailscalePreferences":
            resolvedAction = .openTailscalePreferences
        case "openTasks":
            resolvedAction = .openTasks
        case "openSyncPreset":
            if let syncPresetID, let uuid = UUID(uuidString: syncPresetID) {
                resolvedAction = .openSyncPreset(uuid)
            } else {
                resolvedAction = nil
            }
        case "openConnectServer":
            resolvedAction = .openConnectServer
        case "revealURL":
            if let revealPath, !revealPath.isEmpty {
                resolvedAction = .revealURL(URL(fileURLWithPath: revealPath).standardizedFileURL)
            } else {
                resolvedAction = nil
            }
        default:
            if let revealPath, !revealPath.isEmpty {
                resolvedAction = .revealURL(URL(fileURLWithPath: revealPath).standardizedFileURL)
            } else {
                resolvedAction = nil
            }
        }

        if let resolvedAction {
            if let onActivateAction {
                onActivateAction(resolvedAction)
                return
            }
            if case .revealURL(let targetURL) = resolvedAction, let onActivateRevealURL {
                onActivateRevealURL(targetURL)
                return
            }
        }
        let isAutomatedEnv =
            ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isAutomatedEnv {
            NSApp.activate()
        }
    }

    private var pendingDeliveryTask: Task<Void, Never>?

    private func dispatchDelivery(_ payload: NotificationPayload) {
        let delivery = self.delivery
        let previous = pendingDeliveryTask
        pendingDeliveryTask = Task {
            _ = await previous?.value
            await delivery.deliver(payload)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.content.sound == nil {
            return [.banner, .list]
        }
        return [.banner, .list, .sound]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let revealPath = userInfo[SystemNotificationDelivery.revealPathUserInfoKey] as? String
        let activationKind = userInfo[SystemNotificationDelivery.activationKindUserInfoKey] as? String
        let syncPresetID = userInfo[SystemNotificationDelivery.syncPresetIDUserInfoKey] as? String
        await handleNotificationActivation(
            revealPath: revealPath,
            activationKind: activationKind,
            syncPresetID: syncPresetID
        )
    }
}
