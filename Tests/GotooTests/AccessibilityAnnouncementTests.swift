import AppKit
import Foundation
import Testing
@testable import GotooCore
@testable import GotooAI

@Suite("Accessibility Announcement Service Tests", .serialized)
struct AccessibilityAnnouncementTests {

    @MainActor
    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    @MainActor
    private final class ManualTestScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        var pendingCount: Int {
            entries.filter { !$0.isCancelled }.count
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    private final class LowPriorityToggle {
        var isEnabled: Bool = true
    }

    @MainActor
    private func makeHarness(
        lowPriorityEnabled: Bool = true
    ) -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
        clock: VirtualClock,
        scheduler: ManualTestScheduler,
        lowPriorityToggle: LowPriorityToggle
    ) {
        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let toggle = LowPriorityToggle()
        toggle.isEnabled = lowPriorityEnabled
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { toggle.isEnabled }
        )
        return (service, poster, clock, scheduler, toggle)
    }

    // MARK: - 1. Priority Mapping, Debouncing, Bypass & Deduplication

    @MainActor
    @Test("Maps StatusSeverity to ARIA19/ARIA22 NSAccessibilityPriorityLevel values")
    func priorityMapping() {
        #expect(AccessibilityAnnouncementService.priority(for: .error) == .high)
        #expect(AccessibilityAnnouncementService.priority(for: .success) == .medium)
        #expect(AccessibilityAnnouncementService.priority(for: .info) == .low)
    }

    @MainActor
    @Test("Debounces rapid channel updates and lets high-priority errors bypass immediately")
    func debouncingAndHighPriorityBypass() {
        let h = makeHarness()

        h.service.announce("第一步", priority: .low, channel: .status)
        h.service.announce("第二步", priority: .medium, channel: .status)
        #expect(h.poster.posted.isEmpty)

        // High-priority error bypasses debounce immediately and cancels pending status item
        h.service.announce("权限不足，无法写入目标目录", priority: .high, channel: .status)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].message == "权限不足，无法写入目标目录")
        #expect(h.poster.posted[0].priority == .high)

        // Advancing past debounce must not emit the cancelled lower-priority message
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.count == 1)

        // Subsequent coalesced updates emit only the latest message
        h.service.announce("更新 A", priority: .low, channel: .commandPalette)
        h.service.announce("更新 B", priority: .low, channel: .commandPalette)
        h.scheduler.advance(by: 0.24)
        #expect(h.poster.posted.count == 1)
        h.scheduler.advance(by: 0.02)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "更新 B")
        #expect(h.poster.posted[1].priority == .low)
    }

    @MainActor
    @Test("Channels are isolated and suppress duplicate consecutive messages within 2 seconds")
    func channelIsolationAndDeduplication() {
        let h = makeHarness()

        h.service.announce("已复制 3 个文件", priority: .medium, channel: .status, debounceInterval: 0)
        h.service.announce("已复制 3 个文件", priority: .medium, channel: .tasks, debounceInterval: 0)
        #expect(h.poster.posted.count == 2)

        // Same message on same channel within 2 seconds is suppressed
        h.clock.advance(by: 1.5)
        h.service.announce("已复制 3 个文件", priority: .medium, channel: .status, debounceInterval: 0)
        #expect(h.poster.posted.count == 2)

        // After 2 seconds window expires, identical message is allowed again
        h.clock.advance(by: 0.6)
        h.service.announce("已复制 3 个文件", priority: .medium, channel: .status, debounceInterval: 0)
        #expect(h.poster.posted.count == 3)
    }

    @MainActor
    @Test("SCR14 preference silences low-priority background announcements while keeping medium and high")
    func lowPriorityPreferenceAndSettingsCodable() throws {
        let h = makeHarness(lowPriorityEnabled: false)

        h.service.announce("后台简报更新", priority: .low, channel: .folderBrief, debounceInterval: 0)
        #expect(h.poster.posted.isEmpty)

        h.service.announce("文件移动完成", priority: .medium, channel: .status, debounceInterval: 0)
        h.service.announce("磁盘空间不足", priority: .high, channel: .status, debounceInterval: 0)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[0].priority == .medium)
        #expect(h.poster.posted[1].priority == .high)

        // UserSettings defaults to true and round-trips cleanly
        let defaults = UserSettings()
        #expect(defaults.enableBackgroundAccessibilityAnnouncements == true)

        let emptyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(emptyDecoded.enableBackgroundAccessibilityAnnouncements == true)

        var custom = UserSettings()
        custom.enableBackgroundAccessibilityAnnouncements = false
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(roundTripped.enableBackgroundAccessibilityAnnouncements == false)
    }

    // MARK: - 2. AppState.setStatus Integration

    @MainActor
    @Test("AppState.setStatus announces errors immediately, coalesces info/success, and skips redundant item counts")
    func appStateSetStatusIntegration() {
        let h = makeHarness()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let state = AppState(
            settingsURL: tempURL,
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        state.announcementService = h.service

        // Redundant item-count summaries at .info are skipped
        state.setStatus("12 个项目", severity: .info)
        state.setStatus("5 个项目 · 已选 2 项", severity: .info)
        state.setStatus("1 个项目", severity: .info)
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.isEmpty)

        // Non-redundant info/success messages coalesce
        state.setStatus("正在搜索…", severity: .info)
        state.setStatus("搜索完成，共命中 4 项", severity: .success)
        h.scheduler.advance(by: 0.2)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].message == "搜索完成，共命中 4 项")
        #expect(h.poster.posted[0].priority == .medium)

        // Errors bypass debounce immediately at .high priority
        state.setStatus("重命名失败：名称冲突", severity: .error)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "重命名失败：名称冲突")
        #expect(h.poster.posted[1].priority == .high)
    }

    // MARK: - 3. StatusBarView Labels & TaskQueue Milestone Throttling

    @MainActor
    @Test("StatusBarView assigns accessibilityLabels and throttles TaskQueue milestones to 10s intervals")
    func statusBarLabelsAndTaskMilestones() {
        let h = makeHarness()
        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 900, height: 26))
        bar.announcementService = h.service

        let labels = bar.accessibilityLabelsForTesting
        #expect(labels.summary == GotooL10n.text("statusBar.a11y.summary", defaultValue: "Directory Item Summary"))
        #expect(labels.message == GotooL10n.text("statusBar.a11y.statusMessage", defaultValue: "Status Message"))
        #expect(labels.freeSpace == GotooL10n.text("statusBar.a11y.freeSpace", defaultValue: "Available Disk Space"))
        #expect(labels.taskProgress == GotooL10n.text("statusBar.a11y.taskProgress", defaultValue: "Background Task Progress"))

        // Task started (0 -> 1)
        bar.simulateTaskLifecycleTickForTesting(activeTasks: 1, firstActiveTitle: "复制 20 个文件", averageProgress: 0.05)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].message.contains("复制 20 个文件"))
        #expect(h.poster.posted[0].priority == .medium)
        #expect(h.scheduler.pendingCount == 0)

        // Progress ticks within 10s must not announce or allocate timers
        h.clock.advance(by: 4.0)
        bar.simulateTaskLifecycleTickForTesting(activeTasks: 1, firstActiveTitle: "复制 20 个文件", averageProgress: 0.35)
        h.clock.advance(by: 5.0)
        bar.simulateTaskLifecycleTickForTesting(activeTasks: 1, firstActiveTitle: "复制 20 个文件", averageProgress: 0.60)
        #expect(h.poster.posted.count == 1)
        #expect(h.scheduler.pendingCount == 0)

        // Once >= 10s elapses, milestone progress is announced at .low priority
        h.clock.advance(by: 1.5)
        bar.simulateTaskLifecycleTickForTesting(activeTasks: 1, firstActiveTitle: "复制 20 个文件", averageProgress: 0.72)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message.contains("72%"))
        #expect(h.poster.posted[1].priority == .low)

        // All tasks completed (1 -> 0)
        h.clock.advance(by: 2.0)
        bar.simulateTaskLifecycleTickForTesting(activeTasks: 0, firstActiveTitle: nil, averageProgress: 0)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].message == GotooL10n.text("statusBar.a11y.allTasksFinished", defaultValue: "All background tasks completed"))
        #expect(h.poster.posted[2].priority == .medium)
    }

    // MARK: - 5. CommandPaletteView

    @MainActor
    @Test("CommandPaletteView debounces filter counts, announces semantic additions, and cancels on dismiss")
    func commandPaletteAnnouncements() {
        _ = NSApplication.shared
        let h = makeHarness()
        let palette = CommandPaletteView()
        palette.announcementService = h.service
        let newFolderTitle = GotooL10n.text("commandPalette.action.newFolder.title", defaultValue: "New Folder")

        // Closed palette must not announce
        palette.applyFilter(query: newFolderTitle)
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.isEmpty)

        // Open palette and rapid typing coalesces to a single 250ms debounced announcement
        palette.open(relativeTo: nil, activeEntries: [])
        #expect(h.poster.posted.isEmpty)

        palette.applyFilter(query: String(newFolderTitle.prefix(2)))
        palette.applyFilter(query: newFolderTitle)
        h.scheduler.advance(by: 0.20)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.10)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(
            h.poster.posted[0].message
                == String(
                    format: GotooL10n.text("commandPalette.a11y.matches", defaultValue: "Found %d matching results"),
                    palette.filteredCount
                )
        )

        // Empty state announcement
        palette.applyFilter(query: "zzzz-no-match-99999")
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == GotooL10n.text("commandPalette.empty", defaultValue: "No matching results"))

        // Async semantic results adding matches triggers updated announcement
        let hit = SearchHit(
            url: URL(fileURLWithPath: "/tmp/report-2026.pdf"),
            fileName: "report-2026.pdf",
            kind: "PDF",
            score: 0.91,
            matchReason: "语义",
            snippet: "年度财务总结"
        )
        palette.applySemanticResultsForTesting(query: "zzzz-no-match-99999", hits: [hit])
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 3)
        #expect(
            h.poster.posted[2].message
                == String(
                    format: GotooL10n.text("commandPalette.a11y.matchesWithSemantic", defaultValue: "Found %d matching results (including semantic search)"),
                    1
                )
        )

        // Pending timer is cancelled on dismiss
        palette.applyFilter(query: newFolderTitle)
        palette.dismiss()
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.count == 3)
    }

    @MainActor
    @Test("CommandPaletteView announces AI banner readiness by priority, stays silent on theme refresh, and cancels on dismiss")
    func commandPaletteAIStatusBannerAnnouncements() async {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.commandPaletteAIStatus.defaultDebounceInterval == 0.15)

        let h = makeHarness(lowPriorityEnabled: false)
        let palette = CommandPaletteView()
        palette.announcementService = h.service
        defer { palette.dismiss(restoreFocus: false) }

        let dir = FileManager.default.temporaryDirectory
        let missingModelsStatus = AIWorkspaceCoordinator.AIOrganizeReadinessStatus(
            effectivePermission: .localOnly,
            matchedRulePath: nil,
            hasAppleIntelligence: false,
            hasLocalModel: false,
            hasCloudModel: false,
            isProbing: false,
            permissionBadgeText: "仅限本地 AI",
            bannerMessage: "未检测到本地或云端模型 · 仅限本地 AI · 将使用内置规则引擎整理"
        )
        let readyStatus = AIWorkspaceCoordinator.AIOrganizeReadinessStatus(
            effectivePermission: .localOnly,
            matchedRulePath: nil,
            hasAppleIntelligence: false,
            hasLocalModel: true,
            hasCloudModel: false,
            isProbing: false,
            permissionBadgeText: "仅限本地 AI",
            bannerMessage: "本地 Ollama 已就绪 · 仅限本地 AI"
        )

        // 1. Missing models probe announces immediately at .high priority (ARIA19)
        palette.onProbeAIStatus = { _ in missingModelsStatus }
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "> ", activeDirectory: dir)
        await palette.waitForAIStatusProbeForTesting()

        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .high)
        #expect(h.poster.posted[0].message == missingModelsStatus.bannerMessage)

        // Theme refresh must stay silent
        palette.applyTheme()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 1)

        // 2. Ready probe announces at .medium priority after 0.15s debounce (ARIA22)
        palette.dismiss(restoreFocus: false)
        palette.onProbeAIStatus = { _ in readyStatus }
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "> ", activeDirectory: dir)
        await palette.waitForAIStatusProbeForTesting()

        #expect(h.poster.posted.count == 1)
        // Filter count updates on .commandPalette must not cancel .commandPaletteAIStatus
        palette.applyFilter(query: "> 整理")
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(h.poster.posted[1].message == readyStatus.bannerMessage)

        // 3. Dismiss cancels pending .commandPaletteAIStatus announcement
        palette.dismiss(restoreFocus: false)
        h.clock.advance(by: 3.0)
        palette.onProbeAIStatus = { _ in readyStatus }
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "> ", activeDirectory: dir)
        await palette.waitForAIStatusProbeForTesting()
        palette.dismiss(restoreFocus: false)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)

        // 4. Exiting AI mode cancels pending .commandPaletteAIStatus announcement
        h.clock.advance(by: 3.0)
        palette.onProbeAIStatus = { _ in readyStatus }
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "> ", activeDirectory: dir)
        await palette.waitForAIStatusProbeForTesting()
        palette.applyFilter(query: "新建")
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)
    }

    // MARK: - 6. GhostDiffWindowController

    @MainActor
    @Test("GhostDiffWindowController debounces user selection actions and stays silent on applyTheme")
    func ghostDiffAnnouncements() {
        _ = NSApplication.shared
        let h = makeHarness()
        let ops = [
            AIFileOperation(
                kind: .move,
                sourceURL: URL(fileURLWithPath: "/tmp/a.txt"),
                destinationURL: URL(fileURLWithPath: "/tmp/dest/a.txt"),
                rationale: "归档文档",
                hasConflict: false,
                isApproved: true
            ),
            AIFileOperation(
                kind: .move,
                sourceURL: URL(fileURLWithPath: "/tmp/b.txt"),
                destinationURL: URL(fileURLWithPath: "/tmp/dest/b.txt"),
                rationale: "归档文档",
                hasConflict: true,
                isApproved: true
            ),
        ]
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理测试目录",
            summary: "移动 2 个文件",
            operations: ops
        )
        let controller = GhostDiffWindowController(plan: plan)
        controller.announcementService = h.service

        // Theme refresh must never announce
        controller.applyTheme()
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.isEmpty)

        // Rapid user actions coalesce into one 200ms debounced announcement
        controller.clearAllOps()
        controller.selectSafeOpsOnly()
        h.scheduler.advance(by: 0.15)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.10)
        #expect(h.poster.posted.count == 1)
        let conflictText = String(format: GotooL10n.text("ghostDiff.stats.conflicts", defaultValue: "%d conflicts"), 1)
        let statsAnnounceFmt = GotooL10n.text("ghostDiff.stats.announcement", defaultValue: "Selected %d of %d, %@")
        #expect(h.poster.posted[0].priority == .medium)
        #expect(h.poster.posted[0].message == String(format: statsAnnounceFmt, 1, 2, conflictText))

        // Row toggle announces updated approval count
        controller.toggleOperation(at: 1)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == String(format: statsAnnounceFmt, 2, 2, conflictText))
    }

    // MARK: - 7. NeuralHairlinePulseView

    @MainActor
    @Test("NeuralHairlinePulseView suppresses flashes under 400ms and announces sustained AI activity transitions")
    func neuralPulseFlashSuppressionAndTransitions() {
        let h = makeHarness()
        let pulse = NeuralHairlinePulseView(frame: NSRect(x: 0, y: 0, width: 480, height: 2))
        pulse.announcementService = h.service
        let theme = ResolvedTheme.resolve(preset: .nordic, isDark: false)

        // Flash shorter than 400ms emits nothing
        pulse.configure(active: true, theme: theme, motionSpeed: .snappy)
        h.scheduler.advance(by: 0.25)
        pulse.configure(active: false, theme: theme, motionSpeed: .snappy)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Sustained activity >= 400ms announces start, ignores repeated layout re-configure, and announces completion
        pulse.configure(active: true, theme: theme, motionSpeed: .snappy)
        h.scheduler.advance(by: 0.45)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(h.poster.posted[0].message == "AI 后台分析已开始")

        // Repeated configure(active: true) during layout does not re-announce
        pulse.configure(active: true, theme: theme, motionSpeed: .snappy)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 1)

        // Completion announces at .low priority
        pulse.configure(active: false, theme: theme, motionSpeed: .snappy)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .low)
        #expect(h.poster.posted[1].message == "AI 后台分析已完成")
    }

    // MARK: - 8. Expanded Channels & Shared Status Helper

    @MainActor
    @Test("All 9 new channels define expected debounce intervals and isolate from each other")
    func expandedChannelsDebounceAndIsolation() {
        #expect(AccessibilityAnnouncementChannel.dedupeStudio.defaultDebounceInterval == 0.20)
        #expect(AccessibilityAnnouncementChannel.folderSync.defaultDebounceInterval == 0.20)
        #expect(AccessibilityAnnouncementChannel.fileTools.defaultDebounceInterval == 0.25)
        #expect(AccessibilityAnnouncementChannel.transactionTimeline.defaultDebounceInterval == 0.15)
        #expect(AccessibilityAnnouncementChannel.batchRename.defaultDebounceInterval == 0.25)
        #expect(AccessibilityAnnouncementChannel.autoInbox.defaultDebounceInterval == 0.30)
        #expect(AccessibilityAnnouncementChannel.cloudDrive.defaultDebounceInterval == 0.15)
        #expect(AccessibilityAnnouncementChannel.quickFilter.defaultDebounceInterval == 0.25)
        #expect(AccessibilityAnnouncementChannel.bottomAIPanel.defaultDebounceInterval == 0.15)

        let h = makeHarness()
        h.service.announce("去重扫描完成", priority: .medium, channel: .dedupeStudio)
        h.service.announce("同步完成", priority: .medium, channel: .folderSync)
        h.service.announce("已切换至回滚历史", priority: .medium, channel: .bottomAIPanel)

        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.map(\.message) == ["已切换至回滚历史"])

        h.scheduler.advance(by: 0.10)
        #expect(h.poster.posted.count == 3)
    }

    @MainActor
    @Test("NSTextField.setAccessibleStatus updates visual text and routes announcements by priority")
    func textFieldAccessibleStatusHelper() {
        let h = makeHarness(lowPriorityEnabled: true)
        let field = NSTextField(labelWithString: "")

        // Low-priority announcement respects debounce and toggle
        field.setAccessibleStatus("正在扫描…", priority: .low, channel: .dedupeStudio, service: h.service)
        #expect(field.stringValue == "正在扫描…")
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(h.poster.posted[0].message == "正在扫描…")

        // Custom announcementMessage overrides spoken text while preserving visual stringValue
        field.setAccessibleStatus(
            "✓ 3 项",
            priority: .medium,
            channel: .fileTools,
            service: h.service,
            announcementMessage: "操作完成，共 3 项"
        )
        #expect(field.stringValue == "✓ 3 项")
        h.scheduler.advance(by: 0.26)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(h.poster.posted[1].message == "操作完成，共 3 项")

        // announce: false updates visual label silently
        field.setAccessibleStatus("静态默认提示", priority: .low, channel: .cloudDrive, service: h.service, announce: false)
        #expect(field.stringValue == "静态默认提示")
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)

        // High-priority bypasses debounce and ignores lowPriorityEnabled = false
        h.lowPriorityToggle.isEnabled = false
        field.setAccessibleStatus("校验失败", priority: .high, channel: .fileTools, service: h.service)
        #expect(field.stringValue == "校验失败")
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .high)
        #expect(h.poster.posted[2].message == "校验失败")
    }

    // MARK: - 9. DedupeStudioWindowController

    @MainActor
    @Test("DedupeStudioWindowController announces dirty params, scan summaries, and cancels on close")
    func dedupeStudioAnnouncements() {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        controller.announcementService = h.service

        controller.triggerParamsDirtyForTesting()
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(h.poster.posted[0].message == GotooL10n.text("dedupeStudio.status.paramsChanged", defaultValue: "Settings changed"))

        let group = DuplicateGroup(
            kind: .exactByte,
            title: "精确重复",
            items: [
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("a.txt"),
                    sizeBytes: 1024,
                    isRecommendedKeeper: true,
                    selectedForTrash: false
                ),
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("b.txt"),
                    sizeBytes: 1024,
                    isRecommendedKeeper: false,
                    selectedForTrash: true
                ),
            ]
        )
        controller.applyScanResultsForTesting([group])
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(
            h.poster.posted[1].message.contains(
                GotooL10n.format("dedupeStudio.summary.groupsWithSizeFormat", defaultValue: "%lld groups · %@", Int64(1), FileSizeFormatter.formatCompact(1024))
            )
        )

        controller.applyScanResultsForTesting([])
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .medium)
        #expect(h.poster.posted[2].message == GotooL10n.text("dedupeStudio.empty.title", defaultValue: "No Duplicate Files Found"))

        // Pending announcement is cancelled when closing
        controller.triggerParamsDirtyForTesting()
        controller.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
    }

    // MARK: - 10. FolderSyncWindowController

    @MainActor
    @Test("FolderSyncWindowController announces completion, failure at high priority, cancellation, and close cleanup")
    func folderSyncAnnouncements() {
        let h = makeHarness(lowPriorityEnabled: false)
        let dir = FileManager.default.temporaryDirectory
        let controller = FolderSyncWindowController(leftURL: dir, rightURL: dir)
        controller.announcementService = h.service
        defer { controller.window?.orderOut(nil) }

        // Clean completion announces at .medium
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(succeeded: 3, failed: 0, cancelled: false, errors: [], transactionID: nil)
        )
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .medium)
        #expect(
            h.poster.posted[0].message
                == String(
                    format: GotooL10n.text("folderSync.status.completedSuccessFormat", defaultValue: "Sync complete: %d succeeded"),
                    3
                )
        )

        // Failures announce immediately at .high even when low-priority announcements are disabled
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(succeeded: 1, failed: 2, cancelled: false, errors: ["权限不足"], transactionID: nil)
        )
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)
        #expect(
            h.poster.posted[1].message
                == String(
                    format: GotooL10n.text(
                        "folderSync.status.completedWithFailuresFormat",
                        defaultValue: "Sync complete: %d succeeded, %d failed"
                    ),
                    1,
                    2
                )
        )

        // User-cancelled sync announces at .medium
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(succeeded: 1, failed: 0, cancelled: true, errors: [], transactionID: nil)
        )
        h.scheduler.advance(by: 0.21)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .medium)
        #expect(
            h.poster.posted[2].message
                == String(
                    format: GotooL10n.text("folderSync.status.cancelledSummaryFormat", defaultValue: "Sync cancelled (%d completed)"),
                    1
                )
        )

        // Pending announcement is cancelled on window close
        controller.applyExecutionResultForTesting(
            FolderSyncExecutionResult(succeeded: 4, failed: 0, cancelled: false, errors: [], transactionID: nil)
        )
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
    }

    // MARK: - 11. TransactionTimelineWindowController

    @MainActor
    @Test("TransactionTimelineWindowController announces rollback success, failure, and cancels on close")
    func transactionTimelineAnnouncements() throws {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-timeline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let controller = TransactionTimelineWindowController(journal: TransactionJournal(database: db), embedded: true)
        controller.announcementService = h.service

        controller.applyRollbackSuccessForTesting("已回滚 2 项操作")
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .medium)
        #expect(h.poster.posted[0].message == "已回滚 2 项操作")

        controller.applyRollbackFailureForTesting("目标文件不存在")
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)
        #expect(h.poster.posted[1].message == "回滚异常：目标文件不存在")

        controller.applyRollbackSuccessForTesting("已回滚 1 项操作")
        controller.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)
    }

    @MainActor
    @Test("TransactionTimelineWindowController announces journal load failures at high priority and copy confirmations at medium priority")
    func transactionTimelineLoadFailureAndCopyAnnouncements() throws {
        let h = makeHarness(lowPriorityEnabled: false)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-timeline-err-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let controller = TransactionTimelineWindowController(journal: TransactionJournal(database: db), embedded: true)
        controller.announcementService = h.service

        // Normal reload without error stays silent
        controller.reload()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Journal read failure announces immediately at .high priority
        _ = try db.execute("DROP TABLE transactions;")
        controller.reload()
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .high)
        let expectedLoadTitle = GotooL10n.text("timeline.loadError.title", defaultValue: "Unable to load history")
        #expect(h.poster.posted[0].message.contains(expectedLoadTitle))
        #expect(h.poster.posted[0].message.contains(controller.loadErrorMessageForTesting))

        // Restore schema so subsequent reloads succeed silently
        _ = try db.execute(
            """
            CREATE TABLE transactions (
                tx_id TEXT PRIMARY KEY,
                origin TEXT NOT NULL,
                title TEXT NOT NULL,
                created_at REAL NOT NULL,
                status TEXT NOT NULL
            );
            """
        )
        controller.reload()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 1)

        // Rollback failure banner copy button updates inlineStatusLabel and announces at .medium priority
        controller.applyRollbackFailureForTesting("目标文件不存在")
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)

        let expectedCopied = GotooL10n.text("timeline.rollback.copied", defaultValue: "Copied rollback error details")
        NSPasteboard.general.clearContents()
        _ = controller.rollbackErrorCopyButtonForTesting.accessibilityPerformPress()
        #expect(controller.inlineStatusTextForTesting == expectedCopied)
        #expect(controller.inlineStatusLabelForTesting.isHidden == false)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .medium)
        #expect(h.poster.posted[2].message == expectedCopied)

        // Dismissing the banner clears the copy confirmation
        _ = controller.rollbackErrorDismissButtonForTesting.accessibilityPerformPress()
        #expect(controller.inlineStatusTextForTesting.isEmpty)
        #expect(controller.inlineStatusLabelForTesting.isHidden == true)

        // Subsequent reload also clears the copy confirmation
        h.clock.advance(by: 3.0)
        controller.applyRollbackFailureForTesting("权限不足")
        _ = controller.rollbackErrorCopyButtonForTesting.accessibilityPerformPress()
        #expect(controller.inlineStatusTextForTesting == expectedCopied)
        controller.reload()
        #expect(controller.inlineStatusTextForTesting.isEmpty)
        #expect(controller.inlineStatusLabelForTesting.isHidden == true)
    }

    // MARK: - 12. BatchRenameWindowController

    @MainActor
    @Test("BatchRenameWindowController coalesces live preview edits and escalates duplicate collisions to high")
    func batchRenameAnnouncements() {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
        let entries = [
            FileEntry(url: dir.appendingPathComponent("report_1.txt"), isDirectory: false),
            FileEntry(url: dir.appendingPathComponent("report_2.txt"), isDirectory: false),
        ]
        let controller = BatchRenameWindowController(entries: entries)
        controller.announcementService = h.service
        defer { controller.window?.orderOut(nil) }

        // Initial preview on init does not announce
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Rapid edits coalesce into a single 250ms .low announcement
        controller.setFindReplaceForTesting(find: "report", replace: "doc")
        h.scheduler.advance(by: 0.10)
        controller.setFindReplaceForTesting(find: "report", replace: "summary")
        h.scheduler.advance(by: 0.15)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.12)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)

        // Duplicate target collision announces immediately at .high
        controller.setFindReplaceForTesting(find: "1", replace: "2")
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)

        // Close cancels pending announcement
        controller.setFindReplaceForTesting(find: "report", replace: "final")
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)
    }

    // MARK: - 13. AutoInboxRulesWindowController

    @MainActor
    @Test("AutoInboxRulesWindowController debounces AST preview at 300ms and escalates scan errors to high")
    func autoInboxAnnouncements() throws {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))
        let controller = AutoInboxRulesWindowController(engine: AutoInboxEngine(database: db), embedded: true)
        controller.announcementService = h.service

        // Rapid prompt edits coalesce at 300ms .low
        controller.setPromptTextForTesting("把 PDF 移动到文档")
        h.scheduler.advance(by: 0.15)
        controller.setPromptTextForTesting("把所有 PDF 发票移动到 ~/Documents/Invoices")
        h.scheduler.advance(by: 0.20)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.15)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)

        // Clean scan summary announces at .medium
        controller.applyScanSummaryForTesting(pending: 0, succeeded: 2, skipped: 1, errors: 0)
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)

        // Scan summary with errors announces immediately at .high
        controller.applyScanSummaryForTesting(pending: 0, succeeded: 1, skipped: 0, errors: 1)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .high)

        // Cancel clears pending announcement
        controller.setPromptTextForTesting("把截图移到废纸篓")
        controller.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
    }

    @MainActor
    @Test("AutoInboxRulesWindowController announces row mutations at medium priority and empty prompt error at high priority")
    func autoInboxMutationAndValidationAnnouncements() async throws {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-inbox-mutations-\(UUID().uuidString)", isDirectory: true)
        let watchDir = dir.appendingPathComponent("Watch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("a".utf8).write(to: watchDir.appendingPathComponent("invoice-1.pdf"))
        try Data("b".utf8).write(to: watchDir.appendingPathComponent("invoice-2.pdf"))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mutations.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let rule = WatchRuleCompiler.compile(
            prompt: "Archive PDF invoices in \(watchDir.path) by year to \(dir.path)/Finance/{YYYY}",
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)
        _ = await engine.evaluateRule(rule)

        let controller = AutoInboxRulesWindowController(engine: engine, embedded: true)
        controller.announcementService = h.service
        controller.confirmAutoExecution = { _ in true }

        // 1. Empty prompt submission announces immediately at .high priority
        controller.setPromptTextForTesting("")
        controller.triggerAddRuleForTesting()
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .high)

        // 2. skipSinglePending announces at .medium priority
        controller.skipPendingRowForTesting(0)
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)

        // 3. clearAllPending announces at .medium priority
        controller.clearAllPendingForTesting()
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .medium)

        // 4. toggleRuleRow announces at .medium priority
        controller.toggleRuleRowForTesting(0, enabled: false)
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 4)
        #expect(h.poster.posted[3].priority == .medium)

        // 5. applySwitchedRuleMode announces at .medium priority
        controller.switchRuleModeRowForTesting(0)
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 5)
        #expect(h.poster.posted[4].priority == .medium)

        // 6. deleteRuleRow announces at .medium priority
        controller.deleteRuleRowForTesting(0)
        h.scheduler.advance(by: 0.31)
        #expect(h.poster.posted.count == 6)
        #expect(h.poster.posted[5].priority == .medium)
    }

    // MARK: - 14. FileToolsSheets (FileHash, ConnectServer, SSHQuickConnect)

    @MainActor
    @Test("FileHashWindowController announces hash results, checksum match/mismatch, and ignores theme refresh")
    func fileHashAnnouncements() {
        let h = makeHarness()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sample.bin")
        let controller = FileHashWindowController(url: url)
        controller.announcementService = h.service
        defer { controller.window?.orderOut(nil) }

        let sample = FileHashResult(
            fileName: "sample.bin",
            byteCount: 128,
            md5: "d41d8cd98f00b204e9800998ecf8427e",
            sha1: "da39a3ee5e6b4b0d3255bfef95601890afd80709",
            sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            sha384: "38b060a751ac96384cd9327eb1b1e36a",
            sha512: "cf83e1357eefb8bdf1542850d66d8007",
            crc32: "00000000"
        )

        controller.applyHashResultForTesting(.success(sample))
        h.scheduler.advance(by: 0.26)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .medium)
        #expect(
            h.poster.posted[0].message
                == GotooL10n.format(
                    "fileTools.hash.completedSummaryFormat",
                    defaultValue: "Size: %@ · 6 algorithms completed",
                    FileSizeFormatter.formatCompact(128)
                )
        )

        // Matching checksum announces at .medium
        controller.setCompareText(sample.sha256)
        h.scheduler.advance(by: 0.26)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(
            h.poster.posted[1].message
                == GotooL10n.format("fileTools.hash.a11y.matchedFormat", defaultValue: "Checksum matches %@", "SHA-256")
        )

        // Mismatching checksum announces immediately at .high
        controller.setCompareText("deadbeef")
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .high)
        #expect(h.poster.posted[2].message == GotooL10n.text("fileTools.hash.a11y.mismatch", defaultValue: "Checksum mismatch"))

        // Theme refresh must never re-announce checksum comparison
        controller.applyTheme()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)

        // Hash failure announces immediately at .high
        controller.applyHashResultForTesting(.failure(FileOpError(message: "读取失败")))
        #expect(h.poster.posted.count == 4)
        #expect(h.poster.posted[3].priority == .high)
        #expect(
            h.poster.posted[3].message
                == GotooL10n.format("fileTools.hash.failedFormat", defaultValue: "Calculation failed: %@", "读取失败")
        )
    }

    @MainActor
    @Test("ConnectServer and SSHQuickConnect announce validation errors at high priority and local hints at low")
    func remoteConnectSheetsAnnouncements() {
        let h = makeHarness()

        let connectController = ConnectServerWindowController()
        connectController.announcementService = h.service
        defer { connectController.window?.orderOut(nil) }

        connectController.selectProtocol(.ssh)
        connectController.setHostInputForTesting("127.0.0.1")
        h.scheduler.advance(by: 0.26)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)

        connectController.setHostInputForTesting("")
        connectController.triggerConnectForTesting()
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)
        #expect(connectController.lastValidationError != nil)

        let sshController = SSHQuickConnectWindowController()
        sshController.announcementService = h.service
        defer { sshController.window?.orderOut(nil) }

        sshController.connectEmbedded()
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .high)
        #expect(sshController.lastValidationError != nil)
    }

    // MARK: - 15. CloudDriveWindowController

    @MainActor
    @Test("CloudDriveWindowController maps StatusTone to announcement priority and cancels on close")
    func cloudDriveAnnouncements() {
        let h = makeHarness()
        let controller = CloudDriveWindowController()
        controller.announcementService = h.service
        defer { controller.window?.orderOut(nil) }

        // Default init prompt is silent
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        controller.setStatusForTesting("正在刷新授权…", kind: .info)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)

        controller.setStatusForTesting("已连接 OneDrive", kind: .success)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)

        controller.setStatusForTesting("授权即将过期", kind: .warning)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .high)

        controller.setStatusForTesting("连接失败", kind: .error)
        #expect(h.poster.posted.count == 4)
        #expect(h.poster.posted[3].priority == .high)

        controller.setStatusForTesting("正在断开…", kind: .info)
        controller.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 4)
    }

    // MARK: - 16. FileBrowserView Quick Filter

    @MainActor
    @Test("FileBrowserView debounces quick filter counts at 250ms and stays silent when closed")
    func fileBrowserQuickFilterAnnouncements() {
        let h = makeHarness()
        let dir = FileManager.default.temporaryDirectory
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        browser.announcementService = h.service

        var pane = PaneState(currentURL: dir)
        pane.entries = [
            FileEntry(url: dir.appendingPathComponent("alpha.txt"), isDirectory: false),
            FileEntry(url: dir.appendingPathComponent("beta.txt"), isDirectory: false),
        ]
        browser.update(pane: pane)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Open quick filter and type rapidly -> coalesced into one 250ms .low announcement
        browser.openQuickFilter()
        browser.setQuickFilterQueryForTesting("a")
        h.scheduler.advance(by: 0.10)
        browser.setQuickFilterQueryForTesting("alpha")
        h.scheduler.advance(by: 0.15)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.12)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(
            h.poster.posted[0].message
                == GotooL10n.format("browser.quickFilter.filteredCountFormat", defaultValue: "Filtered %lld / %lld items", 1, 2)
        )

        // Zero-match query announces empty match hint
        browser.setQuickFilterQueryForTesting("zzz")
        h.scheduler.advance(by: 0.26)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .low)
        #expect(
            h.poster.posted[1].message
                == GotooL10n.format("browser.quickFilter.noMatchFormat", defaultValue: "No items matching “%@”", "zzz")
        )

        // Closing quick filter cancels pending announcement
        browser.setQuickFilterQueryForTesting("beta")
        browser.closeQuickFilter()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 2)
    }

    // MARK: - 17. BottomAIPanelView

    @MainActor
    @Test("BottomAIPanelView announces mode switches, expand/restore, collapse preview, and cancels on Esc")
    func bottomAIPanelAnnouncements() {
        let h = makeHarness()
        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        panel.announcementService = h.service

        panel.setMode(.timeline)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .medium)
        #expect(
            h.poster.posted[0].message
                == String(
                    format: GotooL10n.text("bottomAIPanel.announcedModeSwitched", defaultValue: "Switched to %@"),
                    BottomAIPanelMode.timeline.title
                )
        )

        panel.setExpandedState(true)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(h.poster.posted[1].message == GotooL10n.text("bottomAIPanel.announcedExpanded", defaultValue: "Bottom panel expanded"))

        // Non-announcing state sync stays silent
        panel.setExpandedState(false, announce: false)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 2)

        panel.setCollapsePreviewActive(true)
        h.scheduler.advance(by: 0.16)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .low)
        #expect(h.poster.posted[2].message == GotooL10n.text("bottomAIPanel.collapseHint", defaultValue: "Release to collapse panel"))

        panel.setMode(.dedupe)
        panel.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
    }

    // MARK: - 18. AIExecutionErrorSheetController

    @MainActor
    @Test("AIExecutionErrorSheetController announces summary on open, copy confirmation on copy, stays silent on init/applyTheme, and cancels on dismiss")
    func aiExecutionErrorSheetAnnouncements() {
        _ = NSApplication.shared
        let h = makeHarness()
        let op = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/locked.txt"),
            destinationURL: URL(fileURLWithPath: "/tmp/dest/locked.txt"),
            rationale: "归档文档",
            hasConflict: false,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理测试目录",
            summary: "移动 1 个文件",
            operations: [op]
        )
        let report = AIPlanExecutor.ExecutionReport(
            transactionID: UUID(),
            succeededCount: 3,
            skippedCount: 0,
            errors: ["Permission denied"],
            failedOperations: [
                AIPlanExecutor.FailedOperation(operation: op, fileName: "locked.txt", reason: "Permission denied")
            ]
        )

        let sheet = AIExecutionErrorSheetController(report: report, originalPlan: plan)
        sheet.announcementService = h.service
        defer { sheet.close() }

        // init and applyTheme must remain silent
        sheet.applyTheme()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Opening the sheet posts a .high priority summary immediately on .aiExecutionError
        sheet.showWindow(nil)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .high)
        #expect(h.poster.posted[0].message.contains("3"))
        #expect(h.poster.posted[0].message.contains("1"))

        // copyErrors posts a .medium priority copy confirmation on .aiExecutionError
        sheet.copyErrors()
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .medium)
        #expect(h.poster.posted[1].message == GotooL10n.text("prefs.status.copiedError", defaultValue: "Copied error message"))

        // Dismissing cancels pending .aiExecutionError announcements without affecting .ghostDiff
        h.clock.advance(by: 3.0)
        h.service.announce("ghost diff pending", priority: .medium, channel: .ghostDiff, element: nil)
        sheet.copyErrors()
        sheet.dismissSheet()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].message == "ghost diff pending")

        // Closing an open window directly also cancels pending .aiExecutionError announcements
        h.clock.advance(by: 3.0)
        sheet.showWindow(nil)
        h.clock.advance(by: 3.0)
        let countBeforeCloseTest = h.poster.posted.count
        sheet.copyErrors()
        sheet.window?.close()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == countBeforeCloseTest)
    }

    // MARK: - Remote Folder Size Announcements (WCAG 2.2 SC 4.1.3)

    @MainActor
    @Test("Shared remote folder size helper maps priorities, bypasses debounce on error, and honors low-priority preference")
    func remoteFolderSizeAnnouncementHelperMappingAndPreference() throws {
        #expect(AccessibilityAnnouncementService.remoteFolderSizePriority(for: .started) == .low)
        #expect(AccessibilityAnnouncementService.remoteFolderSizePriority(for: .cancelled) == .low)
        #expect(AccessibilityAnnouncementService.remoteFolderSizePriority(for: .completed(formattedSize: "4 KB", itemCount: 3)) == .medium)
        #expect(AccessibilityAnnouncementService.remoteFolderSizePriority(for: .failed(message: "Permission denied")) == .high)

        let h = makeHarness(lowPriorityEnabled: true)
        let target = NSTextField(labelWithString: "")

        // Start (.low, debounced on .fileTools)
        h.service.announceRemoteFolderSize(.started, element: target)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.30)
        let startedEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 1)
        #expect(startedEvent.priority == .low)
        #expect(startedEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .started))
        #expect((startedEvent.element as? NSTextField) === target)

        // Cancelled (.low, debounced on .fileTools)
        h.service.announceRemoteFolderSize(.cancelled, element: target)
        h.scheduler.advance(by: 0.30)
        let cancelledEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 2)
        #expect(cancelledEvent.priority == .low)
        #expect(cancelledEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .cancelled))

        // Completed with itemCount (.medium)
        h.service.announceRemoteFolderSize(.completed(formattedSize: "4 KB", itemCount: 3), element: target)
        h.scheduler.advance(by: 0.30)
        let completedWithItems = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 3)
        #expect(completedWithItems.priority == .medium)
        #expect(completedWithItems.message.contains("4 KB"))
        #expect(completedWithItems.message.contains("3"))

        // Completed without itemCount (.medium)
        h.service.announceRemoteFolderSize(.completed(formattedSize: "8 MB", itemCount: nil), element: target)
        h.scheduler.advance(by: 0.30)
        let completedNoItems = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 4)
        #expect(completedNoItems.priority == .medium)
        #expect(completedNoItems.message.contains("8 MB"))

        // Failure (.high) bypasses debounce immediately
        h.service.announceRemoteFolderSize(.started, element: target)
        h.service.announceRemoteFolderSize(.failed(message: "Connection timed out"), element: target)
        let failedEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 5)
        #expect(failedEvent.priority == .high)
        #expect(failedEvent.message == "Connection timed out")

        // When background low-priority announcements are disabled, start & cancel are silenced while completion & errors still post
        h.lowPriorityToggle.isEnabled = false
        h.clock.advance(by: 3.0)
        let countBeforeDisabled = h.poster.posted.count

        h.service.announceRemoteFolderSize(.started, element: target)
        h.service.announceRemoteFolderSize(.cancelled, element: target)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == countBeforeDisabled)

        h.service.announceRemoteFolderSize(.completed(formattedSize: "12 KB", itemCount: 2), element: target)
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == countBeforeDisabled + 1)
        #expect(try #require(h.poster.posted.last).priority == .medium)

        h.service.announceRemoteFolderSize(.failed(message: "Access denied"), element: target)
        #expect(h.poster.posted.count == countBeforeDisabled + 2)
        #expect(try #require(h.poster.posted.last).priority == .high)
    }

    @MainActor
    @Test("PreviewPanelView announces start, cancellation, completion, and error for remote folder size without moving focus")
    func previewPanelRemoteSizeAnnouncementsAllFourStates() async throws {
        _ = NSApplication.shared
        let h = makeHarness(lowPriorityEnabled: true)
        let folderURL = try #require(URL(string: "sftp://example.com/srv/releases"))
        let remoteFolder = FileEntry(
            url: folderURL,
            name: "releases",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true
        preview.announcementService = h.service
        preview.setEntries([remoteFolder])
        preview.layoutSubtreeIfNeeded()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 560),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = preview
        defer { window.orderOut(nil) }
        _ = window.makeFirstResponder(preview.calculateRemoteSizeButtonForTesting)

        // 1. Start + Cancel
        preview.onCalculateRemoteDirectorySize = { _ in
            try? await Task.sleep(for: .seconds(5))
            return .success(NetworkService.RemoteDirectorySizeResult(bytes: 1024, itemCount: 1))
        }
        preview.triggerCalculateRemoteSizeForTesting()
        h.scheduler.advance(by: 0.30)
        let startEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 1)
        #expect(startEvent.priority == .low)
        #expect(startEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .started))
        #expect((startEvent.element as? NSWindow) === window)

        preview.triggerCalculateRemoteSizeForTesting()
        h.scheduler.advance(by: 0.30)
        let cancelEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 2)
        #expect(cancelEvent.priority == .low)
        #expect(cancelEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .cancelled))
        #expect(window.firstResponder === preview.calculateRemoteSizeButtonForTesting)

        // 2. Start + Completion (with item count)
        h.clock.advance(by: 3.0)
        let expectedBytes: Int64 = 4096
        let expectedFormatted = FileSizeFormatter.formatSystem(expectedBytes)
        preview.onCalculateRemoteDirectorySize = { _ in
            .success(NetworkService.RemoteDirectorySizeResult(bytes: expectedBytes, itemCount: 3, usedShellDU: false))
        }
        preview.triggerCalculateRemoteSizeForTesting()
        await preview.waitForRemoteSizeTaskForTesting()
        h.scheduler.advance(by: 0.30)
        let completeEvent = try #require(h.poster.posted.last)
        #expect(completeEvent.priority == .medium)
        #expect(completeEvent.message.contains(expectedFormatted))
        #expect(completeEvent.message.contains("3"))
        #expect(window.firstResponder === preview.calculateRemoteSizeButtonForTesting)

        // 3. Failure bypasses debounce immediately at .high priority
        h.clock.advance(by: 3.0)
        preview.onCalculateRemoteDirectorySize = { _ in
            .failure(FileOpError(message: "Remote SFTP permission denied"))
        }
        preview.triggerCalculateRemoteSizeForTesting()
        await preview.waitForRemoteSizeTaskForTesting()
        let errorEvent = try #require(h.poster.posted.last)
        #expect(errorEvent.priority == .high)
        #expect(errorEvent.message == "Remote SFTP permission denied")
        #expect(window.firstResponder === preview.calculateRemoteSizeButtonForTesting)
    }

    @MainActor
    @Test("FileInfoWindowController announces all four remote folder size states and keeps statusHintLabel clean")
    func fileInfoRemoteSizeAnnouncementsAllFourStates() async throws {
        _ = NSApplication.shared
        let h = makeHarness(lowPriorityEnabled: true)
        let folderURL = try #require(URL(string: "sftp://example.com/srv/project"))
        let remoteFolder = FileEntry(
            url: folderURL,
            name: "project",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )

        // 1. Start + Cancel
        let slowContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .sftp,
            onCalculateSize: {
                try? await Task.sleep(for: .seconds(5))
                return .success(NetworkService.RemoteDirectorySizeResult(bytes: 2048, itemCount: 2))
            }
        )
        let ctrl = FileInfoWindowController(
            entry: remoteFolder,
            remoteSizeContext: slowContext,
            announcementService: h.service
        )
        defer { ctrl.close() }

        ctrl.triggerCalculateRemoteSizeForTesting()
        #expect(ctrl.statusHintTextForTesting.isEmpty)
        h.scheduler.advance(by: 0.30)
        let startEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 1)
        #expect(startEvent.priority == .low)
        #expect(startEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .started))

        ctrl.triggerCalculateRemoteSizeForTesting()
        #expect(ctrl.statusHintTextForTesting == GotooL10n.text("remoteSize.error.cancelled", defaultValue: "Remote folder size calculation was cancelled"))
        h.scheduler.advance(by: 0.30)
        let cancelEvent = try #require(h.poster.posted.last)
        #expect(h.poster.posted.count == 2)
        #expect(cancelEvent.priority == .low)
        #expect(cancelEvent.message == AccessibilityAnnouncementService.remoteFolderSizeMessage(for: .cancelled))

        // 2. Completion announces formatted size & item count at .medium while keeping statusHintLabel visually clear
        h.clock.advance(by: 3.0)
        let expectedBytes: Int64 = 6144
        let expectedFormatted = FileSizeFormatter.formatSystem(expectedBytes)
        let successContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .sftp,
            onCalculateSize: {
                .success(NetworkService.RemoteDirectorySizeResult(bytes: expectedBytes, itemCount: 5, usedShellDU: false))
            }
        )
        ctrl.updateSelection(entries: [remoteFolder], remoteSizeContext: successContext)
        ctrl.triggerCalculateRemoteSizeForTesting()
        await ctrl.waitForPendingOperationsForTesting()
        h.scheduler.advance(by: 0.30)
        #expect(ctrl.statusHintTextForTesting.isEmpty)
        let completeEvent = try #require(h.poster.posted.last)
        #expect(completeEvent.priority == .medium)
        #expect(completeEvent.message.contains(expectedFormatted))
        #expect(completeEvent.message.contains("5"))

        // 3. Failure announces immediately at .high priority and displays error in statusHintLabel
        h.clock.advance(by: 3.0)
        let errorContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .ftp,
            onCalculateSize: {
                .failure(FileOpError(message: "FTP directory listing failed"))
            }
        )
        ctrl.updateSelection(entries: [remoteFolder], remoteSizeContext: errorContext)
        ctrl.triggerCalculateRemoteSizeForTesting()
        await ctrl.waitForPendingOperationsForTesting()
        let errorEvent = try #require(h.poster.posted.last)
        #expect(errorEvent.priority == .high)
        #expect(errorEvent.message == "FTP directory listing failed")
        #expect(ctrl.statusHintTextForTesting == "FTP directory listing failed")
    }

    // MARK: - 19. CompressOptionsWindowController

    @MainActor
    @Test("CompressOptionsWindowController validates inline, focuses invalid fields, and announces 7zz re-check outcomes")
    func compressOptionsValidationAndAnnouncements() throws {
        let h = makeHarness()

        final class AvailabilityBox: @unchecked Sendable {
            var available = false
        }
        let availability = AvailabilityBox()

        let wc = CompressOptionsWindowController(
            defaultName: "Archive",
            sevenZZAvailabilityProvider: { availability.available }
        )
        wc.announcementService = h.service
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }
        let win = try #require(wc.window)

        var confirmedCount = 0
        wc.onConfirmOptions = { _, _, _, _ in
            confirmedCount += 1
        }

        // Init and theme updates stay silent
        wc.applyTheme()
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.isEmpty)

        // Switching to 7Z when 7zz is missing shows hint and announces at .high priority
        wc.selectFormatForTesting(.sevenZ)
        #expect(!wc.sevenZZHintLabel.isHidden)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .high)
        #expect(h.poster.posted[0].message.contains("brew install sevenzip"))

        // Re-check while 7zz is still unavailable updates visible status text and posts .high announcement
        h.clock.advance(by: 3.0)
        wc.triggerRecheckSevenZZForTesting()
        let expectedStillMissing = GotooL10n.text(
            "fileTools.compress.sevenZZStillMissingStatus",
            defaultValue: "7zz was not found. Install via Homebrew: brew install sevenzip"
        )
        #expect(wc.sevenZZHintLabel.stringValue == expectedStillMissing)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].priority == .high)
        #expect(h.poster.posted[1].message == expectedStillMissing)

        // Re-check once 7zz becomes available announces availability at .medium priority
        h.clock.advance(by: 3.0)
        availability.available = true
        wc.triggerRecheckSevenZZForTesting()
        h.scheduler.advance(by: 0.25)
        let expectedAvailable = GotooL10n.text(
            "fileTools.compress.sevenZZAvailableStatus",
            defaultValue: "7zz is now available."
        )
        #expect(wc.sevenZZHintLabel.isHidden)
        #expect(h.poster.posted.count == 3)
        #expect(h.poster.posted[2].priority == .medium)
        #expect(h.poster.posted[2].message == expectedAvailable)

        // Submitting with encryption enabled and empty password shows inline error, focuses passwordField, and announces at .high
        h.clock.advance(by: 3.0)
        wc.selectEncryptionForTesting(.aes256)
        wc.triggerConfirmForTesting()
        #expect(confirmedCount == 0)
        #expect(wc.lastValidationError != nil)
        #expect(!wc.validationErrorLabel.isHidden)
        #expect(wc.passwordField.showsValidationError)
        #expect(h.poster.posted.count == 4)
        #expect(h.poster.posted[3].priority == .high)
        #expect(
            win.firstResponder === wc.passwordField.textField
                || win.firstResponder === wc.passwordField.textField.currentEditor()
        )

        // Entering a password clears the password validation error
        wc.passwordField.stringValue = "secret-pass"
        wc.passwordField.onTextChanged?("secret-pass")
        #expect(wc.lastValidationError == nil)
        #expect(wc.validationErrorLabel.isHidden)
        #expect(!wc.passwordField.showsValidationError)

        // Submitting with Custom split volume and empty, non-numeric, < 1, or > 1_048_576 shows range guidance and focuses customSplitField
        wc.selectSplitPresetForTesting(.custom)
        for invalidValue in ["", "abc", "0", "1048577"] {
            h.clock.advance(by: 3.0)
            let countBefore = h.poster.posted.count
            wc.customSplitField.stringValue = invalidValue
            wc.customSplitField.onTextChanged?(invalidValue)
            wc.triggerConfirmForTesting()
            #expect(confirmedCount == 0)
            #expect(!wc.validationErrorLabel.isHidden)
            #expect(wc.validationErrorLabel.stringValue.contains("1,048,576"))
            #expect(wc.lastValidationError == wc.validationErrorLabel.stringValue)
            #expect(wc.customSplitField.showsValidationError)
            #expect(h.poster.posted.count == countBefore + 1)
            #expect(h.poster.posted.last?.priority == .high)
            #expect(
                win.firstResponder === wc.customSplitField.textField
                    || win.firstResponder === wc.customSplitField.textField.currentEditor()
            )
        }

        // Cancelling discards pending debounced .fileTools announcements
        h.clock.advance(by: 3.0)
        let countBeforeCancel = h.poster.posted.count
        wc.triggerRecheckSevenZZForTesting()
        wc.cancelOperation(nil)
        h.scheduler.advance(by: 0.50)
        #expect(h.poster.posted.count == countBeforeCancel)
    }
}
