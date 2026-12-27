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

    private final class MutableBoolBox: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) {
            self.value = value
        }
    }

    @MainActor
    @Test("NotificationService suppresses local moves & routine copies while routing remote transfers, long tasks, quiet hours, and foreground suppression")
    func taskNotificationRoutingAndQuietHours() async {
        let delivery = RecordedNotificationDelivery()
        let cal = Self.utcCalendar()
        let currentSettings = MutableSettingsBox(
            NotificationSettings(
                notifyOnTaskCompletion: true,
                notifyOnAutoInstall: true,
                notifyOnRemoteEvents: true,
                notifyOnAIAutomation: true,
                suppressSystemNotificationsWhenActive: true,
                quietHoursEnabled: true,
                quietHoursStartHour: 22,
                quietHoursEndHour: 8
            ))
        let appActive = MutableBoolBox(false)
        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { currentSettings.value },
            calendar: cal,
            nowProvider: { Self.utcDate(hour: 12) },
            isAppActiveProvider: { appActive.value }
        )

        let dest = URL(fileURLWithPath: "/tmp/gotoo-dest", isDirectory: true)

        // 1. Local file moves NEVER notify (both success and failure)
        #expect(
            service.routeTaskFinished(
                kind: .move,
                title: "移动 2 项 → Downloads",
                destination: dest,
                errorMessage: nil
            ) == .suppressed(reason: "local_move_silent")
        )
        #expect(
            service.routeTaskFinished(
                kind: .move,
                title: "移动报告.pdf",
                destination: dest,
                errorMessage: "权限不足"
            ) == .suppressed(reason: "local_move_silent")
        )

        // 2. Routine local copies/archives (< 15s) do NOT emit system notification banners
        #expect(
            service.routeTaskFinished(
                kind: .copy,
                title: "复制 1 项 → Downloads",
                destination: dest,
                errorMessage: nil,
                durationSeconds: 0.8
            ) == .suppressed(reason: "routine_local_task_silent")
        )
        #expect(
            service.routeTaskFinished(
                kind: .compress,
                title: "压缩 3 项",
                destination: dest,
                errorMessage: nil,
                durationSeconds: 2.0
            ) == .suppressed(reason: "routine_local_task_silent")
        )

        // 3. Long background local task (>= 15s) emits silent localFile notification
        #expect(
            service.routeTaskFinished(
                kind: .copy,
                title: "跨卷复制大目录",
                destination: dest,
                errorMessage: nil,
                durationSeconds: 18.0
            ) == .systemNotification
        )

        // 4. Remote download & upload route under .remoteServer
        #expect(
            service.routeTaskFinished(
                kind: .download,
                title: "下载 remote.zip",
                destination: dest,
                errorMessage: nil,
                isRemoteTransfer: true
            ) == .systemNotification
        )
        #expect(
            service.routeTaskFinished(
                kind: .upload,
                title: "上传 build.tar.gz",
                destination: dest,
                errorMessage: "连接重置",
                isRemoteTransfer: true
            ) == .systemNotification
        )

        // 5. Remote edit save-back is silent on success, notifies on failure
        #expect(
            service.routeTaskFinished(
                kind: .upload,
                title: "自动回传 config.yaml",
                destination: dest,
                errorMessage: nil,
                isRemoteTransfer: true,
                isSilentAutoSaveBack: true
            ) == .inAppStatusAndBadge
        )
        #expect(
            service.routeTaskFinished(
                kind: .upload,
                title: "自动回传 config.yaml",
                destination: dest,
                errorMessage: "SSH 超时",
                isRemoteTransfer: true,
                isSilentAutoSaveBack: true
            ) == .systemNotification
        )

        // 6. Local task failure notifies when backgrounded
        let failureSent = service.notifyTaskFinished(
            kind: .copy,
            title: "复制报告.pdf",
            destination: dest,
            errorMessage: "磁盘空间不足"
        )
        #expect(failureSent)

        // 7. Foreground suppression downgrades non-urgent remote/long notifications to in-app cues
        appActive.value = true
        #expect(
            service.routeTaskFinished(
                kind: .download,
                title: "前台下载",
                destination: dest,
                errorMessage: nil,
                isRemoteTransfer: true
            ) == .inAppStatusAndBadge
        )
        appActive.value = false

        // 8. Suppressed during quiet hours (23:00 inside 22:00-08:00)
        let quietSent = service.notifyTaskFinished(
            kind: .copy,
            title: "夜间复制",
            destination: dest,
            errorMessage: nil,
            at: Self.utcDate(hour: 23),
            durationSeconds: 30.0
        )
        #expect(!quietSent)

        // 9. Suppressed when toggle is disabled
        currentSettings.value.notifyOnTaskCompletion = false
        let disabledSent = service.notifyTaskFinished(
            kind: .copy,
            title: "复制文件",
            destination: dest,
            errorMessage: nil,
            durationSeconds: 30.0
        )
        #expect(!disabledSent)

        for _ in 0..<25 where delivery.delivered.count < 5 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivery.delivered.count == 5)
        #expect(delivery.delivered[0].category == .localFile)
        #expect(delivery.delivered[0].title == "复制已完成")
        #expect(delivery.delivered[0].silentSound == true)
        #expect(delivery.delivered[0].revealURL == dest.standardizedFileURL)
        #expect(delivery.delivered[1].category == .remoteServer)
        #expect(delivery.delivered[1].subtitle == "远程传输")
        #expect(delivery.delivered[1].silentSound == true)
        #expect(delivery.delivered[2].category == .remoteServer)
        #expect(delivery.delivered[2].title == "上传失败")
        #expect(delivery.delivered[2].silentSound == false)
        #expect(delivery.delivered[3].category == .remoteServer)
        #expect(delivery.delivered[3].subtitle == "远程编辑回传")
        #expect(delivery.delivered[4].category == .localFile)
        #expect(delivery.delivered[4].title == "复制失败")
        #expect(delivery.delivered[4].body.contains("磁盘空间不足") == true)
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
            try? await Task.sleep(for: .milliseconds(10))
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

        // 13-page catalog restores live .plugins and .developer alongside .notifications and .quickActions
        #expect(PreferencesPageID.allCases.count == 13)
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

        // Service Hub renders active overview + live plugin status + navigation links to AI and Developer
        prefs.showPage(.serviceHub)
        let hubTexts = prefs.renderedTextsInBodyForTesting
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.plugins", defaultValue: "Plugin Runtime & Community")))
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.diagnosticsLink", defaultValue: "Data Folders & Diagnostics")))
        let expectedHubPluginPrefix = String(
            format: GotooL10n.text("prefs.serviceHub.pluginsEnabledCount", defaultValue: "%lld enabled · %lld discovered"),
            Int64(PluginManager.shared.enabledPlugins.count),
            Int64(PluginManager.shared.plugins.count)
        )
        #expect(hubTexts.contains(where: { $0.contains(expectedHubPluginPrefix) }))
        #expect(!hubTexts.contains("P1 预览"))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.openAI", defaultValue: "AI & Intelligence…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.reloadPlugins", defaultValue: "Reload Plugins")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.openPlugins", defaultValue: "Plugins & Community…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.configDir", defaultValue: "Config Folder")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.copyMcp", defaultValue: "Copy MCP Config")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…")) == nil)

        // Plugins page renders built-in calculator card and live toggles (zero preview badges)
        prefs.showPage(.plugins)
        let pluginTexts = prefs.renderedTextsInBodyForTesting
        let expectedCalculatorName = PluginManager.shared.plugin(id: "com.gotoo.calculator")?.localizedName ?? "Soulver Calculator"
        #expect(!pluginTexts.contains("P1 预览"))
        #expect(pluginTexts.contains(expectedCalculatorName))
        #expect(pluginTexts.contains(PluginSource.builtIn.displayTitle))
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.plugins.enableSystemTitle", defaultValue: "Enable Gotoo Plugin System")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.plugins.enableRegistryTitle", defaultValue: "Allow Installing Plugins from GitHub Community")) == nil
        )
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: String(
                    format: GotooL10n.text("prefs.plugins.enableToggleAccessibility", defaultValue: "Enable plugin: %@"),
                    expectedCalculatorName
                )
            ) == true
        )
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.installLocalBtn", defaultValue: "Install Local Plugin…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.rescanBtn", defaultValue: "Rescan")) == true)
        let openPluginBtnTitle = GotooL10n.text("prefs.plugins.openBtn", defaultValue: "Open")
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: openPluginBtnTitle) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.resetRegistryBtn", defaultValue: "Reset Official Registry")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…")) == true)
        #expect(prefs.textFieldIsEnabledInBodyForTesting(placeholder: PluginSystemSettings.defaultRegistryURL) == nil)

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
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text(
                    "prefs.notifications.suppressForegroundTitle", defaultValue: "Use In-App Badges Instead of Banners When Active")) == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text("prefs.notifications.remoteEventsTitle", defaultValue: "Notify on Remote Server, SSH & Tailscale Events"))
                == true)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text(
                    "prefs.notifications.aiAutomationTitle", defaultValue: "Notify on AI Automation Actions Needing Review or Failing")) == true)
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
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.configDir", defaultValue: "Config Folder")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginsDir", defaultValue: "Plugins Folder")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginDataDir", defaultValue: "Plugin Data")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.indexDir", defaultValue: "Semantic Index")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.mcpPending", defaultValue: "MCP Pending")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.openAI", defaultValue: "AI & Intelligence…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.copyMcp", defaultValue: "Copy MCP Config")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…")) == true)

        // Relocated VoiceOver toggle remains enabled on General
        prefs.showPage(.general)
        #expect(
            prefs.toggleIsEnabledInBodyForTesting(
                accessibilityLabel: GotooL10n.text(
                    "prefs.general.a11y.nonEssentialTitle", defaultValue: "Announce Non-Essential Background Updates (VoiceOver)")) == true)
    }

    @MainActor
    @Test("NotificationService differentiates remote/server and AI automation events, handles activation actions, and routes plugin badgeOnly silently")
    func remoteAIPluginRoutingAndActivation() async {
        let delivery = RecordedNotificationDelivery()
        let currentSettings = MutableSettingsBox(NotificationSettings())
        let appActive = MutableBoolBox(false)
        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { currentSettings.value },
            calendar: Self.utcCalendar(),
            nowProvider: { Self.utcDate(hour: 14) },
            isAppActiveProvider: { appActive.value }
        )

        // 1. Remote events: Tailscale auth required & SSH disconnect vs foreground suppression
        #expect(
            service.notifyRemoteEvent(
                eventTitle: "Tailscale 需要登录授权",
                body: "点击完成认证",
                subtitle: "Tailscale",
                isError: false,
                requiresUserAction: true,
                activationAction: .openTailscalePreferences
            ) == .systemNotification
        )
        #expect(
            service.notifyRemoteEvent(
                eventTitle: "SSH 会话已断开",
                body: "prod-web（退出码 255）",
                subtitle: "SSH 远程终端",
                isError: true,
                activationAction: .openTerminal
            ) == .systemNotification
        )

        appActive.value = true
        #expect(
            service.notifyRemoteEvent(
                eventTitle: "SSH 会话已断开",
                body: "prod-web（退出码 255）",
                subtitle: "SSH 远程终端",
                isError: true,
                activationAction: .openTerminal
            ) == .inAppStatusAndBadge
        )
        appActive.value = false

        // 2. AI automation: routine auto-exec stays .badgeOnly; failures & external MCP approval plans notify
        #expect(
            service.notifyAIAutomationEvent(
                title: "AI 自动收件箱已执行",
                body: "成功 4 项",
                subtitle: "AI 自动收件箱",
                isError: false,
                requiresUserAction: false,
                activationAction: .openAITimeline
            ) == .badgeOnly
        )
        #expect(
            service.notifyAIAutomationEvent(
                title: "自动收件箱规则执行失败",
                body: "规则 A 失败 1 项",
                subtitle: "AI 自动收件箱",
                isError: true,
                activationAction: .openAIInbox
            ) == .systemNotification
        )
        #expect(
            service.notifyAIAutomationEvent(
                title: "收到外部 AI 待审批计划",
                body: "共 3 项变更",
                subtitle: "AI 外部代理 · 待审批",
                requiresUserAction: true,
                activationAction: .openGhostDiff
            ) == .systemNotification
        )

        // 3. Plugin .badgeOnly fires onPluginBadgeReminder only (never status bar or OS banner)
        var inAppPluginTitles: [String] = []
        var badgePluginTitles: [String] = []
        service.onPluginInAppReminder = { _, _, title, _, _ in inAppPluginTitles.append(title) }
        service.onPluginBadgeReminder = { _, _, title, _, _ in badgePluginTitles.append(title) }

        currentSettings.value.reminderDeliveryStyle = .badgeOnly
        let badgeRes = service.notifyPluginReminder(
            pluginID: "com.gotoo.calculator",
            pluginName: "灵算计算器",
            title: "提醒角标",
            body: "静默测试"
        )
        #expect(badgeRes.delivered == true)
        #expect(inAppPluginTitles.isEmpty)
        #expect(badgePluginTitles == ["提醒角标"])

        // Foreground .systemOnly falls back to badge reminder when suppressSystemNotificationsWhenActive is true
        appActive.value = true
        currentSettings.value.reminderDeliveryStyle = .systemOnly
        let fgSystemRes = service.notifyPluginReminder(
            pluginID: "com.gotoo.calculator",
            pluginName: "灵算计算器",
            title: "前台系统提醒",
            body: "应退化为角标"
        )
        #expect(fgSystemRes.delivered == true)
        #expect(badgePluginTitles == ["提醒角标", "前台系统提醒"])

        for _ in 0..<25 where delivery.delivered.count < 4 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivery.delivered.count == 4)
        #expect(delivery.delivered[0].category == .remoteServer)
        #expect(delivery.delivered[0].resolvedThreadIdentifier == "gotoo.remoteServer")
        #expect(delivery.delivered[0].silentSound == false)
        #expect(delivery.delivered[1].category == .remoteServer)
        #expect(delivery.delivered[1].activationAction == .openTerminal)
        #expect(delivery.delivered[2].category == .aiAutomation)
        #expect(delivery.delivered[2].activationAction == .openAIInbox)
        #expect(delivery.delivered[3].category == .aiAutomation)
        #expect(delivery.delivered[3].activationAction == .openGhostDiff)

        // 4. Activation action routing
        var activatedActions: [NotificationActivationAction] = []
        service.onActivateAction = { activatedActions.append($0) }
        service.handleNotificationActivation(revealPath: nil, activationKind: "openTerminal")
        service.handleNotificationActivation(revealPath: nil, activationKind: "openAIInbox")
        service.handleNotificationActivation(revealPath: nil, activationKind: "openAITimeline")
        service.handleNotificationActivation(revealPath: nil, activationKind: "openGhostDiff")
        service.handleNotificationActivation(revealPath: nil, activationKind: "openTailscalePreferences")
        service.handleNotificationActivation(revealPath: nil, activationKind: "openTasks")
        service.handleNotificationActivation(revealPath: "/tmp/file.txt", activationKind: "revealURL")
        #expect(
            activatedActions == [
                .openTerminal,
                .openAIInbox,
                .openAITimeline,
                .openGhostDiff,
                .openTailscalePreferences,
                .openTasks,
                .revealURL(URL(fileURLWithPath: "/tmp/file.txt").standardizedFileURL),
            ]
        )
    }

    @MainActor
    @Test("AppState Tailscale transitions trigger tiered notifications only after initial snapshot and populate Sidebar/Toolbar/StatusBar badges")
    func liveSemanticBadgesAndTailscaleTransitions() async {
        let state = AppState.shared
        let origSettings = state.settings
        let origPending = state.cachedPendingInboxCount
        let origUnreadAI = state.unreadAIAutoActionCount
        let origUnreadAIErr = state.unreadAIInboxErrorCount
        let origUnreadRemote = state.unreadRemoteTransferCompletedCount
        let origUnreadPlugin = state.unreadPluginReminderCount
        let origPluginSummary = state.latestPluginReminderSummary
        let origActiveSSH = state.activeSSHSessionCount
        let origSSHAlerts = state.unreadSSHAlertCount
        let origSSHSummary = state.latestSSHAlertSummary
        let origServerIDs = state.activeSSHServerIDs
        let origRemoteHealth = state.remoteServerHealth
        let origCloudHealth = state.cloudAccountHealth
        let origNotifOverride = state.notificationServiceForTesting
        let origTailscaleFetcher = state.tailscaleStatusFetcherForTesting
        let origStatusMsg = state.statusMessage
        let origStatusSev = state.statusSeverity
        let origStatusCat = state.statusCategory
        let origTheme = state.resolvedTheme
        defer {
            state.updateSettings { $0 = origSettings }
            state.cachedPendingInboxCount = origPending
            state.unreadAIAutoActionCount = origUnreadAI
            state.unreadAIInboxErrorCount = origUnreadAIErr
            state.unreadRemoteTransferCompletedCount = origUnreadRemote
            state.unreadPluginReminderCount = origUnreadPlugin
            state.latestPluginReminderSummary = origPluginSummary
            state.activeSSHSessionCount = origActiveSSH
            state.unreadSSHAlertCount = origUnreadSSHAlertsOrZero(origSSHAlerts)
            state.latestSSHAlertSummary = origSSHSummary
            state.activeSSHServerIDs = origServerIDs
            state.remoteServerHealth = origRemoteHealth
            state.cloudAccountHealth = origCloudHealth
            state.notificationServiceForTesting = origNotifOverride
            state.tailscaleStatusFetcherForTesting = origTailscaleFetcher
            state.setStatus(origStatusMsg, severity: origStatusSev, category: origStatusCat, announce: false)
            state.setResolvedThemeForTesting(origTheme)
            state.rebuildSidebarNodes()
        }

        func origUnreadSSHAlertsOrZero(_ v: Int) -> Int { v }

        let delivery = RecordedNotificationDelivery()
        let testService = NotificationService(
            delivery: delivery,
            settingsProvider: { state.settings.notifications },
            calendar: Self.utcCalendar(),
            nowProvider: { Self.utcDate(hour: 11) },
            isAppActiveProvider: { false }
        )
        state.notificationServiceForTesting = testService

        let peerA = TailscaleNode(
            id: "node-a",
            hostName: "mac-studio",
            dnsName: "mac-studio.ts.net",
            ipv4: "100.64.0.10",
            ipv6: nil,
            os: "macos",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil
        )
        let srvID = UUID()
        let srv = ServerConnectionConfig(id: srvID, name: "Prod-SFTP", kind: .sftp, host: "10.0.0.8", port: 22, username: "ops")
        let cloudID = UUID()
        let cloud = CloudDriveAccount(id: cloudID, provider: .googleDrive, displayName: "Work Drive", accountIdentifier: "work@example.com")

        state.updateSettings {
            $0.showTailscaleInSidebar = true
            $0.showRemoteLocations = true
            $0.showCloudLocations = true
            $0.tailscaleEmbeddedEnabled = true
            $0.savedServers = [srv]
            $0.cloudAccounts = [cloud]
            $0.notifications.notifyOnRemoteEvents = true
        }

        // First fetch establishes baseline silently without firing a notification
        state.tailscaleStatusFetcherForTesting = {
            TailscaleStatusSnapshot(
                state: .running,
                source: .embedded,
                cliPath: nil,
                tailnetName: "lab",
                magicDNSSuffix: "ts.net",
                selfNode: nil,
                peers: [peerA]
            )
        }
        state.refreshTailscaleAndSSHAsync(force: true)
        for _ in 0..<25 where !state.tailscaleStatus.state.isRunning {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivery.delivered.isEmpty)

        // Transition to .needsLogin triggers remoteServer notification
        state.tailscaleStatusFetcherForTesting = {
            TailscaleStatusSnapshot(
                state: .needsLogin,
                source: .embedded,
                cliPath: nil,
                tailnetName: "lab",
                magicDNSSuffix: "ts.net",
                selfNode: nil,
                peers: []
            )
        }
        state.refreshTailscaleAndSSHAsync(force: true)
        for _ in 0..<25 where delivery.delivered.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivery.delivered.count == 1)
        #expect(delivery.delivered[0].category == .remoteServer)
        #expect(delivery.delivered[0].activationAction == .openTailscalePreferences)

        // Restore running snapshot for sidebar section badge check
        state.tailscaleStatusFetcherForTesting = {
            TailscaleStatusSnapshot(
                state: .running,
                source: .embedded,
                cliPath: nil,
                tailnetName: "lab",
                magicDNSSuffix: "ts.net",
                selfNode: nil,
                peers: [peerA]
            )
        }
        state.refreshTailscaleAndSSHAsync(force: true)
        for _ in 0..<25 where !state.tailscaleStatus.state.isRunning {
            try? await Task.sleep(for: .milliseconds(10))
        }

        // Verify SidebarNode & SidebarCellView badges
        state.setRemoteServerHealth(.connected, for: srvID)
        state.setCloudAccountHealth(.needsAttention("需要重新授权"), for: cloudID)
        state.rebuildSidebarNodes()

        let tsSection = state.sidebarNodes.first(where: { $0.id == "sec-tailscale" })
        #expect(tsSection?.statusBadgeText == "1")
        #expect(tsSection?.statusIndicatorTone == .success)

        let srvSection = state.sidebarNodes.first(where: { $0.id == "sec-srv" })
        #expect(srvSection?.statusBadgeText == "1")
        #expect(srvSection?.statusIndicatorTone == .success)
        let srvNode = srvSection?.children.first(where: { $0.serverID == srvID })
        #expect(srvNode?.statusIndicatorTone == .success)

        let cloudSection = state.sidebarNodes.first(where: { $0.id == "sec-cloud" })
        #expect(cloudSection?.statusBadgeText == "1")
        #expect(cloudSection?.statusIndicatorTone == .warning)

        if let tsSection {
            let secCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 224, height: 24))
            secCell.configure(node: tsSection, selected: false, isFirstSection: false, isExpanded: true)
            secCell.layoutSubtreeIfNeeded()
            #expect(secCell.statusIndicatorHiddenForTesting == false)
            #expect(secCell.statusIndicatorTextForTesting == "1")
            #expect(secCell.statusIndicatorToneForTesting == .success)
        }

        // Verify StatusBarView badges & StatusCategory differentiation
        state.cachedPendingInboxCount = 3
        state.unreadAIInboxErrorCount = 0
        state.unreadAIAutoActionCount = 5
        state.unreadRemoteTransferCompletedCount = 1
        let a11yTheme = ResolvedTheme.resolve(
            preset: origTheme.preset,
            isDark: false,
            increasedContrast: false,
            differentiateWithoutColor: true
        )
        state.setResolvedThemeForTesting(a11yTheme)
        state.setStatus("已连接 SSH 会话", severity: .info, category: .remoteServer, announce: false)

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.statusBarHeight))
        var inspectedCount = 0
        statusBar.onTasksInspected = {
            inspectedCount += 1
            state.markRemoteTransfersSeen()
        }
        statusBar.update(pane: nil, statusText: state.statusMessage, activeTasks: 0, totalTasks: 1)
        statusBar.layoutSubtreeIfNeeded()

        #expect(statusBar.visibleMessageIconSymbolNameForTesting == "network")
        #expect(statusBar.visibleMessageTextForTesting == "远程：已连接 SSH 会话")
        #expect(statusBar.aiInboxBadgeCountForTesting == 3)
        #expect(statusBar.aiInboxBadgeToneForTesting == .accent)
        #expect(statusBar.aiTimelineBadgeCountForTesting == 5)
        #expect(statusBar.taskShowsIndicatorDotForTesting == true)
        #expect(statusBar.taskBadgeCountForTesting == 0)

        statusBar.clickTaskButtonForTesting()
        #expect(inspectedCount == 1)
        statusBar.update(pane: nil, statusText: state.statusMessage, activeTasks: 0, totalTasks: 1)
        #expect(statusBar.taskShowsIndicatorDotForTesting == false)

        state.unreadAIInboxErrorCount = 2
        statusBar.update(pane: nil, statusText: state.statusMessage, activeTasks: 0, totalTasks: 1)
        #expect(statusBar.aiInboxBadgeCountForTesting == 2)
        #expect(statusBar.aiInboxBadgeToneForTesting == .danger)

        // Verify ToolbarView terminal & plugin badges
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 960, height: 40))
        state.activeSSHSessionCount = 2
        state.unreadSSHAlertCount = 0
        state.unreadPluginReminderCount = 4
        toolbar.syncNotificationIndicators()
        #expect(toolbar.terminalButtonForTesting.badgeCount == 2)
        #expect(toolbar.terminalButtonForTesting.badgeTone == .success)
        #expect(toolbar.pluginButtonForTesting.badgeCount == 4)
        #expect(toolbar.pluginButtonForTesting.badgeTone == .accent)

        state.recordSSHAlert(summary: "SSH 会话已断开：prod-web")
        toolbar.syncNotificationIndicators()
        #expect(toolbar.terminalButtonForTesting.badgeCount == 1)
        #expect(toolbar.terminalButtonForTesting.badgeTone == .danger)

        state.markSSHAlertsSeen()
        state.markPluginRemindersSeen()
        toolbar.syncNotificationIndicators()
        #expect(toolbar.terminalButtonForTesting.badgeCount == 2)
        #expect(toolbar.terminalButtonForTesting.badgeTone == .success)
        #expect(toolbar.pluginButtonForTesting.badgeCount == 0)
    }
}
