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
    @Test("Preferences 12-page catalog wires live Plugins, Developer, Notifications plugin reminders, Service Hub diagnostics, and General VoiceOver")
    func preferencesTwelvePageLivePluginWiring() {
        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        let origNotifSettings = state.settings.notifications
        defer {
            state.updateSettings {
                $0.pluginSystem = origPluginSettings
                $0.notifications = origNotifSettings
            }
            PluginManager.shared.reloadAll()
        }

        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
            $0.notifications.allowPluginReminders = true
            $0.notifications.reminderDeliveryStyle = .bubbleAndSystem
        }
        PluginManager.shared.reloadAll()

        let prefs = PreferencesWindowController(restoreLastCategory: false)

        // 12-page catalog restores live .plugins and .developer alongside .notifications
        #expect(PreferencesPageID.allCases.count == 12)
        #expect(PreferencesPageID.sidebarGroups.count == 4)
        #expect(PreferencesPageID(rawValue: "plugins") == .plugins)
        #expect(PreferencesPageID(rawValue: "developer") == .developer)
        #expect(PreferencesPageID(rawValue: "notifications") == .notifications)

        // Sidebar status card displays real enabled plugin count without preview badges
        let statusSummary = prefs.serviceStatusCardForTesting.statusSummaryText
        let expectedPluginsEnabled = String(
            format: GotooL10n.text("prefs.serviceCard.pluginsEnabled", defaultValue: "%lld plugins enabled"),
            Int64(PluginManager.shared.enabledPlugins.count)
        )
        #expect(statusSummary.contains(expectedPluginsEnabled))
        #expect(!statusSummary.contains("插件预览"))
        #expect(!statusSummary.contains("P1 预览"))

        // Service Hub renders active overview + live plugin status + diagnostics + bundled spec link
        prefs.showPage(.serviceHub)
        let hubTexts = prefs.renderedTextsInBodyForTesting
        #expect(hubTexts.contains(GotooL10n.text("prefs.section.serviceHub.dataAndMcp", defaultValue: "Data Folders & MCP Diagnostics")))
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.plugins", defaultValue: "Plugin Runtime & Community")))
        let expectedHubPluginPrefix = String(
            format: GotooL10n.text("prefs.serviceHub.pluginsEnabledCount", defaultValue: "%lld enabled · %lld discovered"),
            Int64(PluginManager.shared.enabledPlugins.count),
            Int64(PluginManager.shared.plugins.count)
        )
        #expect(hubTexts.contains(where: { $0.contains(expectedHubPluginPrefix) }))
        #expect(!hubTexts.contains("P1 预览"))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.reloadPlugins", defaultValue: "Reload Plugins")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.openPlugins", defaultValue: "Plugins & Community…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.configDir", defaultValue: "Config Folder")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.indexDir", defaultValue: "Semantic Index")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.mcpPending", defaultValue: "MCP Pending")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.copyMcp", defaultValue: "Copy MCP Config")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…")) == true)

        // Plugins page renders built-in calculator card and live toggles (zero preview badges)
        prefs.showPage(.plugins)
        let pluginTexts = prefs.renderedTextsInBodyForTesting
        #expect(!pluginTexts.contains("P1 预览"))
        #expect(pluginTexts.contains("灵算计算器"))
        #expect(pluginTexts.contains("内置"))
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.plugins.enableSystemTitle", defaultValue: "Enable Gotoo Plugin System")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.plugins.enableRegistryTitle", defaultValue: "Allow Installing Plugins from GitHub Community")) == true
        )
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: String(
                    format: GotooL10n.text("prefs.plugins.enableToggleAccessibility", defaultValue: "Enable plugin: %@"),
                    "灵算计算器"
                )
            ) == true
        )
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.installLocalBtn", defaultValue: "Install Local Plugin…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.rescanBtn", defaultValue: "Rescan")) == true)
        let openPluginBtnTitle = GotooL10n.text("prefs.plugins.openBtn", defaultValue: "Open")
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: openPluginBtnTitle) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.resetRegistryBtn", defaultValue: "Reset Official Registry")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…")) == true)
        #expect(prefs.textFieldIsEnabledInBodyForTesting(placeholder: PluginSystemSettings.defaultRegistryURL) == true)

        // Disabling calculator via PluginManager updates runtime + preferences state
        PluginManager.shared.setPluginEnabled("com.gotoo.calculator", enabled: false)
        #expect(PluginManager.shared.enabledRightPanelPlugins.contains(where: { $0.id == "com.gotoo.calculator" }) == false)
        prefs.showPage(.plugins)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: openPluginBtnTitle) == false)
        PluginManager.shared.setPluginEnabled("com.gotoo.calculator", enabled: true)
        #expect(PluginManager.shared.enabledRightPanelPlugins.contains(where: { $0.id == "com.gotoo.calculator" }) == true)

        // Notifications page wires live plugin reminders switch & delivery style to NotificationService
        prefs.showPage(.notifications)
        let notifTexts = prefs.renderedTextsInBodyForTesting
        let allowPluginRemindersTitle = GotooL10n.text("prefs.notifications.pluginRemindersTitle", defaultValue: "Allow Plugin Scheduled & Smart Reminders")
        let deliveryStyleTitle = GotooL10n.text("prefs.notifications.deliveryStyleTitle", defaultValue: "Reminder Delivery Style")
        #expect(!notifTexts.contains("P1 预览"))
        #expect(notifTexts.contains(allowPluginRemindersTitle))
        #expect(notifTexts.contains(deliveryStyleTitle))
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.notifications.batchTasksTitle", defaultValue: "Notify When Batch File Tasks Finish")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.notifications.autoInstallTitle", defaultValue: "Notify After Auto-Installing Packages")) == true)
        #expect(prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: allowPluginRemindersTitle) == true)
        #expect(prefs.segmentedIsEnabledInBodyForTesting(accessibilityLabel: deliveryStyleTitle) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(accessibilityLabel: GotooL10n.text("prefs.notifications.dndEnableTitle", defaultValue: "Enable Quiet Hours"))
                == true)

        let delivery = RecordedNotificationDelivery()
        let notifService = NotificationService(
            delivery: delivery,
            settingsProvider: { AppState.shared.settings.notifications },
            calendar: Self.utcCalendar(),
            nowProvider: { Self.utcDate(hour: 14) }
        )
        var inAppReminders: [String] = []
        notifService.onPluginInAppReminder = { _, _, title, _, _ in
            inAppReminders.append(title)
        }
        state.updateSettings {
            $0.notifications.allowPluginReminders = true
            $0.notifications.reminderDeliveryStyle = .bubbleOnly
        }
        let allowedResult = notifService.notifyPluginReminder(
            pluginID: "com.gotoo.calculator",
            pluginName: "灵算计算器",
            title: "计算完成",
            body: "结果已保存"
        )
        #expect(allowedResult.delivered == true)
        #expect(inAppReminders == ["计算完成"])

        state.updateSettings { $0.notifications.allowPluginReminders = false }
        let blockedResult = notifService.notifyPluginReminder(
            pluginID: "com.gotoo.calculator",
            pluginName: "灵算计算器",
            title: "静默测试",
            body: "应被拦截"
        )
        #expect(blockedResult.delivered == false)
        #expect(blockedResult.reason == "disabled_by_user")

        // Developer page wires real dev toggles, hot-reload controls, and plugin data directories
        prefs.showPage(.developer)
        let devTexts = prefs.renderedTextsInBodyForTesting
        #expect(!devTexts.contains("P1 预览"))
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.developer.enableModeTitle", defaultValue: "Enable Plugin Developer Mode")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.developer.webInspectorTitle", defaultValue: "Allow WKWebView Inspector (Inspect Element)")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.developer.verboseLogTitle", defaultValue: "Verbose Plugin Runtime Logging")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.addLocalDirBtn", defaultValue: "Add Local Folder…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.reloadAllBtn", defaultValue: "Reload All Now")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginsDir", defaultValue: "Plugins Folder")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginDataDir", defaultValue: "Plugin Data")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.copyMcp", defaultValue: "Copy MCP Config")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…")) == true)

        // Relocated VoiceOver toggle remains enabled on General
        prefs.showPage(.general)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text(
                    "prefs.general.a11y.nonEssentialTitle", defaultValue: "Announce Non-Essential Background Updates (VoiceOver)")) == true)
    }
}
