import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Notification Service and Plugin Preview Gating Tests", .serialized)
struct NotificationAndPluginGatingTests {

    private final class RecordedNotificationDelivery: NotificationDelivering, @unchecked Sendable {
        private let lock = NSLock()
        private var _delivered: [NotificationPayload] = []
        private var _authorizationRequests = 0

        var delivered: [NotificationPayload] {
            lock.withLock { _delivered }
        }

        var authorizationRequests: Int {
            lock.withLock { _authorizationRequests }
        }

        func requestAuthorizationIfNeeded() async {
            lock.withLock { _authorizationRequests += 1 }
        }

        func deliver(_ payload: NotificationPayload) async {
            lock.withLock { _delivered.append(payload) }
        }
    }

    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }

    private static func utcDate(hour: Int, minute: Int = 0) -> Date {
        let cal = utcCalendar()
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 6
        comps.day = 15
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return cal.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    @Test("System notification center availability guard skips unbundled and XCTest environments")
    func systemNotificationCenterAvailabilityGuard() {
        #expect(!NotificationService.isSystemNotificationCenterAvailable(bundleIdentifier: nil, environment: [:]))
        #expect(!NotificationService.isSystemNotificationCenterAvailable(bundleIdentifier: "", environment: [:]))
        #expect(!NotificationService.isSystemNotificationCenterAvailable(bundleIdentifier: "   ", environment: [:]))
        #expect(
            !NotificationService.isSystemNotificationCenterAvailable(
                bundleIdentifier: "com.gotoo.app",
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
            )
        )
        #expect(
            NotificationService.isSystemNotificationCenterAvailable(
                bundleIdentifier: "com.gotoo.app",
                environment: [:]
            )
        )
    }

    @Test("Quiet hours evaluation handles disabled, same-day, overnight wrap-around, and equal boundaries")
    func quietHoursWrapAroundEvaluation() {
        let cal = Self.utcCalendar()

        // Disabled quiet hours never suppresses
        let disabled = NotificationSettings(quietHoursEnabled: false, quietHoursStartHour: 22, quietHoursEndHour: 8)
        #expect(!NotificationService.isInQuietHours(settings: disabled, at: Self.utcDate(hour: 23), calendar: cal))
        #expect(!NotificationService.isInQuietHours(settings: disabled, at: Self.utcDate(hour: 3), calendar: cal))

        // Overnight range: 22:00 -> 08:00
        let overnight = NotificationSettings(quietHoursEnabled: true, quietHoursStartHour: 22, quietHoursEndHour: 8)
        #expect(!NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 21, minute: 59), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 22, minute: 0), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 23, minute: 30), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 0, minute: 0), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 7, minute: 59), calendar: cal))
        #expect(!NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 8, minute: 0), calendar: cal))
        #expect(!NotificationService.isInQuietHours(settings: overnight, at: Self.utcDate(hour: 14, minute: 0), calendar: cal))

        // Same-day range: 09:00 -> 17:00
        let daytime = NotificationSettings(quietHoursEnabled: true, quietHoursStartHour: 9, quietHoursEndHour: 17)
        #expect(!NotificationService.isInQuietHours(settings: daytime, at: Self.utcDate(hour: 8, minute: 59), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: daytime, at: Self.utcDate(hour: 9, minute: 0), calendar: cal))
        #expect(NotificationService.isInQuietHours(settings: daytime, at: Self.utcDate(hour: 16, minute: 59), calendar: cal))
        #expect(!NotificationService.isInQuietHours(settings: daytime, at: Self.utcDate(hour: 17, minute: 0), calendar: cal))

        // Equal start and end hours represent an empty window
        let equalWindow = NotificationSettings(quietHoursEnabled: true, quietHoursStartHour: 22, quietHoursEndHour: 22)
        #expect(!NotificationService.isInQuietHours(settings: equalWindow, at: Self.utcDate(hour: 22, minute: 0), calendar: cal))
    }

    private final class MutableSettingsBox: @unchecked Sendable {
        var value: NotificationSettings
        init(_ value: NotificationSettings) {
            self.value = value
        }
    }

    @MainActor
    @Test("NotificationService routes task completion and failure notifications respecting settings and quiet hours")
    func taskNotificationRoutingAndQuietHours() async {
        let delivery = RecordedNotificationDelivery()
        let cal = Self.utcCalendar()
        let currentSettings = MutableSettingsBox(
            NotificationSettings(
                notifyOnTaskCompletion: true,
                notifyOnAutoInstall: true,
                quietHoursEnabled: true,
                quietHoursStartHour: 22,
                quietHoursEndHour: 8
            ))
        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { currentSettings.value },
            calendar: cal,
            nowProvider: { Self.utcDate(hour: 12) }
        )

        let dest = URL(fileURLWithPath: "/tmp/gotoo-dest", isDirectory: true)
        let allKinds: [TaskQueue.Kind] = [.copy, .move, .compress, .extract, .download, .upload]
        for kind in allKinds {
            let sent = service.notifyTaskFinished(
                kind: kind,
                title: "批量\(kind.rawValue) 3 项",
                destination: dest,
                errorMessage: nil
            )
            #expect(sent)
        }

        let failureSent = service.notifyTaskFinished(
            kind: .copy,
            title: "复制报告.pdf",
            destination: dest,
            errorMessage: "磁盘空间不足"
        )
        #expect(failureSent)

        // Suppressed during quiet hours (23:00 inside 22:00-08:00)
        let quietSent = service.notifyTaskFinished(
            kind: .copy,
            title: "夜间复制",
            destination: dest,
            errorMessage: nil,
            at: Self.utcDate(hour: 23)
        )
        #expect(!quietSent)

        // Suppressed when toggle is disabled
        currentSettings.value.notifyOnTaskCompletion = false
        let disabledSent = service.notifyTaskFinished(
            kind: .move,
            title: "移动文件",
            destination: dest,
            errorMessage: nil
        )
        #expect(!disabledSent)

        // Wait briefly for detached delivery tasks to flush
        for _ in 0..<20 where delivery.delivered.count < 7 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(delivery.delivered.count == 7)
        #expect(delivery.delivered.first?.title == "复制已完成")
        #expect(delivery.delivered.first?.revealURL == dest.standardizedFileURL)
        #expect(delivery.delivered.last?.title == "复制失败")
        #expect(delivery.delivered.last?.body.contains("磁盘空间不足") == true)
    }

    @MainActor
    @Test("NotificationService routes auto-install notifications and click-to-reveal activation")
    func autoInstallNotificationRoutingAndActivation() async {
        let delivery = RecordedNotificationDelivery()
        let cal = Self.utcCalendar()
        let currentSettings = MutableSettingsBox(
            NotificationSettings(
                notifyOnTaskCompletion: true,
                notifyOnAutoInstall: true,
                quietHoursEnabled: true,
                quietHoursStartHour: 22,
                quietHoursEndHour: 8
            ))
        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { currentSettings.value },
            calendar: cal,
            nowProvider: { Self.utcDate(hour: 15) }
        )

        let installedApp = URL(fileURLWithPath: "/Applications/Sample.app", isDirectory: true)
        let dmgSource = URL(fileURLWithPath: "/tmp/Sample.dmg")
        let successResult = AppInstallResult(
            sourceURL: dmgSource,
            installedAppURLs: [installedApp],
            installedAppNames: ["Sample.app"],
            ejectedMountPoints: [],
            succeeded: true,
            summaryMessage: "已自动安装 Sample.app 到「应用程序」"
        )

        #expect(service.notifyAutoInstallFinished(results: [successResult]))
        #expect(!service.notifyAutoInstallFinished(results: [successResult], at: Self.utcDate(hour: 1)))

        currentSettings.value.notifyOnAutoInstall = false
        #expect(!service.notifyAutoInstallFinished(results: [successResult]))

        for _ in 0..<20 where delivery.delivered.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(delivery.delivered.count == 1)
        #expect(delivery.delivered[0].title == "应用自动安装完成")
        #expect(delivery.delivered[0].revealURL == installedApp.standardizedFileURL)

        // Verify clicking banner routes to reveal callback
        var revealedURL: URL?
        service.onActivateRevealURL = { url in
            revealedURL = url
        }
        service.handleNotificationActivation(revealPath: installedApp.path)
        #expect(revealedURL?.isFileURL == true)
        #expect(revealedURL?.standardizedFileURL.path == installedApp.standardizedFileURL.path)
    }

    @MainActor
    @Test("Preferences Service Hub, sidebar status card, and unbuilt plugin/developer controls render P1 preview gating")
    func preferencesPluginPreviewGatingAndActiveDiagnostics() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)

        // Sidebar status card must never show active plugin runtime ("插件开")
        let statusSummary = prefs.serviceStatusCardForTesting.statusSummaryText
        #expect(!statusSummary.contains("插件开"))
        #expect(statusSummary.contains("插件预览"))

        // Service Hub plugin row must show preview state, not active state
        prefs.showPage(.serviceHub)
        let hubTexts = prefs.renderedTextsInBodyForTesting
        #expect(hubTexts.contains(where: { $0.contains("插件运行时预览中") }))
        #expect(!hubTexts.contains(where: { $0.contains("已启用插件系统") }))

        // Plugins page: unbuilt controls disabled with P1 preview badge, active buttons remain enabled
        prefs.showPage(.plugins)
        let pluginTexts = prefs.renderedTextsInBodyForTesting
        #expect(pluginTexts.contains("P1 预览"))
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "启用 Gotoo 插件系统") == false)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "允许从 GitHub 开放社区安装插件") == false)
        #expect(prefs.textFieldIsEnabledInBodyForTesting(placeholder: PluginSystemSettings.defaultRegistryURL) == false)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "恢复官方源") == false)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "在访达中显示") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "打开规范文档") == true)

        // Notifications page: task/auto-install/quiet-hours enabled, plugin reminder controls disabled
        prefs.showPage(.notifications)
        let notifTexts = prefs.renderedTextsInBodyForTesting
        #expect(notifTexts.contains("P1 预览"))
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "批量文件任务完成时发送提醒") == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "安装包自动安装完成后发送提醒") == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "启用免打扰时段") == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "允许插件发送定时与智能提醒") == false)
        #expect(prefs.segmentedIsEnabledInBodyForTesting(accessibilityLabel: "提醒呈现方式") == false)

        // Developer page: unbuilt plugin dev controls disabled, active diagnostics remain clickable
        prefs.showPage(.developer)
        let devTexts = prefs.renderedTextsInBodyForTesting
        #expect(devTexts.contains("P1 预览"))
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "启用插件开发者模式") == false)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "允许 WKWebView 审查器（Inspect Element）") == false)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "输出详细插件运行时日志") == false)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "添加本地目录…") == false)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "配置目录") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "插件目录") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "语义索引") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "MCP 待审") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "复制 MCP 配置") == true)
    }
}
