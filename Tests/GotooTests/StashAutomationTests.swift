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
        let item2 = StashItem(entry: FileService.makeEntry(for: f2), addedAt: now.addingTimeInterval(1), lastInteractedAt: now.addingTimeInterval(1), origin: .autoDetected)
        let item3 = StashItem(entry: FileService.makeEntry(for: f3), addedAt: now.addingTimeInterval(2), lastInteractedAt: now.addingTimeInterval(2), origin: .autoDetected)
        shelf.setItems([item3, item2, item1])
        shelf.layoutSubtreeIfNeeded()
        #expect(shelf.stackSummaryTitleForTesting == "design_final.png 等")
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
            referenceDate: Date(timeIntervalSince1970: 1_780_000_000) // 2026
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
        #expect(byName["Screenshot 2026-12-11.png"]?.effectiveDestinationDirectory.path == fakeHome.appendingPathComponent("Pictures/截图").standardizedFileURL.path)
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
}
