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

    @MainActor
    @Test("CloudDriveWindowController conforms to TextScaleResponsive and scales cleanly at 150% and 200%")
    func cloudDriveWindowControllerTextScalingAndSwatches() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer {
            AppState.shared.applyTextScale(prevScale)
        }

        AppState.shared.applyTextScale(1.0)
        let unconfigured = GoogleDriveClient.BundledOAuthConfiguration(clientID: nil, clientSecret: nil)
        let cloudWC = CloudDriveWindowController(bundledGoogleOAuthConfig: unconfigured)
        defer { cloudWC.close() }

        let responsive: any TextScaleResponsive = cloudWC
        _ = responsive

        let content = try #require(cloudWC.window?.contentView)
        cloudWC.setSectionsExpandedForTesting(googleCustomOAuth: true, googleManual: true, advanced: true)
        cloudWC.setQuotaForTesting(
            CloudQuotaInfo(
                usedBytes: 512_000_000,
                totalBytes: 15_000_000_000,
                accountEmailOrName: "user@example.com"
            )
        )
        content.layoutSubtreeIfNeeded()

        let w100 = content.bounds.width
        let h100 = content.bounds.height
        #expect(w100 == 540)

        func assertNoVerticalOverlap(_ buttons: [NSButton]) {
            let rects =
                buttons
                .map { $0.convert($0.bounds, to: content) }
                .sorted { $0.maxY > $1.maxY }
            for rect in rects {
                #expect(rect.height >= DesignTokens.minPointerTarget)
            }
            for i in 1..<rects.count {
                #expect(!rects[i - 1].intersects(rects[i]))
                #expect(rects[i - 1].minY - rects[i].maxY >= DesignTokens.compactControlGap - 0.5)
            }
        }

        assertNoVerticalOverlap(cloudWC.disclosureAndGuideButtonsForTesting)

        // 150% text scale
        AppState.shared.applyTextScale(1.5)
        content.layoutSubtreeIfNeeded()
        let w150 = content.bounds.width
        let h150 = content.bounds.height
        #expect(w150 > w100)
        #expect(h150 > h100)
        assertNoVerticalOverlap(cloudWC.disclosureAndGuideButtonsForTesting)

        // 200% text scale
        AppState.shared.applyTextScale(2.0)
        content.layoutSubtreeIfNeeded()
        let w200 = content.bounds.width
        let h200 = content.bounds.height
        #expect(w200 >= w150)
        #expect(h200 > h150)
        assertNoVerticalOverlap(cloudWC.disclosureAndGuideButtonsForTesting)

        // Verify 123Pan mode at 200% text scale has no overlap
        cloudWC.selectProviderForTesting(.cloud123)
        cloudWC.setSectionsExpandedForTesting(panManual: true, advanced: true)
        content.layoutSubtreeIfNeeded()
        assertNoVerticalOverlap(cloudWC.disclosureAndGuideButtonsForTesting)

        // Verify color swatches remain accessible and update selected value
        let targetHex = try #require(LocationColorPalette.options.last?.hex)
        cloudWC.selectColorForTesting(targetHex)
        for item in cloudWC.colorPickerButtonsForTesting {
            let label = item.button.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!label.isEmpty)
            if let hex = item.hex {
                let isSelected = (hex.caseInsensitiveCompare(targetHex) == .orderedSame)
                let selectedValue = GotooL10n.text("common.accessibility.selected", defaultValue: "Selected")
                let unselectedValue = GotooL10n.text("common.accessibility.unselected", defaultValue: "Not selected")
                #expect((item.button.accessibilityValue() as? String) == (isSelected ? selectedValue : unselectedValue))
            }
        }

        // Restoring to 100% returns default 540pt width
        AppState.shared.applyTextScale(1.0)
        content.layoutSubtreeIfNeeded()
        #expect(content.bounds.width == 540)
    }

    @MainActor
    @Test("GhostDiffWindowController and AIExecutionErrorSheetController scale cleanly at 200% without clipping")
    func ghostDiffAndErrorSheet200PercentScaling() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let op = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/quarterly-summary-report.pdf"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/quarterly-summary-report.pdf"),
            rationale: "归档季度财务报告",
            hasConflict: true,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理季度文档",
            summary: "移动 1 个文件",
            providerName: "Ollama",
            isCloudSuggestion: false,
            operations: [op],
            fallbackReason: "云端模型超时，已自动回退至本地规则引擎"
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }

        let report = AIPlanExecutor.ExecutionReport(
            transactionID: UUID(),
            succeededCount: 1,
            skippedCount: 0,
            errors: ["Permission denied"],
            failedOperations: [
                AIPlanExecutor.FailedOperation(
                    operation: op,
                    fileName: "quarterly-summary-report.pdf",
                    reason: "Permission denied while moving into protected folder"
                ),
                AIPlanExecutor.FailedOperation(
                    operation: op,
                    fileName: "budget-2026.xlsx",
                    reason: "目标文件已存在"
                ),
            ]
        )
        let errorSheet = AIExecutionErrorSheetController(report: report, originalPlan: plan)
        defer { errorSheet.close() }

        let sheetController: NSWindowController = errorSheet
        #expect(sheetController is any GotooThemeable)
        #expect(sheetController is any TextScaleResponsive)
        let registeredInThemeRegistry = GotooThemeRegistry.shared.activeTargets.contains { $0 === errorSheet }
        #expect(registeredInThemeRegistry)

        let diffContent = try #require(diffWC.window?.contentView)
        let sheetContent = try #require(errorSheet.window?.contentView)
        diffContent.layoutSubtreeIfNeeded()
        sheetContent.layoutSubtreeIfNeeded()

        let pillHeight100 = diffWC.provenancePillForTesting.frame.height
        let bannerHeight100 = diffWC.fallbackBannerForTesting.frame.height
        let headerHeight100 = errorSheet.headerBackgroundForTesting.frame.height
        let footerHeight100 = errorSheet.footerBackgroundForTesting.frame.height
        let firstRow100 = try #require(errorSheet.rowLabelsForTesting.first?.superview)
        let rowHeight100 = firstRow100.frame.height

        // Switch live to 200% text scale
        AppState.shared.applyTextScale(2.0)
        diffContent.layoutSubtreeIfNeeded()
        sheetContent.layoutSubtreeIfNeeded()

        // GhostDiffWindowController provenancePill & fallbackBanner expand beyond 100% fixed heights without clipping text
        #expect(diffWC.provenancePillForTesting.frame.height > pillHeight100)
        #expect(diffWC.provenancePillForTesting.frame.height >= ceil(diffWC.provenanceLabelForTesting.intrinsicContentSize.height))
        #expect(diffWC.fallbackBannerForTesting.frame.height > bannerHeight100)
        #expect(diffWC.fallbackBannerForTesting.frame.height >= ceil(diffWC.fallbackLabelForTesting.intrinsicContentSize.height))

        let diffTable = try #require(findTables(in: diffContent).first)
        #expect(diffTable.rowHeight == DesignTokens.scaledRowHeight(54))
        let rowCell = try #require(diffTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? GhostDiffRowCell)
        rowCell.layoutSubtreeIfNeeded()
        let cellLabels = rowCell.subviews.compactMap { $0 as? NSTextField }
        #expect(!cellLabels.isEmpty)
        for label in cellLabels {
            #expect(label.frame.height >= ceil(label.intrinsicContentSize.height) - 1)
        }

        // AIExecutionErrorSheetController header, rows, and footer scale cleanly while preserving scrollability and tooltips
        #expect(errorSheet.headerBackgroundForTesting.frame.height >= headerHeight100)
        #expect(errorSheet.headerBackgroundForTesting.frame.height >= ceil(errorSheet.headerLabelForTesting.intrinsicContentSize.height))
        #expect(errorSheet.footerBackgroundForTesting.frame.height >= footerHeight100)
        #expect(firstRow100.frame.height >= DesignTokens.scaledRowHeight(36))
        #expect(firstRow100.frame.height > rowHeight100)
        for label in errorSheet.rowLabelsForTesting {
            #expect(label.toolTip == label.stringValue)
            if let row = label.superview {
                #expect(row.frame.height >= ceil(label.intrinsicContentSize.height))
            }
        }
        #expect(errorSheet.scrollViewForTesting.hasVerticalScroller)

        // Restore to 100%
        AppState.shared.applyTextScale(1.0)
        diffContent.layoutSubtreeIfNeeded()
        sheetContent.layoutSubtreeIfNeeded()
        #expect(diffTable.rowHeight == 54)
        #expect(firstRow100.frame.height >= 36)
        #expect(abs(firstRow100.frame.height - rowHeight100) <= 1)
        if let secondRow = errorSheet.rowLabelsForTesting.dropFirst().first?.superview {
            #expect(secondRow.frame.height == 36)
        }
    }

    @MainActor
    @Test("GhostDiffWindowController reflows at 200% scale and 620pt width while AIExecutionErrorSheetController wraps and resizes cleanly")
    func ghostDiff200PercentReflowAndResizableErrorSheetWrapping() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(2.0)

        let op = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/very-long-quarterly-financial-summary-report-2026.pdf"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/very-long-quarterly-financial-summary-report-2026.pdf"),
            rationale: "归档季度财务报告并避免同名冲突",
            confidence: 0.94,
            hasConflict: true,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理季度财务与项目文档",
            summary: "移动 1 个文件并检查冲突",
            providerName: "Gotoo Local Engine",
            isCloudSuggestion: false,
            operations: [op]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }

        let diffWin = try #require(diffWC.window)
        let diffContent = try #require(diffWin.contentView)
        diffWin.setContentSize(NSSize(width: 620, height: 520))
        diffWC.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: diffWin))
        diffContent.layoutSubtreeIfNeeded()

        let bounds = diffContent.bounds
        let titleFrame = diffWC.titleLabelForTesting.frame
        let summaryFrame = diffWC.summaryLabelForTesting.frame
        let pillFrame = diffWC.provenancePillForTesting.frame
        let statsFrame = diffWC.statsLabelForTesting.frame
        let badgeFrame = diffWC.conflictBadgeForTesting.frame
        let batchFrame = diffWC.batchStackForTesting.frame

        #expect(titleFrame.width >= 180)
        #expect(summaryFrame.width >= 180)
        #expect(pillFrame.maxX <= bounds.maxX + 1)
        #expect(!titleFrame.intersects(pillFrame))
        #expect(!summaryFrame.intersects(pillFrame))

        #expect(statsFrame.maxX <= bounds.maxX + 1)
        #expect(badgeFrame.maxX <= bounds.maxX + 1)
        #expect(batchFrame.minX >= 0)
        #expect(batchFrame.maxX <= bounds.maxX + 1)
        #expect(!statsFrame.intersects(batchFrame))
        #expect(!badgeFrame.intersects(batchFrame))
        for button in diffWC.batchStackForTesting.arrangedSubviews where !button.isHidden {
            let buttonInRoot = diffContent.convert(button.bounds, from: button)
            #expect(buttonInRoot.minX >= 0)
            #expect(buttonInRoot.maxX <= bounds.maxX + 1)
        }

        let report = AIPlanExecutor.ExecutionReport(
            transactionID: UUID(),
            succeededCount: 3,
            skippedCount: 0,
            errors: ["Permission denied"],
            failedOperations: [
                AIPlanExecutor.FailedOperation(
                    operation: op,
                    fileName: "very-long-quarterly-financial-summary-report-2026.pdf",
                    reason: "Permission denied while moving into protected destination directory"
                )
            ]
        )
        let errorSheet = AIExecutionErrorSheetController(report: report, originalPlan: plan)
        defer { errorSheet.close() }

        let sheetWin = try #require(errorSheet.window)
        let sheetContent = try #require(sheetWin.contentView)
        sheetContent.layoutSubtreeIfNeeded()

        #expect(sheetWin.styleMask.contains(.resizable))
        #expect(errorSheet.headerLabelForTesting.maximumNumberOfLines == 0)
        #expect(errorSheet.headerLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(errorSheet.headerLabelForTesting.preferredMaxLayoutWidth > 0)

        let rowLabel = try #require(errorSheet.rowLabelsForTesting.first)
        #expect(rowLabel.maximumNumberOfLines == 0)
        #expect(rowLabel.lineBreakMode == .byWordWrapping)
        #expect(rowLabel.preferredMaxLayoutWidth > 0)
        if let row = rowLabel.superview {
            #expect(row.frame.height >= ceil(rowLabel.intrinsicContentSize.height))
        }

        let widthBeforeResize = rowLabel.preferredMaxLayoutWidth
        sheetWin.setContentSize(NSSize(width: 460, height: 340))
        errorSheet.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: sheetWin))
        sheetContent.layoutSubtreeIfNeeded()
        #expect(abs(rowLabel.preferredMaxLayoutWidth - (460 - 54)) <= 1)
        #expect(rowLabel.preferredMaxLayoutWidth != widthBeforeResize || abs(sheetContent.bounds.width - 460) <= 1)
    }

    @MainActor
    @Test("GotooFontPickerButton and FontPickerPopoverController scale cleanly at 200% without clipping filterPill")
    func fontPickerButtonAndPopover200PercentScaling() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 680))
        hostWindow.orderFront(nil)
        defer { hostWindow.orderOut(nil) }

        let installedFamily = SystemFontCatalog.installedFontOptions().first?.familyName ?? ""
        let button = GotooFontPickerButton(mode: .terminal, selectedFamily: installedFamily, frame: NSRect(x: 200, y: 580, width: 220, height: 26))
        hostWindow.contentView?.addSubview(button)

        let responsiveButton: any TextScaleResponsive = button
        _ = responsiveButton

        #expect(button.intrinsicContentSize.height == 26)
        #expect(button.resolvedLabelFont().pointSize == 12)

        let popover = FontPickerPopoverController(mode: .terminal, selectedFamily: installedFamily)
        defer { popover.closePopover() }
        popover.present(from: anchorView(for: button))
        let panel = try #require(popover.panelForTesting)
        popover.view.layoutSubtreeIfNeeded()

        let size100 = panel.frame.size
        #expect(size100.width >= 320)
        #expect(size100.height >= 368)
        #expect(popover.filterPillForTesting.frame.width >= popover.filterPillForTesting.intrinsicContentSize.width - 1)
        #expect(!popover.filterPillForTesting.frame.intersects(popover.countLabelForTesting.frame))

        // Live switch to 200% text scale
        AppState.shared.applyTextScale(2.0)
        if let content = hostWindow.contentView {
            DesignTokens.refreshFonts(in: content)
        }
        popover.view.layoutSubtreeIfNeeded()

        #expect(button.intrinsicContentSize.height >= 52)
        #expect(button.resolvedLabelFont().pointSize == 24)

        let size200 = panel.frame.size
        #expect(size200.width > size100.width)
        #expect(size200.height > size100.height)
        #expect(popover.filterPillForTesting.frame.width >= popover.filterPillForTesting.intrinsicContentSize.width - 1)
        #expect(popover.filterPillForTesting.frame.height >= popover.filterPillForTesting.intrinsicContentSize.height - 1)
        #expect(!popover.filterPillForTesting.frame.intersects(popover.countLabelForTesting.frame))

        // Restore to 100%
        AppState.shared.applyTextScale(1.0)
        if let content = hostWindow.contentView {
            DesignTokens.refreshFonts(in: content)
        }
        popover.view.layoutSubtreeIfNeeded()

        #expect(button.intrinsicContentSize.height == 26)
        #expect(button.resolvedLabelFont().pointSize == 12)
        #expect(panel.frame.width == size100.width)
        #expect(panel.frame.height == size100.height)
    }

    @MainActor
    private func anchorView(for button: GotooFontPickerButton) -> NSView {
        button
    }
}
