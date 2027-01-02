import AppKit
import Foundation
import Testing
@testable import GotooCore
@testable import GotooAI

@Suite("WCAG 2.2 SC 2.5.8 Pointer Target Size Tests", .serialized)
@MainActor
struct AccessibilityTargetSizeTests {

    private func findViews<T: NSView>(in root: NSView?) -> [T] {
        guard let root else { return [] }
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for sub in root.subviews {
            let subMatches: [T] = findViews(in: sub)
            result.append(contentsOf: subMatches)
        }
        return result
    }

    @Test("DesignTokens minPointerTarget, row heights, and chrome heights")
    func designTokensAndChromeHeights() {
        #expect(DesignTokens.minPointerTarget == 24)
        #expect(DensityMode.compact.listRowHeight == 24)

        // Chrome bar heights must remain unchanged
        #expect(DesignTokens.titleToolbarHeight == 40)
        #expect(DesignTokens.tabBarHeight == 32)
        #expect(DesignTokens.paneHeaderHeight == 30)
        #expect(DesignTokens.statusBarHeight == 26)

        // Effective row heights across all density modes and typography tiers meet >= 24pt
        for density in DensityMode.allCases {
            for tier in TypographyTier.allCases {
                #expect(density.effectiveListRowHeight(for: tier) >= DesignTokens.minPointerTarget)
                #expect(density.effectiveSidebarRowHeight(for: tier) >= DesignTokens.minPointerTarget)
            }
        }
    }

    @Test("Shared Reuse.swift interactive controls meet 24x24pt intrinsic minimum")
    func sharedControlIntrinsicSizes() {
        _ = NSApplication.shared

        let untitledCheck = GotooCheckBox(title: "", isChecked: false)
        #expect(untitledCheck.intrinsicContentSize.width >= 24)
        #expect(untitledCheck.intrinsicContentSize.height >= 24)

        let titledCheck = GotooCheckBox(title: "递归扫描", isChecked: true)
        #expect(titledCheck.intrinsicContentSize.width >= 24)
        #expect(titledCheck.intrinsicContentSize.height >= 24)

        let toggle = GotooToggleSwitch(isOn: true)
        #expect(toggle.intrinsicContentSize.width >= 34)
        #expect(toggle.intrinsicContentSize.height >= 24)

        for size in [NSControl.ControlSize.regular, .small, .mini] {
            let pill = GotooPillButton(title: "确定", style: .neutral)
            pill.controlSize = size
            #expect(pill.intrinsicContentSize.width >= 24)
            #expect(pill.intrinsicContentSize.height >= 24)
        }

        let iconPill = GotooPillButton(title: "", symbol: "xmark", style: .neutral, compactIconOnly: true)
        iconPill.controlSize = .mini
        iconPill.horizontalPadding = 4
        #expect(iconPill.intrinsicContentSize.width >= 24)
        #expect(iconPill.intrinsicContentSize.height >= 24)

        let iconHoverBtn = GotooHoverButton(title: "", target: nil, action: nil)
        iconHoverBtn.isBordered = false
        iconHoverBtn.image = NSImage(size: NSSize(width: 13, height: 13))
        #expect(iconHoverBtn.intrinsicContentSize.width >= 24)
        #expect(iconHoverBtn.intrinsicContentSize.height >= 24)
    }

    @Test("TabBarView tabs, close hit rects, and plus button meet 24x24pt inside 32pt bar")
    func tabBarTargets() throws {
        _ = NSApplication.shared
        let home = FileManager.default.homeDirectoryForCurrentUser
        let tab1 = WindowTab(customTitle: "主目录", isPinned: false, layout: .single, panes: [PaneState(currentURL: home)])
        let tab2 = WindowTab(customTitle: "工作区", isPinned: false, layout: .vertical, panes: [PaneState(currentURL: home), PaneState(currentURL: home)])

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.tabBarHeight))
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)
        tabBar.layoutSubtreeIfNeeded()

        let rects = tabBar.tabRectsForTesting
        #expect(rects.count == 2)
        for (idx, rect) in rects.enumerated() {
            #expect(rect.height >= 24)
            #expect(rect.width >= 48)
            let closeHit = try #require(tabBar.closeHitRectForTesting(at: idx))
            #expect(closeHit.width >= 24)
            #expect(closeHit.height >= 24)
        }
        #expect(rects[0].maxX <= rects[1].minX)

        let plusRect = tabBar.plusRectForTesting
        #expect(plusRect.width >= 24)
        #expect(plusRect.height >= 24)
        #expect(rects[1].maxX <= plusRect.minX)
    }

    @Test("PaneHeaderBar action buttons meet 24x24pt with 2pt gaps inside 30pt header")
    func paneHeaderBarTargets() {
        _ = NSApplication.shared
        let bar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 320, height: DesignTokens.paneHeaderHeight))
        bar.configure(
            url: FileManager.default.homeDirectoryForCurrentUser,
            canBack: true,
            canForward: true,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true
        )
        bar.layoutSubtreeIfNeeded()

        let orgF = bar.visibleAIOrganizeButtonFrame
        let copyF = bar.copyOtherButtonFrameForTesting
        let moveF = bar.moveOtherButtonFrameForTesting
        let maxF = bar.maxButtonFrameForTesting

        for frame in [orgF, copyF, moveF, maxF] {
            #expect(frame.width >= 24)
            #expect(frame.height >= 24)
        }
        #expect(copyF.minX - orgF.maxX >= 2)
        #expect(moveF.minX - copyF.maxX >= 2)
        #expect(maxF.minX - moveF.maxX >= 2)
    }

    @Test("PathBarView segments and sibling chevron hit zones meet 24x24pt without overlap")
    func pathBarTargets() {
        _ = NSApplication.shared
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        pathBar.setURL(URL(fileURLWithPath: "/Users/test/Projects/Gotoo"))
        pathBar.layoutSubtreeIfNeeded()

        let segFrames = pathBar.visibleSegmentFramesForTesting
        #expect(!segFrames.isEmpty)
        for frame in segFrames {
            #expect(frame.width >= 24)
            #expect(frame.height >= 24)
        }
        for i in 1..<segFrames.count {
            #expect(segFrames[i - 1].maxX <= segFrames[i].minX)
        }

        let chevrons = pathBar.visibleChevronHitRectsForTesting
        #expect(!chevrons.isEmpty)
        for item in chevrons {
            #expect(item.chevronRect.width >= 24)
            #expect(item.chevronRect.height >= 24)
            #expect(item.clickRect.width >= 24)
            #expect(item.clickRect.height >= 24)
            #expect(!item.clickRect.intersects(item.chevronRect))
        }
    }

    @Test("SidebarView search controls and SidebarCellView action/eject buttons meet 24x24pt")
    func sidebarTargets() {
        _ = NSApplication.shared
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarMinWidth, height: 480))
        sidebar.layoutSubtreeIfNeeded()

        let triggerFrame = sidebar.searchTriggerButtonForTesting.frame
        #expect(triggerFrame.width >= 24)
        #expect(triggerFrame.height >= 24)

        sidebar.openSearchFromTriggerForTesting()
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.searchContainerForTesting.frame.height >= 24)
        let clearFrame = sidebar.searchClearButtonForTesting.frame
        #expect(clearFrame.width >= 24)
        #expect(clearFrame.height >= 24)

        let sectionCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarMinWidth, height: 34))
        let sectionNode = SidebarNode(id: "sec-ws", kind: .section, title: "工作区", children: [])
        sectionCell.configure(node: sectionNode, selected: false, isFirstSection: false, isExpanded: true)
        sectionCell.layoutSubtreeIfNeeded()
        #expect(sectionCell.actionButtonFrameForTesting.width >= 24)
        #expect(sectionCell.actionButtonFrameForTesting.height >= 24)

        let volCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarMinWidth, height: 24))
        let volNode = SidebarNode(
            id: "vol-ext",
            kind: .volume,
            title: "External",
            iconName: "externaldrive",
            path: "/Volumes/External",
            isEjectable: true
        )
        volCell.configure(node: volNode, selected: false)
        volCell.layoutSubtreeIfNeeded()
        #expect(volCell.ejectButtonFrameForTesting.width >= 24)
        #expect(volCell.ejectButtonFrameForTesting.height >= 24)
    }

    @Test("ToolbarView right-panel controls and navigation buttons meet 24x24pt without search box overlap")
    func toolbarTargets() {
        _ = NSApplication.shared
        if PluginManager.shared.reloadGeneration == 0 {
            PluginManager.shared.reloadAll()
        }
        let rightPlugins = PluginManager.shared.enabledRightPanelPlugins
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 980, height: DesignTokens.titleToolbarHeight))
        let pane = PaneState(currentURL: FileManager.default.homeDirectoryForCurrentUser)
        toolbar.sync(
            pane: pane,
            tab: nil,
            sidebarVisible: true,
            previewVisible: false,
            stashVisible: false,
            stashCount: 0,
            rightPanelMode: .preview,
            rightPanelPlugins: rightPlugins,
            activeRightPanelPluginID: rightPlugins.first?.id
        )
        toolbar.layoutSubtreeIfNeeded()

        for navFrame in toolbar.navButtonFramesForTesting {
            #expect(navFrame.width >= 24)
            #expect(navFrame.height >= 24)
        }

        let searchFields: [NSTextField] = findViews(in: toolbar)
        #expect(searchFields.isEmpty)

        let previewF = toolbar.previewButtonForTesting.frame
        let terminalF = toolbar.terminalButtonForTesting.frame
        #expect(previewF.width >= 24 && previewF.height >= 24)
        #expect(terminalF.width >= 24 && terminalF.height >= 24)
        #expect(!terminalF.intersects(previewF))
        if !rightPlugins.isEmpty {
            let pluginF = toolbar.pluginButtonForTesting.frame
            #expect(pluginF.width >= 24 && pluginF.height >= 24)
            #expect(!pluginF.intersects(terminalF))
            #expect(!pluginF.intersects(previewF))
        }
    }

    @Test("PreviewPanelView Finder tag dots meet 24x24pt and fit within previewMinWidth (220pt)")
    func previewPanelTagDotTargets() {
        _ = NSApplication.shared
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewMinWidth, height: 520))
        preview.disableLiveQuickLookView = true
        let sampleEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/sample.txt"),
            name: "sample.txt",
            isDirectory: false,
            fileSize: 128,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档"
        )
        preview.setEntries([sampleEntry])
        preview.layoutSubtreeIfNeeded()

        let dotFrames = preview.tagDotFramesForTesting
        #expect(dotFrames.count == FileService.standardTagPalette.count)
        for frame in dotFrames {
            #expect(frame.width >= 24)
            #expect(frame.height >= 24)
        }
        for i in 1..<dotFrames.count {
            #expect(dotFrames[i - 1].maxX <= dotFrames[i].minX + 0.5)
        }
        #expect(preview.tagBarFittingMaxX <= preview.cardContainerWidth - 8)
    }

    @Test("TerminalSessionTabBarView chips, close hit rects, and add button meet 24x24pt")
    func terminalSessionTabBarTargets() {
        _ = NSApplication.shared
        let bar = TerminalSessionTabBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        let s1 = TerminalSessionTabItem(id: UUID(), title: "zsh", symbolName: "terminal", isRunning: true, isRemote: false)
        let s2 = TerminalSessionTabItem(id: UUID(), title: "ssh prod", symbolName: "network", isRunning: true, isRemote: true)
        bar.updateSessions([s1, s2], activeID: s1.id)
        bar.layoutSubtreeIfNeeded()

        #expect(bar.addButtonFrameForTesting.width >= 24)
        #expect(bar.addButtonFrameForTesting.height >= 24)
        for chipFrame in bar.chipFramesForTesting {
            #expect(chipFrame.height >= 24)
        }
        for closeHit in bar.chipCloseHitRectsForTesting {
            #expect(closeHit.width >= 24)
            #expect(closeHit.height >= 24)
        }
    }

    @Test("DedupeItemCell and GhostDiffRowCell checkboxes meet 24x24pt")
    func toolWindowCheckboxTargets() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-target-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: fileURL)

        let itemA = DuplicateGroup.Item(
            url: fileURL, sizeBytes: 5, pixelWidth: 0, pixelHeight: 0, similarity: 1.0, isRecommendedKeeper: true, selectedForTrash: false)
        let itemB = DuplicateGroup.Item(
            url: fileURL, sizeBytes: 5, pixelWidth: 0, pixelHeight: 0, similarity: 0.98, isRecommendedKeeper: false, selectedForTrash: true)
        let group = DuplicateGroup(kind: .exactByte, title: "重复文件", items: [itemA, itemB])
        let dedupeWC = DedupeStudioWindowController(directory: dir, precomputedGroups: [group], embedded: true)
        dedupeWC.rootView.frame = NSRect(x: 0, y: 0, width: 720, height: 260)
        dedupeWC.rootView.layoutSubtreeIfNeeded()
        let dedupeTables: [NSTableView] = findViews(in: dedupeWC.rootView)
        let dedupeTbl = try #require(dedupeTables.first)
        let dedupeRow = try #require(dedupeTbl.view(atColumn: 0, row: 1, makeIfNecessary: true))
        dedupeRow.layoutSubtreeIfNeeded()
        let dedupeChecks: [GotooCheckBox] = findViews(in: dedupeRow)
        let dedupeCheck = try #require(dedupeChecks.first)
        #expect(dedupeCheck.frame.width >= 24)
        #expect(dedupeCheck.frame.height >= 24)

        let op = AIFileOperation(
            kind: .move,
            sourceURL: fileURL,
            destinationURL: dir.appendingPathComponent("Moved/sample.txt"),
            rationale: "整理文件",
            confidence: 0.95
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理计划",
            summary: "移动 1 个文件",
            providerName: "Test",
            operations: [op]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        diffWC.window?.contentView?.layoutSubtreeIfNeeded()
        let diffTables: [NSTableView] = findViews(in: diffWC.window?.contentView)
        let diffTbl = try #require(diffTables.first)
        let diffRow = try #require(diffTbl.view(atColumn: 0, row: 0, makeIfNecessary: true))
        diffRow.layoutSubtreeIfNeeded()
        let diffChecks: [GotooCheckBox] = findViews(in: diffRow)
        let diffCheck = try #require(diffChecks.first)
        #expect(diffCheck.frame.width >= 24)
        #expect(diffCheck.frame.height >= 24)
    }

    @Test("FileListView and FileColumnsView enforce >= 24pt row height in compact density and typography tiers")
    func compactFileRowTargets() throws {
        _ = NSApplication.shared
        let prevDensity = AppState.shared.settings.density
        AppState.shared.updateSettings { $0.density = .compact }
        defer { AppState.shared.updateSettings { $0.density = prevDensity } }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        listView.setTypographyTier(.compact)
        listView.layoutSubtreeIfNeeded()
        let listTables: [NSTableView] = findViews(in: listView)
        let listTable = try #require(listTables.first)
        #expect(listTable.rowHeight >= DesignTokens.minPointerTarget)

        let columnsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        columnsView.setTypographyTier(.compact)
        columnsView.layoutSubtreeIfNeeded()
        let colTables: [NSTableView] = findViews(in: columnsView)
        for tbl in colTables {
            #expect(tbl.rowHeight >= DesignTokens.minPointerTarget)
        }
    }

    @Test("CommandPaletteView AI status configure button meets 24x24pt inside 32pt banner")
    func commandPaletteAIStatusButtonTarget() {
        _ = NSApplication.shared
        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "> ")
        defer { palette.dismiss(restoreFocus: false) }

        #expect(palette.isAIStatusBannerVisibleForTesting)
        let btnFrame = palette.aiStatusConfigureButtonForTesting.frame
        #expect(btnFrame.width >= DesignTokens.minPointerTarget)
        #expect(btnFrame.height >= DesignTokens.minPointerTarget)
        if let banner = palette.aiStatusConfigureButtonForTesting.superview {
            #expect(btnFrame.minY >= 0)
            #expect(btnFrame.maxY <= banner.bounds.height)
        }
    }

    @Test("CloudDriveWindowController disclosure, guide, and color swatch targets meet 24pt minimum without overlap")
    func cloudDriveWindowTargetsAndSwatches() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        DesignTokens.configureTextScale(1.0)
        defer { DesignTokens.configureTextScale(prevScale) }

        func assertStackedButtonsNonOverlapping(_ buttons: [NSButton], in content: NSView) {
            #expect(!buttons.isEmpty)
            let rects =
                buttons
                .map { $0.convert($0.bounds, to: content) }
                .sorted { $0.maxY > $1.maxY }
            for rect in rects {
                #expect(rect.width >= DesignTokens.minPointerTarget)
                #expect(rect.height >= DesignTokens.minPointerTarget)
            }
            for i in 1..<rects.count {
                #expect(!rects[i - 1].intersects(rects[i]))
                #expect(rects[i - 1].minY - rects[i].maxY >= DesignTokens.compactControlGap - 0.5)
            }
        }

        // 1. Google Drive with bundled OAuth (collapsed custom OAuth section)
        let bundled = GoogleDriveClient.BundledOAuthConfiguration(
            clientID: "bundled-client.apps.googleusercontent.com",
            clientSecret: "bundled-secret"
        )
        let bundledWC = CloudDriveWindowController(bundledGoogleOAuthConfig: bundled)
        defer { bundledWC.close() }
        let bundledContent = try #require(bundledWC.window?.contentView)
        bundledContent.layoutSubtreeIfNeeded()
        assertStackedButtonsNonOverlapping(bundledWC.disclosureAndGuideButtonsForTesting, in: bundledContent)

        // 2. Google Drive without bundled OAuth (guide + custom OAuth + manual + advanced expanded)
        let unconfigured = GoogleDriveClient.BundledOAuthConfiguration(clientID: nil, clientSecret: nil)
        let googleWC = CloudDriveWindowController(bundledGoogleOAuthConfig: unconfigured)
        defer { googleWC.close() }
        googleWC.setSectionsExpandedForTesting(googleCustomOAuth: true, googleManual: true, advanced: true)
        let googleContent = try #require(googleWC.window?.contentView)
        googleContent.layoutSubtreeIfNeeded()
        assertStackedButtonsNonOverlapping(googleWC.disclosureAndGuideButtonsForTesting, in: googleContent)

        // 3. 123Pan provider (collapsed and expanded)
        googleWC.selectProviderForTesting(.cloud123)
        googleContent.layoutSubtreeIfNeeded()
        assertStackedButtonsNonOverlapping(googleWC.disclosureAndGuideButtonsForTesting, in: googleContent)

        googleWC.setSectionsExpandedForTesting(panManual: true, advanced: true)
        googleContent.layoutSubtreeIfNeeded()
        assertStackedButtonsNonOverlapping(googleWC.disclosureAndGuideButtonsForTesting, in: googleContent)

        // 3b. Dropbox OAuth provider targets
        googleWC.selectProviderForTesting(.dropbox)
        googleContent.layoutSubtreeIfNeeded()
        assertStackedButtonsNonOverlapping(googleWC.disclosureAndGuideButtonsForTesting, in: googleContent)
        let copyRect = googleWC.oauthCopyRedirectURIButtonForTesting.convert(
            googleWC.oauthCopyRedirectURIButtonForTesting.bounds,
            to: googleContent
        )
        #expect(copyRect.width >= DesignTokens.minPointerTarget)
        #expect(copyRect.height >= DesignTokens.minPointerTarget)

        // 4. Color picker radio group & 24x24pt GotooHoverButton swatches
        let stack = googleWC.colorPickerStackForTesting
        #expect(stack.accessibilityRole() == .radioGroup)
        #expect(stack.accessibilityLabel() == GotooL10n.text("cloud.color.label", defaultValue: "Location Color"))
        #expect(stack.spacing >= DesignTokens.compactControlGap)
        #expect(stack.frame.height >= DesignTokens.minPointerTarget)

        let colorItems = googleWC.colorPickerButtonsForTesting
        #expect(colorItems.count == LocationColorPalette.options.count + 1)
        let swatchFrames = colorItems.map { $0.button.convert($0.button.bounds, to: googleContent) }
        for frame in swatchFrames {
            #expect(frame.width >= DesignTokens.minPointerTarget)
            #expect(frame.height >= DesignTokens.minPointerTarget)
        }
        for i in 1..<swatchFrames.count {
            #expect(!swatchFrames[i - 1].intersects(swatchFrames[i]))
            #expect(swatchFrames[i].minX >= swatchFrames[i - 1].maxX - 0.5)
        }

        let selectedValue = GotooL10n.text("cloud.accessibility.selected", defaultValue: "Selected")
        let unselectedValue = GotooL10n.text("cloud.accessibility.unselected", defaultValue: "Not Selected")
        let firstHex = try #require(LocationColorPalette.options.first?.hex)
        googleWC.selectColorForTesting(firstHex)
        for item in colorItems {
            let label = item.button.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!label.isEmpty)
            if let hex = item.hex {
                let hoverBtn = try #require(item.button as? GotooHoverButton)
                let expectedMatch = (hex.caseInsensitiveCompare(firstHex) == .orderedSame)
                #expect(hoverBtn.state == (expectedMatch ? .on : .off))
                #expect(hoverBtn.tagSelectionState == (expectedMatch ? .on : .off))
                #expect((hoverBtn.accessibilityValue() as? String) == (expectedMatch ? selectedValue : unselectedValue))
            }
        }
    }

    private struct SRGBColor {
        let r: Double
        let g: Double
        let b: Double
        let a: Double

        init(r: Double, g: Double, b: Double, a: Double = 1.0) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }

        init(_ color: NSColor) {
            let srgb = color.usingColorSpace(.sRGB) ?? color
            self.r = Double(srgb.redComponent)
            self.g = Double(srgb.greenComponent)
            self.b = Double(srgb.blueComponent)
            self.a = Double(srgb.alphaComponent)
        }

        func blended(over bg: SRGBColor) -> SRGBColor {
            guard a < 1.0 else { return self }
            return SRGBColor(
                r: r * a + bg.r * (1.0 - a),
                g: g * a + bg.g * (1.0 - a),
                b: b * a + bg.b * (1.0 - a),
                a: 1.0
            )
        }

        func mixed(weight: Double, with other: SRGBColor) -> SRGBColor {
            SRGBColor(
                r: r * weight + other.r * (1.0 - weight),
                g: g * weight + other.g * (1.0 - weight),
                b: b * weight + other.b * (1.0 - weight),
                a: a * weight + other.a * (1.0 - weight)
            )
        }

        private var relativeLuminance: Double {
            func linear(_ v: Double) -> Double {
                v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrastRatio(over bg: SRGBColor) -> Double {
            let fg = blended(over: bg)
            let l1 = fg.relativeLuminance
            let l2 = bg.relativeLuminance
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
    }

    private func extractCSSBlock(from css: String, after marker: String) throws -> String {
        let markerRange = try #require(css.range(of: marker))
        let openBrace = try #require(css[markerRange.lowerBound...].firstIndex(of: "{"))
        var depth = 0
        var index = openBrace
        while index < css.endIndex {
            let ch = css[index]
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    let bodyStart = css.index(after: openBrace)
                    return String(css[bodyStart..<index])
                }
            }
            index = css.index(after: index)
        }
        Issue.record("Unclosed CSS block for marker: \(marker)")
        return ""
    }

    private func parseCSSDeclarations(in block: String) -> [String: String] {
        var stripped = block
        while let start = stripped.range(of: "/*"), let end = stripped.range(of: "*/", range: start.upperBound..<stripped.endIndex) {
            stripped.removeSubrange(start.lowerBound..<end.upperBound)
        }
        var result: [String: String] = [:]
        for rawStatement in stripped.split(separator: ";") {
            let trimmed = rawStatement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private func cssFallbackValue(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("var("), trimmed.hasSuffix(")"), let comma = trimmed.firstIndex(of: ",") else {
            return trimmed
        }
        let start = trimmed.index(after: comma)
        let end = trimmed.index(before: trimmed.endIndex)
        return trimmed[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseCSSColor(_ rawValue: String) throws -> SRGBColor {
        let value = cssFallbackValue(rawValue)
        if value.hasPrefix("#") {
            let hex = String(value.dropFirst())
            #expect(hex.count == 6 || hex.count == 8)
            let num = try #require(UInt64(hex, radix: 16))
            if hex.count == 6 {
                return SRGBColor(
                    r: Double((num >> 16) & 0xFF) / 255.0,
                    g: Double((num >> 8) & 0xFF) / 255.0,
                    b: Double(num & 0xFF) / 255.0
                )
            }
            return SRGBColor(
                r: Double((num >> 24) & 0xFF) / 255.0,
                g: Double((num >> 16) & 0xFF) / 255.0,
                b: Double((num >> 8) & 0xFF) / 255.0,
                a: Double(num & 0xFF) / 255.0
            )
        }
        if value.hasPrefix("rgba(") && value.hasSuffix(")") {
            let inner = value.dropFirst(5).dropLast()
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(parts.count == 4)
            let r = try #require(Double(parts[0])) / 255.0
            let g = try #require(Double(parts[1])) / 255.0
            let b = try #require(Double(parts[2])) / 255.0
            let a = try #require(Double(parts[3]))
            return SRGBColor(r: r, g: g, b: b, a: a)
        }
        Issue.record("Unsupported CSS color format: \(value)")
        return SRGBColor(r: 0, g: 0, b: 0)
    }

    private func parseColorMixWeight(_ rawValue: String, targetToken: String) throws -> Double {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(trimmed.hasPrefix("color-mix(in srgb,"))
        #expect(trimmed.contains(targetToken))
        let pattern = try NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)%"#)
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let match = try #require(pattern.firstMatch(in: trimmed, range: nsRange))
        let pctRange = try #require(Range(match.range(at: 1), in: trimmed))
        let pct = try #require(Double(trimmed[pctRange]))
        return pct / 100.0
    }

    private func parseCSSPixels(_ rawValue: String?) throws -> Double {
        var value = try #require(rawValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("var("), value.hasSuffix(")"),
            let commaIndex = value.firstIndex(of: ",")
        {
            let fallbackStart = value.index(after: commaIndex)
            let fallbackEnd = value.index(before: value.endIndex)
            value = String(value[fallbackStart..<fallbackEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if value.hasPrefix("max("), value.hasSuffix(")"),
            let commaIndex = value.firstIndex(of: ",")
        {
            let floorStart = value.index(value.startIndex, offsetBy: 4)
            value = String(value[floorStart..<commaIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(value.hasSuffix("px"))
        return try #require(Double(value.dropLast(2)))
    }

    @Test("Soulver calculator CSS tokens pass WCAG 2.2 AA 4.5:1 contrast and 24x24px capsule target sizes")
    func soulverCalculatorCSSContrastAndTargetSizes() throws {
        let cssURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GotooCore/BuiltInPlugins/soulver-calculator/ui/style.css")
        let css = try String(contentsOf: cssURL, encoding: .utf8)

        let lightVars = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: ":root {"))
        let mediaDarkOuter = try extractCSSBlock(from: css, after: "@media (prefers-color-scheme: dark) {")
        let mediaDarkVars = parseCSSDeclarations(
            in: try extractCSSBlock(from: mediaDarkOuter, after: ":root:not([data-theme=\"light\"]):not([data-gotoo-theme=\"light\"]) {")
        )
        let attrDarkVars = parseCSSDeclarations(
            in: try extractCSSBlock(from: css, after: ":root[data-theme=\"dark\"],\n:root[data-gotoo-theme=\"dark\"] {")
        )
        let hcLightVars = parseCSSDeclarations(
            in: try extractCSSBlock(from: css, after: ":root[data-contrast=\"high\"],\n:root[data-gotoo-contrast=\"high\"] {")
        )
        let hcDarkVars = parseCSSDeclarations(
            in: try extractCSSBlock(from: css, after: ":root[data-theme=\"dark\"][data-contrast=\"high\"],")
        )

        #expect(mediaDarkVars == attrDarkVars)

        let lightAccentTextWeight = try parseColorMixWeight(try #require(lightVars["--calc-accent-text"]), targetToken: "#000000")
        let lightSoftAlpha = try parseColorMixWeight(try #require(lightVars["--calc-accent-soft"]), targetToken: "transparent")
        let lightSoftHoverAlpha = try parseColorMixWeight(try #require(lightVars["--calc-accent-soft-hover"]), targetToken: "transparent")

        let darkAccentTextWeight = try parseColorMixWeight(try #require(attrDarkVars["--calc-accent-text"]), targetToken: "#ffffff")
        let darkSoftAlpha = try parseColorMixWeight(try #require(attrDarkVars["--calc-accent-soft"]), targetToken: "transparent")
        let darkSoftHoverAlpha = try parseColorMixWeight(try #require(attrDarkVars["--calc-accent-soft-hover"]), targetToken: "transparent")

        let black = SRGBColor(r: 0, g: 0, b: 0)
        let white = SRGBColor(r: 1, g: 1, b: 1)

        struct ThemePalette {
            let canvas: SRGBColor
            let surface: SRGBColor
            let toolbar: SRGBColor
            let raised: SRGBColor
            let accent: SRGBColor
            let accentFg: SRGBColor
        }

        let lightFallback = ThemePalette(
            canvas: try parseCSSColor(try #require(lightVars["--calc-canvas"])),
            surface: try parseCSSColor(try #require(lightVars["--calc-answer-bg"])),
            toolbar: try parseCSSColor(try #require(lightVars["--calc-toolbar-bg"])),
            raised: try parseCSSColor(try #require(lightVars["--calc-surface-raised"])),
            accent: try parseCSSColor(try #require(lightVars["--calc-accent"])),
            accentFg: try parseCSSColor(try #require(lightVars["--calc-accent-fg"]))
        )
        var lightPalettes = [lightFallback]
        lightPalettes.append(
            contentsOf: ThemePreset.allCases.map { preset in
                let theme = ResolvedTheme.resolve(preset: preset, isDark: false)
                return ThemePalette(
                    canvas: SRGBColor(theme.canvasBackground),
                    surface: SRGBColor(theme.surfaceBackground),
                    toolbar: SRGBColor(theme.surfaceBackground),
                    raised: SRGBColor(theme.surfaceRaised),
                    accent: SRGBColor(theme.accent),
                    accentFg: SRGBColor(theme.accentForeground)
                )
            }
        )

        let lightPillBg = try parseCSSColor(try #require(lightVars["--calc-pill-bg"]))
        let lightSuccess = try parseCSSColor(try #require(lightVars["--calc-success"]))
        let lightLineRefBgRaw = try parseCSSColor(try #require(lightVars["--calc-tok-lineref-bg"]))
        #expect(lightSuccess.contrastRatio(over: lightPillBg) >= 4.5)
        for palette in lightPalettes {
            let lineRefBg = lightLineRefBgRaw.blended(over: palette.canvas)
            #expect(try parseCSSColor(try #require(lightVars["--calc-gutter-fg"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-gutter-active"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-placeholder"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-tok-number"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-tok-percent"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-tok-lineref-fg"])).contrastRatio(over: lineRefBg) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-tok-comment"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-answer-var"])).contrastRatio(over: palette.surface) >= 4.5)
            #expect(lightSuccess.contrastRatio(over: palette.surface) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-pill-label"])).contrastRatio(over: lightPillBg) >= 4.5)
            #expect(try parseCSSColor(try #require(lightVars["--calc-ink-tertiary"])).contrastRatio(over: palette.toolbar) >= 4.5)
            #expect(palette.accentFg.contrastRatio(over: palette.accent) >= 4.5)

            let accentText = palette.accent.mixed(weight: lightAccentTextWeight, with: black)
            let softBg = SRGBColor(r: palette.accent.r, g: palette.accent.g, b: palette.accent.b, a: lightSoftAlpha).blended(over: palette.toolbar)
            let softHoverBg = SRGBColor(r: palette.accent.r, g: palette.accent.g, b: palette.accent.b, a: lightSoftHoverAlpha).blended(over: palette.toolbar)
            #expect(accentText.contrastRatio(over: softBg) >= 4.5)
            #expect(accentText.contrastRatio(over: softHoverBg) >= 4.5)
            #expect(try parseCSSColor(try #require(hcLightVars["--calc-gutter-fg"])).contrastRatio(over: palette.canvas) >= 7.0)
        }

        let darkFallback = ThemePalette(
            canvas: try parseCSSColor(try #require(attrDarkVars["--calc-canvas"])),
            surface: try parseCSSColor(try #require(attrDarkVars["--calc-answer-bg"])),
            toolbar: try parseCSSColor(try #require(attrDarkVars["--calc-toolbar-bg"])),
            raised: try parseCSSColor(try #require(attrDarkVars["--calc-surface-raised"])),
            accent: try parseCSSColor(try #require(attrDarkVars["--calc-accent"])),
            accentFg: try parseCSSColor(try #require(attrDarkVars["--calc-accent-fg"]))
        )
        var darkPalettes = [darkFallback]
        darkPalettes.append(
            contentsOf: ThemePreset.allCases.map { preset in
                let theme = ResolvedTheme.resolve(preset: preset, isDark: true)
                return ThemePalette(
                    canvas: SRGBColor(theme.canvasBackground),
                    surface: SRGBColor(theme.surfaceBackground),
                    toolbar: SRGBColor(theme.surfaceBackground),
                    raised: SRGBColor(theme.surfaceRaised),
                    accent: SRGBColor(theme.accent),
                    accentFg: SRGBColor(theme.accentForeground)
                )
            }
        )

        for palette in darkPalettes {
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-gutter-fg"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-gutter-active"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-placeholder"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-tok-comment"])).contrastRatio(over: palette.canvas) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-answer-var"])).contrastRatio(over: palette.surface) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-pill-label"])).contrastRatio(over: palette.raised) >= 4.5)
            #expect(try parseCSSColor(try #require(attrDarkVars["--calc-ink-tertiary"])).contrastRatio(over: palette.toolbar) >= 4.5)
            #expect(palette.accentFg.contrastRatio(over: palette.accent) >= 4.5)

            let accentText = palette.accent.mixed(weight: darkAccentTextWeight, with: white)
            let softBg = SRGBColor(r: palette.accent.r, g: palette.accent.g, b: palette.accent.b, a: darkSoftAlpha).blended(over: palette.toolbar)
            let softHoverBg = SRGBColor(r: palette.accent.r, g: palette.accent.g, b: palette.accent.b, a: darkSoftHoverAlpha).blended(over: palette.toolbar)
            let toastSoftBg = SRGBColor(r: palette.accent.r, g: palette.accent.g, b: palette.accent.b, a: darkSoftAlpha).blended(over: palette.raised)
            #expect(accentText.contrastRatio(over: softBg) >= 4.5)
            #expect(accentText.contrastRatio(over: softHoverBg) >= 4.5)
            #expect(accentText.contrastRatio(over: toastSoftBg) >= 4.5)
            #expect(try parseCSSColor(try #require(hcDarkVars["--calc-gutter-fg"])).contrastRatio(over: palette.canvas) >= 7.0)
        }

        let saveBtn = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.save-btn {"))
        let toastAction = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.toast-action {"))
        #expect(saveBtn["color"] == "var(--calc-accent-text)")
        #expect(toastAction["color"] == "var(--calc-accent-text)")
        #expect(toastAction["display"] == "inline-flex")
        #expect(toastAction["align-items"] == "center")
        #expect(toastAction["justify-content"] == "center")
        #expect(try parseCSSPixels(toastAction["min-width"]) >= 24)
        #expect(try parseCSSPixels(toastAction["min-height"]) >= 24)
        if let fixedHeight = toastAction["height"] {
            #expect(try parseCSSPixels(fixedHeight) >= 24)
        }

        let bannerBtn = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.banner-btn {"))
        #expect(try parseCSSPixels(bannerBtn["min-width"]) >= 24)
        #expect(try parseCSSPixels(bannerBtn["min-height"]) >= 24)
        if let fixedHeight = bannerBtn["height"] {
            #expect(try parseCSSPixels(fixedHeight) >= 24)
        }

        let toastClose = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.toast-close {"))
        #expect(try parseCSSPixels(toastClose["min-width"] ?? toastClose["width"]) >= 24)
        #expect(try parseCSSPixels(toastClose["min-height"] ?? toastClose["height"]) >= 24)
        if let fixedWidth = toastClose["width"] {
            #expect(try parseCSSPixels(fixedWidth) >= 24)
        }
        if let fixedHeight = toastClose["height"] {
            #expect(try parseCSSPixels(fixedHeight) >= 24)
        }

        let editorFocusVisible = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.editor-input:focus-visible {"))
        let editorOutline = try #require(editorFocusVisible["outline"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!editorOutline.isEmpty)
        #expect(editorOutline.lowercased() != "none")
        #expect(editorOutline.contains("var(--calc-accent)"))
        #expect(editorFocusVisible["outline-offset"] == "-1.5px")

        let totalModeBtn = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.total-mode-btn {"))
        #expect(try parseCSSPixels(totalModeBtn["min-width"]) >= 24)
        #expect(try parseCSSPixels(totalModeBtn["min-height"]) >= 24)
        if let fixedHeight = totalModeBtn["height"] {
            #expect(try parseCSSPixels(fixedHeight) >= 24)
        }

        let totalValueBtn = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.total-value-btn {"))
        #expect(try parseCSSPixels(totalValueBtn["min-width"]) >= 24)
        #expect(try parseCSSPixels(totalValueBtn["min-height"]) >= 24)
        #expect(totalValueBtn["justify-content"] == "center")
        #expect(totalValueBtn["flex"] == "0 1 auto")
        #expect(totalValueBtn["max-width"] == "100%")
        if let fixedHeight = totalValueBtn["height"] {
            #expect(try parseCSSPixels(fixedHeight) >= 24)
        }

        let iconOnlyCapsule = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n.app-shell.tier-icon-only .total-capsule {"))
        #expect(try parseCSSPixels(iconOnlyCapsule["min-height"]) >= 30)
    }

    @MainActor
    @Test("GhostDiffRowCell sets descriptive checkbox accessibility labels and overwrites stale labels on reuse")
    func ghostDiffCheckboxAccessibilityLabelsAndReuse() throws {
        _ = NSApplication.shared
        let moveOp = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/report-q1.pdf"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/report-q1.pdf"),
            rationale: "归档报告",
            hasConflict: false,
            isApproved: true
        )
        let conflictRenameOp = AIFileOperation(
            kind: .rename,
            sourceURL: URL(fileURLWithPath: "/tmp/old-notes.txt"),
            destinationURL: URL(fileURLWithPath: "/tmp/new-notes.txt"),
            rationale: "统一命名",
            hasConflict: true,
            isApproved: false
        )
        let mkdirOp = AIFileOperation(
            kind: .createDirectory,
            sourceURL: nil,
            destinationURL: URL(fileURLWithPath: "/tmp/Invoices-2026"),
            rationale: "创建分类目录",
            hasConflict: false,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理计划",
            summary: "3 项文件操作",
            providerName: "Test",
            operations: [moveOp, conflictRenameOp, mkdirOp]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }
        diffWC.window?.contentView?.layoutSubtreeIfNeeded()

        let tables: [NSTableView] = findViews(in: diffWC.window?.contentView)
        let table = try #require(tables.first)
        let conflictToken = GotooL10n.text("ghostDiff.row.conflictStatus", defaultValue: "Conflict")

        let row0 = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? GhostDiffRowCell)
        let check0 = try #require((findViews(in: row0) as [GotooCheckBox]).first)
        let label0 = try #require(check0.accessibilityLabel())
        #expect(label0.contains(moveOp.kind.displayName))
        #expect(label0.contains("report-q1.pdf"))
        #expect(!label0.contains(conflictToken))

        let row1 = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? GhostDiffRowCell)
        let check1 = try #require((findViews(in: row1) as [GotooCheckBox]).first)
        let label1 = try #require(check1.accessibilityLabel())
        #expect(label1.contains(conflictRenameOp.kind.displayName))
        #expect(label1.contains("old-notes.txt"))
        #expect(label1.contains("new-notes.txt"))
        #expect(label1.contains(conflictToken))

        let row2 = try #require(table.view(atColumn: 0, row: 2, makeIfNecessary: true) as? GhostDiffRowCell)
        let check2 = try #require((findViews(in: row2) as [GotooCheckBox]).first)
        let label2 = try #require(check2.accessibilityLabel())
        #expect(label2.contains(mkdirOp.kind.displayName))
        #expect(label2.contains("Invoices-2026"))
        #expect(!label2.contains(conflictToken))

        // Reusing an existing cell must overwrite its checkbox label so stale filenames and conflict flags are never spoken
        row1.configure(
            op: moveOp,
            rowIndex: 0,
            isLastRow: false,
            target: nil,
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        )
        let reusedLabel = try #require(check1.accessibilityLabel())
        #expect(reusedLabel.contains(moveOp.kind.displayName))
        #expect(reusedLabel.contains("report-q1.pdf"))
        #expect(!reusedLabel.contains("old-notes.txt"))
        #expect(!reusedLabel.contains(conflictToken))
    }

    @MainActor
    @Test("GhostDiffWindowController labels operation table, provides confidence context, and hides decorative row icons")
    func ghostDiffTableAndRowAccessibilityPrimitives() throws {
        _ = NSApplication.shared
        let highConfOp = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/quarterly.pdf"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/quarterly.pdf"),
            rationale: "归档报告",
            confidence: 0.92,
            hasConflict: false,
            isApproved: true
        )
        let lowConfOp = AIFileOperation(
            kind: .rename,
            sourceURL: URL(fileURLWithPath: "/tmp/draft.txt"),
            destinationURL: URL(fileURLWithPath: "/tmp/final.txt"),
            rationale: "重命名草稿",
            confidence: 0.65,
            hasConflict: false,
            isApproved: false
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理计划",
            summary: "2 项文件操作",
            providerName: "Test",
            operations: [highConfOp, lowConfOp]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }
        diffWC.window?.contentView?.layoutSubtreeIfNeeded()

        let table = diffWC.tableForTesting
        let tableLabel = try #require(table.accessibilityLabel())
        let tableHelp = try #require(table.accessibilityHelp())
        #expect(!tableLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(!tableHelp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let row0 = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? GhostDiffRowCell)
        #expect(!row0.iconViewForTesting.isAccessibilityElement())
        #expect(row0.confidenceLabelForTesting.stringValue == "92%")
        let confLabel0 = try #require(row0.confidenceLabelForTesting.accessibilityLabel())
        #expect(confLabel0.contains("92%"))
        #expect(confLabel0 != "92%")

        // Reusing the cell must update confidence accessibility context and keep iconView hidden
        row0.configure(
            op: lowConfOp,
            rowIndex: 1,
            isLastRow: true,
            target: nil,
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        )
        #expect(!row0.iconViewForTesting.isAccessibilityElement())
        #expect(row0.confidenceLabelForTesting.stringValue == "65%")
        let confLabelReused = try #require(row0.confidenceLabelForTesting.accessibilityLabel())
        #expect(confLabelReused.contains("65%"))
        #expect(!confLabelReused.contains("92%"))
        #expect(confLabelReused != "65%")
    }

    @MainActor
    @Test("Miller column resize handle meets 24pt minimum target width while preserving 0.5pt hairline")
    func millerColumnResizeHandleTargetSize() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-miller-target-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("sample.txt"))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 340))
        colView.disableLiveQuickLookView = true
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        #expect(MillerColumnResizeHandleView.hitWidth >= DesignTokens.minPointerTarget)
        let handleFrame = try #require(colView.columnResizeHandleFrameForTesting(at: 0))
        let hairlineFrame = try #require(colView.columnRightHairlineFrameForTesting(at: 0))
        #expect(handleFrame.width >= DesignTokens.minPointerTarget)
        #expect(handleFrame.height >= DesignTokens.minPointerTarget)
        #expect(abs(hairlineFrame.width - DesignTokens.strokeHairline) <= 0.01)
    }

    @MainActor
    @Test("WorkspacePopoverController searchClearBtn and WorkspaceRowView actions meet 24x24pt with 4pt gaps")
    func workspaceSwitcherTargetSizesAndGaps() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let hub = ProjectHub(name: "Release Hub")
        let ws = SavedWorkspace(name: "Release", tabs: [], iconName: "folder.fill", linkedHubID: hub.id)
        state.updateSettings {
            $0.projectHubs = [hub]
            $0.workspaces = [ws]
            $0.activeWorkspaceID = ws.id
        }

        let popover = WorkspacePopoverController()
        popover.reloadData()
        popover.applySearchQuery("Rel")
        popover.view.layoutSubtreeIfNeeded()

        let clearBtn = popover.searchClearButtonForTesting
        #expect(clearBtn.isHidden == false)
        #expect(clearBtn.frame.width >= DesignTokens.minPointerTargetSize)
        #expect(clearBtn.frame.height >= DesignTokens.minPointerTargetSize)

        let row = try #require(popover.rowViewsForTesting.first)
        row.setKeyboardHighlighted(true)
        row.layoutSubtreeIfNeeded()

        let hubFrame = row.hubButtonForTesting.frame
        let editFrame = row.editButtonForTesting.frame
        let deleteFrame = row.deleteButtonForTesting.frame
        for frame in [hubFrame, editFrame, deleteFrame] {
            #expect(frame.width >= DesignTokens.minPointerTargetSize)
            #expect(frame.height >= DesignTokens.minPointerTargetSize)
        }
        #expect(editFrame.minX - hubFrame.maxX >= DesignTokens.compactControlGap)
        #expect(deleteFrame.minX - editFrame.maxX >= DesignTokens.compactControlGap)
    }

    @MainActor
    @Test("WorkspacePopoverController conforms to TextScaleResponsive and renders without label clipping at 200% text scale")
    func workspacePopoverScalesCleanlyAt200Percent() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let prevScale = state.settings.textScale
        defer {
            state.updateSettings { $0 = origSettings }
            AppState.shared.applyTextScale(prevScale)
        }

        let ws1 = SavedWorkspace(name: "Alpha Workspace", tabs: [], iconName: "folder.fill")
        let ws2 = SavedWorkspace(name: "Beta Workspace", tabs: [], iconName: "terminal.fill")
        state.updateSettings {
            $0.workspaces = [ws1, ws2]
            $0.activeWorkspaceID = ws1.id
        }

        let popover = WorkspacePopoverController()
        let isResponsive = (popover as AnyObject) is any TextScaleResponsive
        #expect(isResponsive == true)

        AppState.shared.applyTextScale(1.0)
        popover.reloadData()
        popover.openCreateFormForTesting()
        popover.view.layoutSubtreeIfNeeded()
        let widthAt100 = popover.view.bounds.width
        let heightAt100 = popover.view.bounds.height

        AppState.shared.applyTextScale(2.0)
        popover.applyTextScale()
        popover.view.layoutSubtreeIfNeeded()

        let boundsAt200 = popover.view.bounds
        #expect(boundsAt200.width > widthAt100)
        #expect(boundsAt200.height > heightAt100)

        let labelsToCheck: [NSTextField] = [
            popover.activeTitleLabelForTesting,
            popover.activeSubtitleLabelForTesting,
            popover.formHeaderLabelForTesting,
            popover.formHintLabelForTesting,
            popover.keyboardHintsLabelForTesting,
        ]
        for label in labelsToCheck where !label.isHidden {
            let neededH = ceil(label.intrinsicContentSize.height)
            #expect(label.frame.height + 0.5 >= neededH)
        }

        let row = try #require(popover.rowViewsForTesting.first)
        row.layoutSubtreeIfNeeded()
        #expect(row.titleLabelForTesting.frame.height + 0.5 >= ceil(row.titleLabelForTesting.intrinsicContentSize.height))
        #expect(row.subtitleLabelForTesting.frame.height + 0.5 >= ceil(row.subtitleLabelForTesting.intrinsicContentSize.height))

        // Icon choice buttons remain >= 24x24pt and inside formCard at 200% scale
        let formBounds = popover.formCardForTesting.bounds
        for btn in popover.iconChoiceButtonsForTesting {
            #expect(btn.frame.width >= DesignTokens.minPointerTargetSize)
            #expect(btn.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(btn.frame.minX >= 0)
            #expect(btn.frame.maxX <= formBounds.width)
            #expect(btn.frame.minY >= 0)
            #expect(btn.frame.maxY <= formBounds.height)
        }
    }

    @Test("PluginBridgeHandler theme payload chip and accessible border tokens meet WCAG 2.2 AA/AAA across all themes")
    func pluginBridgeChipAndControlBorderContrast() throws {
        let settings = UserSettings()
        let chipPairs: [(fgKey: String, bgKey: String)] = [
            ("chipAccentFg", "chipAccentBg"),
            ("chipDangerFg", "chipDangerBg"),
            ("chipWarningFg", "chipWarningBg"),
            ("chipSuccessFg", "chipSuccessBg"),
        ]

        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    let theme = ResolvedTheme.resolve(
                        preset: preset,
                        isDark: isDark,
                        increasedContrast: increasedContrast
                    )
                    let payload = PluginBridgeHandler.makeThemePayload(
                        theme: theme,
                        settings: settings,
                        reduceMotion: false
                    )
                    let colors = try #require(payload["colors"] as? [String: String])

                    // Backward compatibility for existing tokens
                    #expect(colors["hairline"]?.isEmpty == false)
                    #expect(colors["controlBorder"]?.isEmpty == false)
                    #expect(colors["accent"]?.isEmpty == false)
                    #expect(colors["danger"]?.isEmpty == false)
                    #expect(colors["warning"]?.isEmpty == false)
                    #expect(colors["success"]?.isEmpty == false)

                    let surfaces = [
                        SRGBColor(theme.surfaceRaised),
                        SRGBColor(theme.surfaceBackground),
                        SRGBColor(theme.canvasBackground),
                    ]
                    let minimumTextRatio: Double = increasedContrast ? 7.0 : 4.5

                    for pair in chipPairs {
                        let fg = try parseCSSColor(try #require(colors[pair.fgKey]))
                        let bg = try parseCSSColor(try #require(colors[pair.bgKey]))
                        for surface in surfaces {
                            let effectiveSurface = bg.blended(over: surface)
                            #expect(fg.contrastRatio(over: effectiveSurface) >= minimumTextRatio)
                        }
                    }

                    if increasedContrast {
                        let accessibleBorder = try parseCSSColor(try #require(colors["controlBorderAccessible"]))
                        for surface in surfaces {
                            #expect(accessibleBorder.contrastRatio(over: surface) >= 3.0)
                        }
                    } else {
                        #expect(colors["controlBorderAccessible"]?.isEmpty == false)
                    }
                }
            }
        }
    }

    @Test("Built-in ai-agents and dev-packages CSS fallbacks and prefers-contrast rules meet WCAG 2.2 AA/AAA")
    func builtInDevPluginsCSSContrastFallbacksAndPrefersContrast() throws {
        let specs: [(dir: String, prefix: String, interactiveSelectors: [String])] = [
            ("ai-agents", "agent", [".tool-btn", ".mini-btn", ".group-tab", ".share-select"]),
            ("dev-packages", "pkg", [".search-input", ".tool-btn", ".chip-btn"]),
        ]
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let lightSurfaces = [
            try parseCSSColor("#FFFFFF"),
            try parseCSSColor("#F7F7F8"),
        ]
        let darkSurfaces = [
            try parseCSSColor("#20242A"),
            try parseCSSColor("#282D35"),
            try parseCSSColor("#383431"),
        ]
        let tones = ["accent", "danger", "warning", "success"]

        for spec in specs {
            let cssURL = repoRoot.appendingPathComponent("Sources/GotooCore/BuiltInPlugins/\(spec.dir)/ui/style.css")
            let css = try String(contentsOf: cssURL, encoding: .utf8)

            let lightVars = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: ":root {"))
            let mediaDarkOuter = try extractCSSBlock(from: css, after: "@media (prefers-color-scheme: dark) {")
            let mediaDarkVars = parseCSSDeclarations(
                in: try extractCSSBlock(from: mediaDarkOuter, after: ":root:not([data-gotoo-theme=\"light\"]) {")
            )
            let attrDarkVars = parseCSSDeclarations(
                in: try extractCSSBlock(from: css, after: ":root[data-gotoo-theme=\"dark\"] {")
            )
            let hcLightVars = parseCSSDeclarations(
                in: try extractCSSBlock(from: css, after: ":root[data-gotoo-contrast=\"high\"] {")
            )
            let hcDarkVars = parseCSSDeclarations(
                in: try extractCSSBlock(from: css, after: ":root[data-gotoo-theme=\"dark\"][data-gotoo-contrast=\"high\"] {")
            )
            let prefersContrastOuter = try extractCSSBlock(from: css, after: "@media (prefers-contrast: more) {")
            let prefersContrastLightVars = parseCSSDeclarations(
                in: try extractCSSBlock(from: prefersContrastOuter, after: ":root:not([data-gotoo-contrast=\"normal\"]) {")
            )
            let prefersContrastDarkVars = parseCSSDeclarations(
                in: try extractCSSBlock(
                    from: prefersContrastOuter,
                    after: ":root[data-gotoo-theme=\"dark\"]:not([data-gotoo-contrast=\"normal\"]) {"
                )
            )

            #expect(mediaDarkVars == attrDarkVars)
            #expect(prefersContrastLightVars == hcLightVars)
            #expect(prefersContrastDarkVars == hcDarkVars)
            #expect(lightVars["--\(spec.prefix)-border-width"] == "0.5px")
            #expect(lightVars["--\(spec.prefix)-control-border-width"] == "0.5px")
            #expect(lightVars["--\(spec.prefix)-control-border"]?.contains("--gotoo-hairline") == true)
            #expect(attrDarkVars["--\(spec.prefix)-control-border"]?.contains("--gotoo-hairline") == true)
            #expect(hcLightVars["--\(spec.prefix)-control-border-width"] == "1px")
            #expect(hcLightVars["--\(spec.prefix)-control-border"]?.contains("--gotoo-control-border-accessible") == true)
            #expect(hcDarkVars["--\(spec.prefix)-control-border"]?.contains("--gotoo-control-border-accessible") == true)

            let lightTertiary = try parseCSSColor(try #require(lightVars["--\(spec.prefix)-ink-tertiary"]))
            let darkTertiary = try parseCSSColor(try #require(attrDarkVars["--\(spec.prefix)-ink-tertiary"]))
            for surface in lightSurfaces {
                #expect(lightTertiary.contrastRatio(over: surface) >= 4.5)
            }
            for surface in darkSurfaces {
                #expect(darkTertiary.contrastRatio(over: surface) >= 4.5)
            }

            let defaultLightBorder = try parseCSSColor(try #require(lightVars["--\(spec.prefix)-control-border"]))
            let defaultDarkBorder = try parseCSSColor(try #require(attrDarkVars["--\(spec.prefix)-control-border"]))
            let hcLightBorder = try parseCSSColor(try #require(hcLightVars["--\(spec.prefix)-control-border"]))
            let hcDarkBorder = try parseCSSColor(try #require(hcDarkVars["--\(spec.prefix)-control-border"]))
            for surface in lightSurfaces {
                #expect(defaultLightBorder.contrastRatio(over: surface) < 3.0)
                #expect(hcLightBorder.contrastRatio(over: surface) >= 3.0)
            }
            for surface in darkSurfaces {
                #expect(defaultDarkBorder.contrastRatio(over: surface) < 3.0)
                #expect(hcDarkBorder.contrastRatio(over: surface) >= 3.0)
            }

            for tone in tones {
                let lightFg = try parseCSSColor(try #require(lightVars["--\(spec.prefix)-chip-\(tone)-fg"]))
                let lightBg = try parseCSSColor(try #require(lightVars["--\(spec.prefix)-chip-\(tone)-bg"]))
                let hcLightFg = try parseCSSColor(try #require(hcLightVars["--\(spec.prefix)-chip-\(tone)-fg"]))
                for surface in lightSurfaces {
                    let effective = lightBg.blended(over: surface)
                    #expect(lightFg.contrastRatio(over: effective) >= 4.5)
                    #expect(hcLightFg.contrastRatio(over: effective) >= 7.0)
                }

                let darkFg = try parseCSSColor(try #require(attrDarkVars["--\(spec.prefix)-chip-\(tone)-fg"]))
                let darkBg = try parseCSSColor(try #require(attrDarkVars["--\(spec.prefix)-chip-\(tone)-bg"]))
                let hcDarkFg = try parseCSSColor(try #require(hcDarkVars["--\(spec.prefix)-chip-\(tone)-fg"]))
                for surface in darkSurfaces {
                    let effective = darkBg.blended(over: surface)
                    #expect(darkFg.contrastRatio(over: effective) >= 4.5)
                    #expect(hcDarkFg.contrastRatio(over: effective) >= 7.0)
                }
            }

            for selector in spec.interactiveSelectors {
                let decls = parseCSSDeclarations(in: try extractCSSBlock(from: css, after: "\n\(selector) {"))
                let border = try #require(decls["border"])
                #expect(border.contains("var(--\(spec.prefix)-control-border)"))
            }
        }
    }
}
