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
        #expect(labels.summary == "目录项目统计")
        #expect(labels.message == "状态消息")
        #expect(labels.freeSpace == "磁盘可用空间")
        #expect(labels.taskProgress == "后台任务进度")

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
        #expect(h.poster.posted[2].message == "所有后台任务已完成")
        #expect(h.poster.posted[2].priority == .medium)
    }

    // MARK: - 4. FolderBriefBarView

    @MainActor
    @Test("FolderBriefBarView announces changed non-empty briefs at low priority with duplicate count")
    func folderBriefAnnouncements() {
        let h = makeHarness()
        let view = FolderBriefBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 30))
        view.announcementService = h.service
        let dir = URL(fileURLWithPath: "/tmp/docs")

        // Nil and empty briefs do not announce
        view.update(brief: nil)
        view.update(
            brief: FolderBrief(
                directoryURL: dir,
                summaryText: "   ",
                totalCount: 0,
                recentCount: 0,
                visualDuplicateHintCount: 0,
                topCategories: []
            ))
        h.scheduler.advance(by: 1.0)
        #expect(h.poster.posted.isEmpty)

        // Non-empty brief with duplicates appends duplicate hint count
        let briefWithDupes = FolderBrief(
            directoryURL: dir,
            summaryText: "共 24 项，以图片为主",
            totalCount: 24,
            recentCount: 5,
            visualDuplicateHintCount: 3,
            topCategories: [(label: "图片", count: 18)]
        )
        view.update(brief: briefWithDupes)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(h.poster.posted[0].message == "共 24 项，以图片为主，发现 3 组重复项")

        // Repeating identical brief does not re-announce
        h.clock.advance(by: 5.0)
        view.update(brief: briefWithDupes)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 1)
    }

    // MARK: - 5. CommandPaletteView

    @MainActor
    @Test("CommandPaletteView debounces filter counts, announces semantic additions, and cancels on dismiss")
    func commandPaletteAnnouncements() {
        _ = NSApplication.shared
        let h = makeHarness()
        let palette = CommandPaletteView()
        palette.announcementService = h.service

        // Closed palette must not announce
        palette.applyFilter(query: "新建")
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.isEmpty)

        // Open palette and rapid typing coalesces to a single 250ms debounced announcement
        palette.open(relativeTo: nil, activeEntries: [])
        #expect(h.poster.posted.isEmpty)

        palette.applyFilter(query: "新")
        palette.applyFilter(query: "新建文件夹")
        h.scheduler.advance(by: 0.20)
        #expect(h.poster.posted.isEmpty)
        h.scheduler.advance(by: 0.10)
        #expect(h.poster.posted.count == 1)
        #expect(h.poster.posted[0].priority == .low)
        #expect(h.poster.posted[0].message.contains("匹配结果"))

        // Empty state announcement
        palette.applyFilter(query: "zzzz-no-match-99999")
        h.scheduler.advance(by: 0.30)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "未找到匹配的结果")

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
        #expect(h.poster.posted[2].message.contains("1 个匹配结果"))

        // Pending timer is cancelled on dismiss
        palette.applyFilter(query: "新建")
        palette.dismiss()
        h.scheduler.advance(by: 0.5)
        #expect(h.poster.posted.count == 3)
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
        #expect(h.poster.posted[0].priority == .medium)
        #expect(h.poster.posted[0].message == "已选 1 / 2 项，1 项冲突")

        // Row toggle announces updated approval count
        controller.toggleOperation(at: 1)
        h.scheduler.advance(by: 0.25)
        #expect(h.poster.posted.count == 2)
        #expect(h.poster.posted[1].message == "已选 2 / 2 项，1 项冲突")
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
}
