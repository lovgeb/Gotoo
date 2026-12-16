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

/// 本地通知投递载荷（严格 Sendable，避免跨并发域传递非 Sendable 的 UNNotificationRequest）。
public struct NotificationPayload: Sendable, Equatable {
    public let identifier: String
    public let title: String
    public let body: String
    public let revealURL: URL?

    public init(identifier: String = UUID().uuidString, title: String, body: String, revealURL: URL? = nil) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.revealURL = revealURL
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
        content.body = payload.body
        content.sound = .default
        if let revealURL = payload.revealURL, revealURL.isFileURL {
            content.userInfo = [revealPathUserInfoKey: revealURL.standardizedFileURL.path]
        }

        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

/// 原生 macOS 通知服务：封装 UNUserNotificationCenter 代理、懒授权、免打扰时段评估与横幅投递。
@MainActor
public final class NotificationService: NSObject, UNUserNotificationCenterDelegate {

    public static let shared = NotificationService()

    public var onActivateRevealURL: ((URL) -> Void)?
    public var onPluginInAppReminder: ((String, String, String, String, URL?) -> Void)?

    private let delivery: any NotificationDelivering
    private let settingsProvider: @MainActor () -> NotificationSettings
    private let calendar: Calendar
    private let nowProvider: @MainActor () -> Date

    public init(
        delivery: any NotificationDelivering = SystemNotificationDelivery(),
        settingsProvider: @escaping @MainActor () -> NotificationSettings = { AppState.shared.settings.notifications },
        calendar: Calendar = .current,
        nowProvider: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.delivery = delivery
        self.settingsProvider = settingsProvider
        self.calendar = calendar
        self.nowProvider = nowProvider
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

    /// 路由任务队列完成或失败通知。返回是否已派发投递。
    @discardableResult
    public func notifyTaskFinished(
        kind: TaskQueue.Kind,
        title: String,
        destination: URL,
        errorMessage: String?,
        settings overrideSettings: NotificationSettings? = nil,
        at overrideDate: Date? = nil,
        isUrgent: Bool = false
    ) -> Bool {
        let settings = overrideSettings ?? settingsProvider()
        guard settings.notifyOnTaskCompletion else { return false }
        let now = overrideDate ?? nowProvider()
        if !isUrgent && Self.isInQuietHours(settings: settings, at: now, calendar: calendar) {
            return false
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
            title: notificationTitle,
            body: notificationBody,
            revealURL: destination.isFileURL ? destination.standardizedFileURL : nil
        )
        dispatchDelivery(payload)
        return true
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

        let payload = NotificationPayload(
            title: notificationTitle,
            body: notificationBody,
            revealURL: revealURL?.isFileURL == true ? revealURL?.standardizedFileURL : nil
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

    /// 路由插件主动发起的提醒：遵循插件提醒开关、免打扰时段与投递样式。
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

        switch settings.reminderDeliveryStyle {
        case .bubbleAndSystem:
            onPluginInAppReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            let payload = NotificationPayload(
                title: resolvedTitle,
                body: cleanBody,
                revealURL: safeRevealURL
            )
            dispatchDelivery(payload)
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        case .systemOnly:
            let payload = NotificationPayload(
                title: resolvedTitle,
                body: cleanBody,
                revealURL: safeRevealURL
            )
            dispatchDelivery(payload)
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        case .bubbleOnly, .badgeOnly:
            onPluginInAppReminder?(pluginID, resolvedName, resolvedTitle, cleanBody, safeRevealURL)
            return PluginReminderDeliveryResult(delivered: true, reason: nil)
        }
    }

    /// 处理通知横幅点击后的激活与目录/应用定位。
    public func handleNotificationActivation(revealPath: String?) {
        if let revealPath, !revealPath.isEmpty {
            let targetURL = URL(fileURLWithPath: revealPath).standardizedFileURL
            if let onActivateRevealURL {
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
        [.banner, .list, .sound]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let revealPath = response.notification.request.content.userInfo[SystemNotificationDelivery.revealPathUserInfoKey] as? String
        await handleNotificationActivation(revealPath: revealPath)
    }
}
