import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Text Scale Helpers & Live Refresh", .serialized)
struct TextScaleResponsiveTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-textscale-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func findTables(in root: NSView) -> [NSTableView] {
        var result: [NSTableView] = []
        if let table = root as? NSTableView {
            result.append(table)
        }
        for sub in root.subviews {
            result.append(contentsOf: findTables(in: sub))
        }
        return result
    }

    // MARK: - 1. Centralized DesignTokens Scaling Helpers

    @MainActor
    @Test("DesignTokens.scaledDimension and scaledRowHeight preserve 100% baseline and scale cleanly through 200%")
    func scaledDimensionAndRowHeightHelpers() {
        let prev = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prev) }

        DesignTokens.configureTextScale(1.0)
        #expect(DesignTokens.scaledDimension(18) == 18)
        #expect(DesignTokens.scaledDimension(26) == 26)
        #expect(DesignTokens.scaledDimension(28) == 28)
        #expect(DesignTokens.scaledRowHeight(14) == 14)
        #expect(DesignTokens.scaledRowHeight(25) == 25)
        #expect(DesignTokens.scaledRowHeight(36) == 36)
        #expect(RightPanelTabBarView.scaledBarHeight == RightPanelTabBarView.barHeight)

        #expect(DesignTokens.scaledDimension(26, for: 0.5) == 26)
        #expect(DesignTokens.scaledDimension(26, for: 1.5) == 39)
        #expect(DesignTokens.scaledDimension(26, for: 2.0) == 52)
        #expect(DesignTokens.scaledDimension(26, for: 3.0) == 52)
        #expect(DesignTokens.scaledRowHeight(25, for: 1.5) == 38)
        #expect(DesignTokens.scaledRowHeight(36, for: 2.0) == 72)

        DesignTokens.configureTextScale(2.0)
        #expect(DesignTokens.scaledDimension(26) == 52)
        #expect(DesignTokens.scaledDimension(28) == 56)
        #expect(DesignTokens.scaledRowHeight(32) == 64)
        #expect(RightPanelTabBarView.scaledBarHeight == 56)
    }

    // MARK: - 2. All Seven Shared Controls in Reuse.swift

    @MainActor
    @Test("All seven shared controls in Reuse.swift preserve 100% heights and scale at 150% and 200%")
    func sevenSharedControlsScaleIntrinsicContentSize() {
        let prev = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prev) }

        DesignTokens.configureTextScale(1.0)

        let shortcutBadge = ShortcutBadgeView(frame: .zero)
        shortcutBadge.text = "⇧⌘P"
        let segPill = GotooSegmentedPill(titles: ["列表", "图标"])
        let searchField = GotooCapsuleSearchField(frame: .zero)
        let textField = GotooCapsuleTextField(frame: .zero)
        let popUp = GotooPopUpButton(frame: .zero)
        popUp.setItems(["选项一", "选项二"], selectedIndex: 0)
        let checkBox = GotooCheckBox(title: "包含子目录", isChecked: true)
        let statusBadge = GotooStatusBadge(frame: .zero)
        statusBadge.configure(text: "建议保留", tint: .systemGreen)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        for control: NSView in [shortcutBadge, segPill, searchField, textField, popUp, checkBox, statusBadge] {
            container.addSubview(control)
        }

        // Exact 100% baselines
        #expect(shortcutBadge.intrinsicContentSize.height == 18)
        #expect(segPill.intrinsicContentSize.height == 26)
        #expect(searchField.intrinsicContentSize.height == 26)
        #expect(textField.intrinsicContentSize.height == 28)
        #expect(popUp.intrinsicContentSize.height == 26)
        #expect(checkBox.intrinsicContentSize.height == DesignTokens.minPointerTarget)
        #expect(statusBadge.intrinsicContentSize.height == 18)

        // 150% scale via DesignTokens.refreshFonts(in:)
        DesignTokens.configureTextScale(1.5)
        DesignTokens.refreshFonts(in: container)
        #expect(shortcutBadge.intrinsicContentSize.height >= 27)
        #expect(segPill.intrinsicContentSize.height >= 39)
        #expect(searchField.intrinsicContentSize.height >= 39)
        #expect(textField.intrinsicContentSize.height >= 42)
        #expect(popUp.intrinsicContentSize.height >= 39)
        #expect(checkBox.intrinsicContentSize.height > DesignTokens.minPointerTarget)
        #expect(statusBadge.intrinsicContentSize.height >= 27)

        // 200% scale via DesignTokens.refreshFonts(in:)
        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: container)
        #expect(shortcutBadge.intrinsicContentSize.height >= 36)
        #expect(segPill.intrinsicContentSize.height >= 52)
        #expect(searchField.intrinsicContentSize.height >= 52)
        #expect(textField.intrinsicContentSize.height >= 56)
        #expect(popUp.intrinsicContentSize.height >= 52)
        #expect(checkBox.intrinsicContentSize.height >= ceil(checkBox.titleFont.ascender - checkBox.titleFont.descender) + 8)
        #expect(statusBadge.intrinsicContentSize.height >= 36)

        // Restoring to 100% returns exact baselines
        DesignTokens.configureTextScale(1.0)
        DesignTokens.refreshFonts(in: container)
        #expect(shortcutBadge.intrinsicContentSize.height == 18)
        #expect(segPill.intrinsicContentSize.height == 26)
        #expect(searchField.intrinsicContentSize.height == 26)
        #expect(textField.intrinsicContentSize.height == 28)
        #expect(popUp.intrinsicContentSize.height == 26)
        #expect(checkBox.intrinsicContentSize.height == DesignTokens.minPointerTarget)
        #expect(statusBadge.intrinsicContentSize.height == 18)
    }

    // MARK: - 3. TextScaleResponsive Protocol Dispatch in refreshFonts(in:)

    @MainActor
    @Test("DesignTokens.refreshFonts(in:) invokes TextScaleResponsive.applyTextScale()")
    func refreshFontsDispatchesTextScaleResponsive() {
        final class SpyView: NSView, TextScaleResponsive {
            var scaleApplyCount = 0
            func applyTextScale() {
                scaleApplyCount += 1
            }
        }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let spy = SpyView(frame: .zero)
        root.addSubview(spy)

        DesignTokens.refreshFonts(in: root)
        #expect(spy.scaleApplyCount == 1)
    }

    // MARK: - 4. Live Propagation to Open Overlays, Preferences, and Auxiliary Windows

    @MainActor
    @Test("AppState.shared.applyTextScale(2.0) live-updates CommandPalette, FontPicker, Preferences, and auxiliary windows")
    func liveTextScaleUpdatesOpenWindowsAndTables() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer {
            AppState.shared.applyTextScale(prevScale)
        }

        AppState.shared.applyTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleURL = dir.appendingPathComponent("sample.txt")
        try Data("hello gotoo".utf8).write(to: sampleURL)
        let sampleEntry = FileEntry(url: sampleURL, isDirectory: false)
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "缩放测试计划",
            summary: "验证实时缩放",
            operations: []
        )

        let palette = CommandPaletteView()
        let fontPicker = FontPickerPopoverController(mode: .ui)
        _ = fontPicker.view
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        let batchRename = BatchRenameWindowController(entries: [sampleEntry])
        let folderSync = FolderSyncWindowController(leftURL: dir, rightURL: dir)
        let archiveInspector = ArchiveInspectorWindowController(archiveURL: sampleURL)
        let ghostDiff = GhostDiffWindowController(plan: plan)

        defer {
            palette.close()
            fontPicker.closePopover()
            prefs.close()
            batchRename.close()
            folderSync.close()
            archiveInspector.close()
            ghostDiff.close()
        }

        // Verify 100% baseline heights
        #expect(palette.searchField.frame.height == 26)
        #expect(palette.searchContainer.frame.height == 32)
        let paletteTable = try #require(palette.contentView.flatMap { findTables(in: $0).first })
        let fontPickerTable = try #require(findTables(in: fontPicker.view).first)
        let batchTable = try #require(batchRename.window?.contentView.flatMap { findTables(in: $0).first })
        let folderSyncTable = try #require(folderSync.window?.contentView.flatMap { findTables(in: $0).first })
        let archiveTable = try #require(archiveInspector.window?.contentView.flatMap { findTables(in: $0).first })
        let ghostDiffTable = try #require(ghostDiff.window?.contentView.flatMap { findTables(in: $0).first })

        #expect(paletteTable.rowHeight == 36)
        #expect(fontPickerTable.rowHeight == 34)
        #expect(batchTable.rowHeight == 25)
        #expect(folderSyncTable.rowHeight == 46)
        #expect(archiveTable.rowHeight == 36)
        #expect(ghostDiffTable.rowHeight == 54)

        // Live switch to 200% without closing or reopening any window
        AppState.shared.applyTextScale(2.0)

        #expect(palette.searchField.frame.height == 52)
        #expect(palette.searchContainer.frame.height == 58)
        #expect(paletteTable.rowHeight == 72)
        #expect(fontPickerTable.rowHeight == 68)
        #expect(batchTable.rowHeight == 50)
        #expect(folderSyncTable.rowHeight == 92)
        #expect(archiveTable.rowHeight == 72)
        #expect(ghostDiffTable.rowHeight == 108)

        let prefsTables = prefs.window?.contentView.map { findTables(in: $0) } ?? []
        #expect(!prefsTables.isEmpty)
        for table in prefsTables {
            #expect(table.rowHeight == 64)
        }

        // Live switch back to 100% restores baselines
        AppState.shared.applyTextScale(1.0)

        #expect(palette.searchField.frame.height == 26)
        #expect(palette.searchContainer.frame.height == 32)
        #expect(paletteTable.rowHeight == 36)
        #expect(fontPickerTable.rowHeight == 34)
        #expect(batchTable.rowHeight == 25)
        #expect(folderSyncTable.rowHeight == 46)
        #expect(archiveTable.rowHeight == 36)
        #expect(ghostDiffTable.rowHeight == 54)
    }
}
