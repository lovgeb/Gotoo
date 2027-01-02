import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Stash Automation & Smart Classification Tests", .serialized)
struct StashAutomationTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-stash-auto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    @Test("UserSettings encodes and decodes stash auto-hide, expiry, and smart classify scope")
    func userSettingsStashLifecycleRoundTrip() throws {
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.stashAutoHideSeconds == 5)
        #expect(legacyDecoded.stashAutoExpireMinutes == 30)
        #expect(legacyDecoded.stashSmartClassifyScope == .systemFolders)

        var custom = UserSettings()
        custom.stashAutoHideSeconds = 10
        custom.stashAutoExpireMinutes = 60
        custom.stashSmartClassifyScope = .activeFolder
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: data)
        #expect(decoded.stashAutoHideSeconds == 10)
        #expect(decoded.stashAutoExpireMinutes == 60)
        #expect(decoded.stashSmartClassifyScope == .activeFolder)
    }

    @MainActor
    @Test("StashShelfView 5s countdown pauses on hover, resumes on exit, triggers auto-hide, and cancels on user action")
    func stashShelfCountdownLifecycle() {
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        shelf.layoutSubtreeIfNeeded()

        var autoHideCount = 0
        var userInteractionCount = 0
        shelf.onAutoHideTriggered = { autoHideCount += 1 }
        shelf.onUserInteraction = { userInteractionCount += 1 }

        // 1. 启动 5 秒倒计时
        shelf.startAutoHideCountdown(seconds: 5.0)
        guard case .running(let rem1, let tot1) = shelf.countdownState else {
            Issue.record("Expected running countdown state")
            return
        }
        #expect(rem1 == 5.0)
        #expect(tot1 == 5.0)
        #expect(shelf.countdownBadgeViewForTesting.isHidden == false)

        // 2. 推进 2 秒后鼠标移入暂存架 -> 暂停在 3 秒
        shelf.advanceCountdownForTesting(by: 2.0)
        shelf.handleHoverChangedForTesting(isHovered: true)
        guard case .paused(let remPaused, _) = shelf.countdownState else {
            Issue.record("Expected paused countdown state on hover")
            return
        }
        #expect(abs(remPaused - 3.0) < 0.01)

        // 悬停期间即使推进时间也不应减少或触发隐藏
        shelf.advanceCountdownForTesting(by: 5.0)
        #expect(autoHideCount == 0)
        guard case .paused(let remStillPaused, _) = shelf.countdownState else {
            Issue.record("Expected countdown to remain paused while hovered")
            return
        }
        #expect(abs(remStillPaused - 3.0) < 0.01)

        // 3. 鼠标移出 -> 恢复倒计时；归零后触发自动隐藏且倒计时回到 inactive
        shelf.handleHoverChangedForTesting(isHovered: false)
        guard case .running(let remResumed, _) = shelf.countdownState else {
            Issue.record("Expected countdown to resume on mouse exit")
            return
        }
        #expect(abs(remResumed - 3.0) < 0.01)

        shelf.advanceCountdownForTesting(by: 3.1)
        #expect(autoHideCount == 1)
        #expect(shelf.countdownState == .inactive)
        #expect(shelf.countdownBadgeViewForTesting.isHidden == true)

        // 4. 任意用户操作后计数立即消失
        shelf.startAutoHideCountdown(seconds: 5.0)
        #expect(shelf.countdownState != .inactive)
        shelf.triggerSmartClassifyForTesting()
        #expect(shelf.countdownState == .inactive)
        #expect(shelf.countdownBadgeViewForTesting.isHidden == true)
        #expect(userInteractionCount == 1)
        #expect(autoHideCount == 1)
    }

    @MainActor
    @Test("StashShelfView renders stacked thumbnail summary as single filename or latest + 等")
    func stashShelfStackSummaryDisplay() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let f1 = dir.appendingPathComponent("alpha.txt")
        let f2 = dir.appendingPathComponent("beta.pdf")
        let f3 = dir.appendingPathComponent("design_final.png")
        for f in [f1, f2, f3] {
            try Data("x".utf8).write(to: f)
        }

        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        let now = Date()

        // 单条显示精确文件名
        let item1 = StashItem(entry: FileService.makeEntry(for: f1), addedAt: now, lastInteractedAt: now, origin: .autoDetected)
        shelf.setItems([item1])
        shelf.layoutSubtreeIfNeeded()
        #expect(shelf.stackSummaryTitleForTesting == "alpha.txt")
        #expect(shelf.stackSummaryViewForTesting.isHidden == false)

        // 多条显示「最新文件名 等」，最新一项排在最前
        let item2 = StashItem(
            entry: FileService.makeEntry(for: f2), addedAt: now.addingTimeInterval(1), lastInteractedAt: now.addingTimeInterval(1), origin: .autoDetected)
        let item3 = StashItem(
            entry: FileService.makeEntry(for: f3), addedAt: now.addingTimeInterval(2), lastInteractedAt: now.addingTimeInterval(2), origin: .autoDetected)
        shelf.setItems([item3, item2, item1])
        shelf.layoutSubtreeIfNeeded()
        #expect(
            shelf.stackSummaryTitleForTesting
                == GotooL10n.format("stash.stack.summaryMultiple", defaultValue: "%@ and more", "design_final.png")
        )
    }

    @MainActor
    @Test("AppState prunes stash items after 30 minutes of inactivity, extends on interaction, and cleans deleted files")
    func appStateStashThirtyMinuteExpiryAndInteractionRefresh() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let fileA = dir.appendingPathComponent("old.txt")
        let fileB = dir.appendingPathComponent("active.txt")
        let fileC = dir.appendingPathComponent("ghost.txt")
        for f in [fileA, fileB, fileC] {
            try Data("data".utf8).write(to: f)
        }

        let state = AppState.shared
        let origSettings = state.settings
        let origItems = state.stashItems
        defer {
            state.clearStash()
            if !origItems.isEmpty {
                state.addToStash(origItems.map(\.entry), silent: true)
            }
            state.updateSettings { $0 = origSettings }
        }

        state.clearStash()
        state.updateSettings { $0.stashAutoExpireMinutes = 30 }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        state.addToStash([FileService.makeEntry(for: fileA)], origin: .autoDetected, silent: true, now: t0)
        state.addToStash([FileService.makeEntry(for: fileB)], origin: .manual, silent: true, now: t0)
        state.addToStash([FileService.makeEntry(for: fileC)], origin: .autoDetected, silent: true, now: t0)

        // 最新加入的排在最前
        #expect(state.stashItems.first?.entry.name == "ghost.txt")

        // 29 分 59 秒时不移出任何有效条目；先验证磁盘删除 fileC 会被清理
        try FileManager.default.removeItem(at: fileC)
        let ghostRemoved = state.pruneExpiredStashItems(now: t0.addingTimeInterval(29 * 60 + 59))
        #expect(ghostRemoved == 1)
        #expect(state.stashItems.count == 2)

        // 刷新交互后仅剩 fileB/fileA？如果单独测交互延寿：先移出超过 30 分钟的 fileA
        // 对 fileA 不刷新，对 fileB 重新加入刷新交互时间
        state.addToStash([FileService.makeEntry(for: fileB)], origin: .manual, silent: true, now: t0.addingTimeInterval(20 * 60))

        // 在 t0 + 30m01s：fileA 已达 30m01s 应移出，fileB 仅过 10m01s 应保留
        let expiredRemoved = state.pruneExpiredStashItems(now: t0.addingTimeInterval(30 * 60 + 1))
        #expect(expiredRemoved == 1)
        #expect(state.stashItems.map(\.entry.name) == ["active.txt"])

        // 触摸交互后再次延寿 30 分钟
        state.touchStashInteraction(now: t0.addingTimeInterval(45 * 60))
        let keptAt55m = state.pruneExpiredStashItems(now: t0.addingTimeInterval(55 * 60))
        #expect(keptAt55m == 0)
        #expect(state.stashItems.count == 1)

        // 关闭自动移出（0 分钟）时不按时间清理
        state.updateSettings { $0.stashAutoExpireMinutes = 0 }
        let disabledRemoved = state.pruneExpiredStashItems(now: t0.addingTimeInterval(500 * 60))
        #expect(disabledRemoved == 0)
        #expect(state.stashItems.count == 1)
    }

    @MainActor
    @Test("StashSmartClassifierService recommends category/OCR/bookmark/installer paths and executes rollbackable move")
    func stashSmartClassifierAndTransactionExecution() throws {
        let root = try makeTempDir()
        defer { cleanup(root) }

        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let inboxDir = root.appendingPathComponent("Incoming", isDirectory: true)
        let activeDir = root.appendingPathComponent("Workspace", isDirectory: true)
        let bookmarkDesign = root.appendingPathComponent("MyDesignAssets", isDirectory: true)
        for d in [fakeHome, inboxDir, activeDir, bookmarkDesign] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let invoicePDF = inboxDir.appendingPathComponent("acme_doc.pdf")
        let shotPNG = inboxDir.appendingPathComponent("Screenshot 2026-12-11.png")
        let figFile = inboxDir.appendingPathComponent("landing.fig")
        let movieMP4 = inboxDir.appendingPathComponent("demo.mp4")
        let zipFile = inboxDir.appendingPathComponent("bundle.zip")
        let dmgFile = inboxDir.appendingPathComponent("Installer.dmg")
        for f in [invoicePDF, shotPNG, figFile, movieMP4, zipFile, dmgFile] {
            try Data("sample".utf8).write(to: f)
        }

        let entries = [invoicePDF, shotPNG, figFile, movieMP4, zipFile, dmgFile].map {
            FileService.makeEntry(for: $0)
        }

        let env = StashClassifierEnvironment(
            homeDirectory: fakeHome,
            pathExists: { FileManager.default.fileExists(atPath: $0) },
            referenceDate: Date(timeIntervalSince1970: 1_780_000_000)  // 2026
        )
        let classifier = StashSmartClassifierService(environment: env)
        let bookmarks = [SavedBookmark(title: "设计素材库", path: bookmarkDesign.path)]
        let ocrMap = [invoicePDF.standardizedFileURL.path: "Tax Invoice #2026-088 Total $199"]

        let sysSuggestions = classifier.suggestDestinations(
            for: entries,
            scope: .systemFolders,
            activeDirectory: activeDir,
            bookmarks: bookmarks,
            ocrSnippetsByPath: ocrMap
        )
        let byName = Dictionary(uniqueKeysWithValues: sysSuggestions.map { ($0.entry.name, $0) })

        #expect(byName["acme_doc.pdf"]?.effectiveDestinationDirectory.path == fakeHome.appendingPathComponent("Documents/财务/2026").standardizedFileURL.path)
        #expect(
            byName["Screenshot 2026-12-11.png"]?.effectiveDestinationDirectory.path == fakeHome.appendingPathComponent("Pictures/截图").standardizedFileURL.path)
        #expect(byName["landing.fig"]?.effectiveDestinationDirectory.path == bookmarkDesign.standardizedFileURL.path)
        #expect(byName["demo.mp4"]?.effectiveDestinationDirectory.path == fakeHome.appendingPathComponent("Movies").standardizedFileURL.path)
        #expect(byName["bundle.zip"]?.effectiveDestinationDirectory.path == fakeHome.appendingPathComponent("Documents/归档").standardizedFileURL.path)
        #expect(byName["Installer.dmg"]?.isInstallAction == true)

        // 切换为「当前目录子文件夹」策略
        let activeSuggestions = classifier.suggestDestinations(
            for: [FileService.makeEntry(for: movieMP4)],
            scope: .activeFolder,
            activeDirectory: activeDir,
            bookmarks: bookmarks
        )
        #expect(activeSuggestions.first?.effectiveDestinationDirectory.path == activeDir.appendingPathComponent("影片").standardizedFileURL.path)

        // 验证构建 AIActionPlan + AIPlanExecutor 执行移动 + TransactionJournal 撤回
        let dbURL = root.appendingPathComponent("test-journal.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let journal = TransactionJournal(database: db)
        let moveSuggestions = sysSuggestions.filter { !$0.isInstallAction }
        let plan = classifier.buildActionPlan(from: moveSuggestions)
        let validated = PrivacyGuard.validatePlan(plan)
        let report = AIPlanExecutor.execute(plan: validated, journal: journal, settings: AISettings())
        #expect(report.errors.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent("Documents/财务/2026/acme_doc.pdf").path))
        #expect(FileManager.default.fileExists(atPath: bookmarkDesign.appendingPathComponent("landing.fig").path))
        #expect(!FileManager.default.fileExists(atPath: invoicePDF.path))

        // 事务回滚恢复原位
        let txID = try #require(report.transactionID)
        _ = journal.rollback(transactionID: txID)
        #expect(FileManager.default.fileExists(atPath: invoicePDF.path))
        #expect(FileManager.default.fileExists(atPath: figFile.path))
    }

    @MainActor
    @Test("MainWindowController auto-stash starts 5s countdown, hides shelf on expiry while keeping items, and cancels on interaction")
    func mainWindowAutoStashCountdownIntegration() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let downloaded = dir.appendingPathComponent("Spec.pdf")
        try Data("pdf".utf8).write(to: downloaded)

        let state = AppState.shared
        let origSettings = state.settings
        let origItems = state.stashItems
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        state.clearStash()
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
            $0.autoStashNewItems = true
            $0.autoInstallAppPackages = false
            $0.stashAutoHideSeconds = 5
            $0.stashAutoExpireMinutes = 30
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.autoStashService.stop()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.clearStash()
            if !origItems.isEmpty {
                state.addToStash(origItems.map(\.entry), silent: true)
            }
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        #expect(controller.stashShelf.isHidden == true)

        // 模拟自动收入回调到达
        controller.syncAutoStashService(forceStartInTests: true)
        controller.autoStashService.onNewEntriesReady?([FileService.makeEntry(for: downloaded)])

        #expect(controller.stashShelf.isHidden == false)
        #expect(state.stashItems.count == 1)
        #expect(controller.stashShelf.countdownState != .inactive)

        // 5 秒未移入鼠标 -> 暂存架隐藏，但条目依然保留在暂存架中（30 分钟有效）
        controller.stashShelf.advanceCountdownForTesting(by: 5.1)
        #expect(controller.stashShelf.isHidden == true)
        #expect(state.stashItems.count == 1)

        // 手动打开暂存架 -> 无倒计时
        controller.toggleStashShelf()
        #expect(controller.stashShelf.isHidden == false)
        #expect(controller.stashShelf.countdownState == .inactive)
    }

    @Test("StashHoverPanelPlacement chooses above near bottom, flips below near top, and clamps bounds")
    func stashHoverPlacementSmartAboveAndBelow() {
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)

        // 1. 底部栏锚点 -> 向上弹出且右对齐贴屏幕内边距
        let bottomAnchor = NSRect(x: 1180, y: 36, width: 80, height: 24)
        let above = StashHoverPanelPlacement.compute(
            contentSize: NSSize(width: 268, height: 220),
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen,
            horizontalAlignment: .trailing
        )
        #expect(above.direction == .above)
        #expect(above.frame.minY == bottomAnchor.maxY + 6)
        #expect(above.frame.maxX <= screen.maxX - 8)
        #expect(above.frame.height == 220)

        // 2. 顶部靠近屏幕上边缘且上方空间不足 -> 自动向下翻转弹出
        let topAnchor = NSRect(x: 420, y: 740, width: 80, height: 24)
        let below = StashHoverPanelPlacement.compute(
            contentSize: NSSize(width: 268, height: 220),
            anchorScreenRect: topAnchor,
            visibleScreenFrame: screen,
            horizontalAlignment: .center
        )
        #expect(below.direction == .below)
        #expect(below.frame.maxY == topAnchor.minY - 6)
        #expect(below.frame.height == 220)

        // 3. 极窄屏幕高度受限 -> 按可用高度收敛而不越界
        let tightScreen = NSRect(x: 0, y: 0, width: 320, height: 260)
        let midAnchor = NSRect(x: 10, y: 20, width: 60, height: 24)
        let clamped = StashHoverPanelPlacement.compute(
            contentSize: NSSize(width: 412, height: 320),
            anchorScreenRect: midAnchor,
            visibleScreenFrame: tightScreen,
            horizontalAlignment: .leading
        )
        #expect(clamped.direction == .above)
        #expect(clamped.frame.width <= tightScreen.width - 16)
        #expect(clamped.frame.maxY <= tightScreen.maxY - 8)
        #expect(clamped.frame.minX >= tightScreen.minX + 8)
    }

    @MainActor
    @Test("StashShelfView consolidates to 3 buttons, groups all actions into hover menus, and syncs live shortcuts")
    func stashShelfConsolidatedButtonsAndGroupedMenus() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        let sample = dir.appendingPathComponent("note.md")
        try Data("hi".utf8).write(to: sample)

        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }
        state.setShortcut(KeyBinding(key: "v", modifiers: [.command, .option]), for: .moveHere)
        state.setShortcut(KeyBinding(key: "r", modifiers: [.command, .option]), for: .batchRename)
        state.setShortcut(KeyBinding(key: "h", modifiers: [.command, .option]), for: .calcHash)

        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        shelf.layoutSubtreeIfNeeded()
        let smartClassifyTitle = GotooL10n.text("stash.shelf.smartClassify", defaultValue: "Smart Classify")
        let putHereTitle = GotooL10n.text("stash.shelf.putHere", defaultValue: "Put Here")
        let moreTitle = GotooL10n.text("stash.shelf.more", defaultValue: "More")
        #expect(shelf.visibleActionButtonTitlesForTesting == [smartClassifyTitle, putHereTitle, moreTitle])

        // 窄屏宽度（460pt）下仍全部保留 3 个触发器，仅将「更多」收敛为紧凑图标
        shelf.frame = NSRect(x: 0, y: 0, width: 460, height: 56)
        shelf.layoutSubtreeIfNeeded()
        #expect(shelf.visibleActionButtonTitlesForTesting.count == 3)
        #expect(shelf.visibleActionButtonTitlesForTesting == [smartClassifyTitle, putHereTitle, ""])

        // 恢复宽屏检查空态与有文件态菜单项
        shelf.frame = NSRect(x: 0, y: 0, width: 920, height: 56)
        shelf.layoutSubtreeIfNeeded()

        shelf.setAutoStashEnabled(false)
        #expect(shelf.autoStashIndicatorViewForTesting.isHidden == true)

        let emptyMore = shelf.moreMenuItemsForTesting
        #expect(emptyMore.first(where: { $0.id == "stash.pasteClipboard" })?.isEnabled == true)
        #expect(emptyMore.first(where: { $0.id == "stash.autoStash" })?.isEnabled == true)
        #expect(
            emptyMore.first(where: { $0.id == "stash.autoStash" })?.badgeText
                == GotooL10n.text("stash.a11y.autoStashIndicator.disabled", defaultValue: "Off")
        )
        #expect(emptyMore.first(where: { $0.id == "stash.preferences" })?.isEnabled == true)
        #expect(emptyMore.first(where: { $0.id == "stash.clear" })?.isEnabled == false)
        #expect(emptyMore.first(where: { $0.id == "stash.batchRename" })?.isEnabled == false)

        shelf.setAutoStashEnabled(true)
        shelf.layoutSubtreeIfNeeded()
        #expect(shelf.autoStashIndicatorViewForTesting.isHidden == false)
        #expect(
            shelf.moreMenuItemsForTesting.first(where: { $0.id == "stash.autoStash" })?.badgeText
                == GotooL10n.text("stash.a11y.autoStashIndicator.enabled", defaultValue: "On")
        )

        // 加入文件后检查「放入此处」和「更多」分组与动态快捷键
        shelf.setEntries([FileService.makeEntry(for: sample)])
        let putItems = shelf.putHereMenuItemsForTesting
        #expect(putItems.map(\.id) == ["stash.moveHere", "stash.copyHere", "stash.compress"])
        #expect(putItems.allSatisfy { $0.isEnabled })
        #expect(putItems.first(where: { $0.id == "stash.moveHere" })?.shortcut == state.binding(for: .moveHere).displayString)

        let filledMore = shelf.moreMenuItemsForTesting
        #expect(filledMore.first(where: { $0.id == "stash.batchRename" })?.isEnabled == true)
        #expect(filledMore.first(where: { $0.id == "stash.batchRename" })?.shortcut == state.binding(for: .batchRename).displayString)
        #expect(filledMore.first(where: { $0.id == "stash.calcHash" })?.shortcut == state.binding(for: .calcHash).displayString)
        #expect(filledMore.first(where: { $0.id == "stash.clear" })?.isDestructive == true)
        #expect(filledMore.first(where: { $0.id == "stash.clear" })?.isEnabled == true)
    }

    @MainActor
    @Test("StashShelfView hover list pauses countdown across shelf exit, switches triggers cleanly, and resumes on dismiss")
    func stashShelfHoverListKeepsCountdownPausedAndSwitchesTriggers() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        let sample = dir.appendingPathComponent("hover-sample.pdf")
        try Data("pdf".utf8).write(to: sample)

        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        shelf.setEntries([FileService.makeEntry(for: sample)])
        shelf.layoutSubtreeIfNeeded()
        defer { shelf.dismissAllHoverPanels() }

        var autoHideCount = 0
        shelf.onAutoHideTriggered = { autoHideCount += 1 }
        shelf.startAutoHideCountdown(seconds: 5.0)
        shelf.advanceCountdownForTesting(by: 1.5)

        // 鼠标悬停文件摘要区 -> 立即弹出列表，并暂停 5 秒倒计时
        shelf.simulateHoverTriggerForTesting(.files, hovered: true, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .files)
        #expect(shelf.hoverCoordinator.isPanelVisible == true)
        guard case .paused = shelf.countdownState else {
            Issue.record("Expected countdown paused while hover files list is open")
            return
        }

        // 模拟鼠标离开暂存架条进入悬浮面板 -> 倒计时保持暂停不触发隐藏
        shelf.handleHoverChangedForTesting(isHovered: false)
        shelf.advanceCountdownForTesting(by: 6.0)
        #expect(autoHideCount == 0)
        guard case .paused = shelf.countdownState else {
            Issue.record("Expected countdown to remain paused while floating hover panel is open")
            return
        }

        // 滑切换到「放入此处」和「更多」 -> 始终仅存在单个激活面板
        shelf.simulateHoverTriggerForTesting(.putHere, hovered: true, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .putHere)
        shelf.simulateHoverTriggerForTesting(.more, hovered: true, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .more)

        // 关闭悬浮面板后恢复倒计时
        shelf.dismissAllHoverPanels()
        #expect(shelf.hoverCoordinator.isPanelVisible == false)
        guard case .running = shelf.countdownState else {
            Issue.record("Expected countdown to resume once hover panel closes while pointer outside shelf")
            return
        }

        // 钉住「智能归类」时，鼠标路过「更多」不会意外覆盖当前正在编辑的归类面板
        shelf.onRequestSmartClassifyHover = { _, _, _ in }
        shelf.simulateHoverTriggerForTesting(.smartClassify, hovered: true, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .smartClassify)
        shelf.hoverCoordinator.pinActivePanel()
        shelf.simulateHoverTriggerForTesting(.more, hovered: true, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .smartClassify)
    }

    @MainActor
    @Test("MainWindowController single-item stash move removes only the transferred item while copy retains all items")
    func mainWindowSingleItemTransferRemovesOnlyMovedItem() throws {
        let srcDir = try makeTempDir()
        let dstDir = try makeTempDir()
        defer {
            cleanup(srcDir)
            cleanup(dstDir)
        }

        let fileA = srcDir.appendingPathComponent("keep_me.txt")
        let fileB = srcDir.appendingPathComponent("move_me.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let state = AppState.shared
        let origSettings = state.settings
        let origItems = state.stashItems
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        state.clearStash()
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.autoStashService.stop()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.clearStash()
            if !origItems.isEmpty {
                state.addToStash(origItems.map(\.entry), silent: true)
            }
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        controller.navigate(to: dstDir)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)
        state.addToStash([entryA, entryB], silent: true)
        #expect(state.stashItems.count == 2)

        // 单条复制：暂存架保留全部 2 项
        controller.transferStashEntries([entryB], isMove: false)
        #expect(state.stashItems.count == 2)

        // 单条移动：仅移除被移动项 entryB，保留 entryA
        controller.transferStashEntries([entryB], isMove: true)
        #expect(state.stashItems.map(\.id) == [entryA.id])
    }

    @MainActor
    @Test("Manual stash open via click or shortcut never triggers auto-hide on empty sweep, expiry, or later auto-detect")
    func mainWindowManualOpenNeverAutoHides() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let trackedFile = dir.appendingPathComponent("ManualStay.pdf")
        try Data("pdf".utf8).write(to: trackedFile)

        let state = AppState.shared
        let origSettings = state.settings
        let origItems = state.stashItems
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        state.clearStash()
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
            $0.autoStashNewItems = true
            $0.autoInstallAppPackages = false
            $0.stashAutoHideSeconds = 5
            $0.stashAutoExpireMinutes = 30
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.autoStashService.stop()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.clearStash()
            if !origItems.isEmpty {
                state.addToStash(origItems.map(\.entry), silent: true)
            }
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        #expect(controller.stashShelf.isHidden == true)

        // 1. 用户通过点击或快捷键手动调出暂存架（空状态）-> 不开启倒计时，定时空清理也不会隐藏
        controller.toggleStashShelf()
        #expect(controller.stashShelf.isHidden == false)
        #expect(controller.stashShelf.countdownState == .inactive)

        _ = controller.pruneExpiredStashAndHideIfEmpty()
        #expect(controller.stashShelf.isHidden == false)

        // 2. 手动打开期间若自动收入跟踪到新文件 -> 加入文件但不触发自动隐藏倒计时
        controller.syncAutoStashService(forceStartInTests: true)
        controller.autoStashService.onNewEntriesReady?([FileService.makeEntry(for: trackedFile)])
        #expect(state.stashItems.count == 1)
        #expect(controller.stashShelf.isHidden == false)
        #expect(controller.stashShelf.countdownState == .inactive)

        // 3. 31 分钟后该条目过期移出 -> 因暂存架为手动打开，清空后依然保持可见不自动隐藏
        _ = controller.pruneExpiredStashAndHideIfEmpty(now: Date().addingTimeInterval(31 * 60))
        #expect(state.stashItems.isEmpty)
        #expect(controller.stashShelf.isHidden == false)

        // 4. 用户手动关闭暂存架后，再次自动跟踪到新文件 -> 正常弹出并倒计时 5 秒后自动隐藏
        controller.toggleStashShelf()
        #expect(controller.stashShelf.isHidden == true)

        let secondTracked = dir.appendingPathComponent("AutoHideLater.pdf")
        try Data("pdf2".utf8).write(to: secondTracked)
        controller.autoStashService.onNewEntriesReady?([FileService.makeEntry(for: secondTracked)])
        #expect(controller.stashShelf.isHidden == false)
        #expect(controller.stashShelf.countdownState != .inactive)

        controller.stashShelf.advanceCountdownForTesting(by: 5.1)
        #expect(controller.stashShelf.isHidden == true)
        #expect(state.stashItems.count == 1)
    }

    @MainActor
    @Test("Stash hover auto-opens on unoccluded inactive window, blocks occluded window, and recovers after new items arrive")
    func stashHoverWorksWhenInactiveVisibleAndAfterNewItems() throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        let sample = dir.appendingPathComponent("fresh-item.png")
        try Data("png".utf8).write(to: sample)

        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        let win = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 920, height: 56),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.contentView = shelf
        win.orderBack(nil)
        shelf.layoutSubtreeIfNeeded()
        defer {
            shelf.dismissAllHoverPanels()
            win.orderOut(nil)
        }

        shelf.hoverCoordinator.bypassAppActiveCheckForTesting = false

        // 1. 应用非激活但窗口可见且未被遮挡 -> 无需点击即可直接悬停弹出，且 floating panel 不随失活隐藏
        shelf.setEntries([FileService.makeEntry(for: sample)])
        shelf.hoverCoordinator.inactiveWindowTopmostCheckerForTesting = { _ in true }
        let putHerePt = shelf.triggerCenterPointForTesting(.putHere)
        shelf.reconcileHoverAtLocalPointForTesting(putHerePt, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .putHere)
        #expect(shelf.hoverCoordinator.panelForTesting?.hidesOnDeactivate == false)
        shelf.dismissAllHoverPanels()

        // 2. 应用非激活且当前光标下窗口被其他应用遮挡 -> 不应穿透弹出
        shelf.hoverCoordinator.inactiveWindowTopmostCheckerForTesting = { _ in false }
        let morePt = shelf.triggerCenterPointForTesting(.more)
        shelf.reconcileHoverAtLocalPointForTesting(morePt, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == nil)

        // 3. 空态悬停禁用按钮不弹出 -> 新内容到达并刷新后无需点击即可直接触发弹出
        shelf.hoverCoordinator.inactiveWindowTopmostCheckerForTesting = { _ in true }
        shelf.setItems([])
        shelf.reconcileHoverAtLocalPointForTesting(putHerePt, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == nil)

        shelf.setEntries([FileService.makeEntry(for: sample)])
        shelf.reconcileHoverAtLocalPointForTesting(putHerePt, immediate: true)
        #expect(shelf.activeHoverTriggerForTesting == .putHere)
        shelf.dismissAllHoverPanels()

        // 4. 重复同一触发器的 hover-true 对齐不会清除或重置待弹出状态
        shelf.hoverCoordinator.openDelay = 0.25
        shelf.reconcileHoverAtLocalPointForTesting(morePt, immediate: false)
        #expect(shelf.hoverCoordinator.pendingOpenTriggerForTesting == .more)
        shelf.hoverCoordinator.handleTriggerHoverChanged(
            trigger: .more,
            anchor: shelf,
            alignment: .trailing,
            isHovered: true
        ) {
            StashHoverLoadingController()
        }
        #expect(shelf.hoverCoordinator.pendingOpenTriggerForTesting == .more)
    }
}
