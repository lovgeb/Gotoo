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
    @Test("Preferences 10-page catalog keeps wired Notifications controls, Service Hub diagnostics, and removes unwired Plugin/Developer pages")
    func preferencesPluginPreviewGatingAndActiveDiagnostics() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)

        // Unwired plugin and developer pages are removed; notifications page stays wired
        #expect(PreferencesPageID.allCases.count == 10)
        #expect(PreferencesPageID(rawValue: "plugins") == nil)
        #expect(PreferencesPageID(rawValue: "developer") == nil)
        #expect(PreferencesPageID(rawValue: "notifications") == .notifications)

        // Sidebar status card must never show active or preview plugin runtime labels
        let statusSummary = prefs.serviceStatusCardForTesting.statusSummaryText
        #expect(!statusSummary.contains("插件开"))
        #expect(!statusSummary.contains("插件关"))
        #expect(!statusSummary.contains("插件预览"))

        // Service Hub renders active overview + relocated diagnostics + bundled spec link
        prefs.showPage(.serviceHub)
        let hubTexts = prefs.renderedTextsInBodyForTesting
        #expect(hubTexts.contains("数据目录与 MCP 诊断"))
        #expect(!hubTexts.contains(where: { $0.contains("已启用插件系统") }))
        #expect(!hubTexts.contains("插件运行时与社区"))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "配置目录") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "语义索引") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "MCP 待审") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "复制 MCP 配置") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "打开规范文档") == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: "导出诊断包…") == true)
        #expect(!hubTexts.contains("插件目录"))

        // Notifications page contains only wired task/auto-install/quiet-hours toggles
        prefs.showPage(.notifications)
        let notifTexts = prefs.renderedTextsInBodyForTesting
        #expect(!notifTexts.contains("P1 预览"))
        #expect(!notifTexts.contains("允许插件发送定时与智能提醒"))
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "批量文件任务完成时发送提醒") == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "安装包自动安装完成后发送提醒") == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "启用免打扰时段") == true)

        // Relocated VoiceOver toggle is enabled on General
        prefs.showPage(.general)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: "播报非必要后台状态更新（VoiceOver）") == true)
    }
}
