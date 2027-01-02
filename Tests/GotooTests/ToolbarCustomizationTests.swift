import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Toolbar Customization Tests", .serialized)
struct ToolbarCustomizationTests {

    @Test("ToolbarActionID catalog includes all 16 customizable actions and excludes locked switchers and search")
    func catalogCompletenessAndGuardrails() {
        let all = ToolbarActionID.allCases
        #expect(all.count == 16)

        let expected: Set<ToolbarActionID> = [
            .layout,
            .syncBrowsing,
            .stash,
            .share,
            .airDrop,
            .appearance,
            .newFolder,
            .moveToTrash,
            .rename,
            .compress,
            .quickLook,
            .getInfo,
            .connectServer,
            .showHiddenFiles,
            .newTab,
            .flatView,
        ]
        #expect(Set(all) == expected)
        #expect(ToolbarActionID.defaultOrder == [.layout, .syncBrowsing, .stash, .share, .appearance])

        let forbiddenRawIDs: Set<String> = ["plugin", "terminal", "preview", "search", "find", "inspector"]
        for action in all {
            #expect(action.rawValue.allSatisfy { $0.isASCII })
            #expect(!forbiddenRawIDs.contains(action.rawValue.lowercased()))
            #expect(!action.localizedTitle.isEmpty)
            #expect(!action.symbolName.isEmpty)
        }
    }

    @Test("UserSettings decodes missing, unknown, duplicated, and empty toolbarActionIDs safely")
    func userSettingsToolbarDecodingAndMutations() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // 1. Missing key falls back to defaultOrder
        let missingKeyData = Data("{}".utf8)
        let decodedDefault = try decoder.decode(UserSettings.self, from: missingKeyData)
        #expect(decodedDefault.toolbarActionIDs == ToolbarActionID.defaultOrder)

        // 2. Unknown and duplicate IDs are filtered and deduplicated preserving order
        let mixedJSON = #"{"toolbarActionIDs": ["newFolder", "unknownAction", "moveToTrash", "newFolder", "compress", "search"]}"#
        let decodedMixed = try decoder.decode(UserSettings.self, from: Data(mixedJSON.utf8))
        #expect(decodedMixed.toolbarActionIDs == [.newFolder, .moveToTrash, .compress])

        // 3. Explicit empty array is preserved
        let emptyJSON = #"{"toolbarActionIDs": []}"#
        let decodedEmpty = try decoder.decode(UserSettings.self, from: Data(emptyJSON.utf8))
        #expect(decodedEmpty.toolbarActionIDs.isEmpty)

        // 4. Non-empty array containing only unknown IDs falls back to defaultOrder
        let bogusJSON = #"{"toolbarActionIDs": ["bogusA", "bogusB"]}"#
        let decodedBogus = try decoder.decode(UserSettings.self, from: Data(bogusJSON.utf8))
        #expect(decodedBogus.toolbarActionIDs == ToolbarActionID.defaultOrder)

        // 5. Round-trip persistence and mutation helpers
        var settings = UserSettings()
        settings.removeToolbarAction(.share)
        settings.removeToolbarAction(.appearance)
        settings.addToolbarAction(.newFolder)
        settings.addToolbarAction(.newFolder)  // duplicate ignored
        settings.moveToolbarAction(from: settings.toolbarActionIDs.count - 1, to: 0)
        #expect(settings.toolbarActionIDs.first == .newFolder)
        #expect(!settings.toolbarActionIDs.contains(.share))

        let encoded = try encoder.encode(settings)
        let roundTripped = try decoder.decode(UserSettings.self, from: encoded)
        #expect(roundTripped.toolbarActionIDs == settings.toolbarActionIDs)

        settings.resetToolbarActionsToDefault()
        #expect(settings.toolbarActionIDs == ToolbarActionID.defaultOrder)
    }

    @Test("ToolbarActionLayoutPlan calculates dynamic tiers and spills excess actions cleanly")
    func dynamicLayoutPlanComputation() {
        let actions: [ToolbarActionID] = [
            .layout,
            .newFolder,
            .moveToTrash,
            .rename,
            .compress,
            .quickLook,
            .getInfo,
        ]

        // Wide enough for Tier 1 (segmented view mode + all 7 actions)
        let tier1 = ToolbarActionLayoutPlan.compute(
            availableWidth: 640,
            eligibleActionIDs: actions,
            viewModeSegWidth: 130,
            rightClusterReservedWidth: 68
        )
        #expect(tier1.tier == 1)
        #expect(tier1.usesCompactViewMode == false)
        #expect(tier1.visibleActionIDs == actions)
        #expect(tier1.overflowActionIDs.isEmpty)
        #expect(tier1.showsOverflowButton == false)

        // Medium width drops view mode to compact but keeps all 7 actions inline (Tier 2)
        let tier2 = ToolbarActionLayoutPlan.compute(
            availableWidth: 340,
            eligibleActionIDs: actions,
            viewModeSegWidth: 130,
            rightClusterReservedWidth: 68
        )
        #expect(tier2.tier == 2)
        #expect(tier2.usesCompactViewMode == true)
        #expect(tier2.visibleActionIDs == actions)
        #expect(tier2.overflowActionIDs.isEmpty)
        #expect(tier2.showsOverflowButton == false)

        // Compact width keeps leading actions visible and spills trailing actions into overflow (Tier 3)
        let tier3 = ToolbarActionLayoutPlan.compute(
            availableWidth: 250,
            eligibleActionIDs: actions,
            viewModeSegWidth: 130,
            rightClusterReservedWidth: 68
        )
        #expect(tier3.tier == 3)
        #expect(tier3.usesCompactViewMode == true)
        #expect(!tier3.visibleActionIDs.isEmpty)
        #expect(!tier3.overflowActionIDs.isEmpty)
        #expect(tier3.visibleActionIDs + tier3.overflowActionIDs == actions)
        #expect(tier3.showsOverflowButton == true)

        // Very narrow width collapses all optional actions into overflow (Tier 4)
        let tier4 = ToolbarActionLayoutPlan.compute(
            availableWidth: 140,
            eligibleActionIDs: actions,
            viewModeSegWidth: 130,
            rightClusterReservedWidth: 68
        )
        #expect(tier4.tier == 4)
        #expect(tier4.visibleActionIDs.isEmpty)
        #expect(tier4.overflowActionIDs == actions)
        #expect(tier4.showsOverflowButton == true)

        // Empty action list hides overflow button cleanly
        let emptyPlan = ToolbarActionLayoutPlan.compute(
            availableWidth: 420,
            eligibleActionIDs: [],
            viewModeSegWidth: 130,
            rightClusterReservedWidth: 68
        )
        #expect(emptyPlan.visibleActionIDs.isEmpty)
        #expect(emptyPlan.overflowActionIDs.isEmpty)
        #expect(emptyPlan.showsOverflowButton == false)
        #expect(emptyPlan.hasGroupBContent == false)
    }

    @MainActor
    @Test("ToolbarView layout avoids overlaps and locks top-right switchers across standard, compact, and 3-column split widths")
    func toolbarLayoutZeroOverlapAndLockedRightCluster() {
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1240, height: 720),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 680, width: 1240, height: 40))
        toolbar.hoverMenusEnabled = true
        toolbar.hoverCoordinator.bypassAppActiveCheckForTesting = true
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1240, height: 720))
        win.contentView?.addSubview(toolbar)
        defer { toolbar.dismissHoverMenus() }

        let allCustomActions = ToolbarActionID.allCases
        toolbar.setConfiguredActionIDs(allCustomActions)

        // Test two-column widths from wide desktop down to narrow compact window
        for width in [CGFloat(1240), CGFloat(900), CGFloat(720), CGFloat(560), CGFloat(420)] {
            toolbar.setColumnSplitMetrics(nil)
            toolbar.frame = NSRect(x: 0, y: 680, width: width, height: 40)
            toolbar.layoutSubtreeIfNeeded()

            // Locked right-panel switchers stay visible and right-anchored
            #expect(toolbar.previewButtonForTesting.isHidden == false)
            #expect(toolbar.terminalButtonForTesting.isHidden == false)
            #expect(toolbar.terminalButtonForTesting.frame.maxX <= toolbar.previewButtonForTesting.frame.minX)

            // Visible customized buttons + overflow + Group A stay to the left of Group C and right of navGroupBg (when width >= 560)
            var activeFrames: [NSRect] = [toolbar.sortButtonForTesting.frame]
            activeFrames.append(
                toolbar.viewModeSegForTesting.isHidden
                    ? toolbar.viewModeCompactButtonForTesting.frame
                    : toolbar.viewModeSegForTesting.frame
            )
            for action in toolbar.visibleActionIDsForTesting {
                let btn = toolbar.buttonForTesting(action)
                #expect(btn.isHidden == false)
                activeFrames.append(btn.frame)
            }
            if !toolbar.overflowButtonForTesting.isHidden {
                activeFrames.append(toolbar.overflowButtonForTesting.frame)
            }
            activeFrames.append(toolbar.terminalButtonForTesting.frame)
            activeFrames.append(toolbar.previewButtonForTesting.frame)

            let sortedFrames = activeFrames.sorted { $0.minX < $1.minX }
            for idx in 1..<sortedFrames.count {
                #expect(sortedFrames[idx - 1].maxX <= sortedFrames[idx].minX + 0.5)
            }
            if width >= 560 {
                #expect(toolbar.navGroupBgForTesting.frame.maxX <= sortedFrames[0].minX + 0.5)
            }
        }

        // Narrow width must spill excess customized buttons into overflowBtn and expose Customize Toolbar in overflow menu
        toolbar.frame = NSRect(x: 0, y: 680, width: 520, height: 40)
        toolbar.layoutSubtreeIfNeeded()
        #expect(toolbar.overflowButtonForTesting.isHidden == false)
        #expect(!toolbar.overflowActionIDsForTesting.isEmpty)

        toolbar.simulateHoverTriggerForTesting(.overflow, hovered: true, immediate: true)
        let overflowMenuItems = toolbar.hoverMenuItemsForTesting()
        #expect(overflowMenuItems.contains { $0.id == "overflow-customize-toolbar" })
        toolbar.dismissHoverMenus()

        // Three-column split metrics: center actions stay inside center column, right switchers stay in right column
        let splitMetrics = ColumnBarSplitMetrics(
            centerMinX: 224,
            centerMaxX: 780,
            rightMinX: 788,
            rightMaxX: 1020
        )
        toolbar.frame = NSRect(x: 0, y: 680, width: 1020, height: 40)
        toolbar.setColumnSplitMetrics(splitMetrics)
        toolbar.layoutSubtreeIfNeeded()

        #expect(toolbar.previewButtonForTesting.frame.maxX <= splitMetrics.rightMaxX! + 0.5)
        #expect(toolbar.terminalButtonForTesting.frame.minX >= splitMetrics.rightMinX! - 0.5)
        for action in toolbar.visibleActionIDsForTesting {
            let f = toolbar.buttonForTesting(action).frame
            #expect(f.minX >= toolbar.navGroupBgForTesting.frame.maxX - 0.5)
            #expect(f.maxX <= splitMetrics.centerMaxX + 0.5)
        }
    }

    @MainActor
    @Test("Custom file action buttons reflect selection enablement, live shortcut tooltips, and invoke handlers")
    func customFileActionEnablementAndCallbacks() {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1200, height: 40))
        toolbar.setConfiguredActionIDs([
            .newFolder,
            .moveToTrash,
            .rename,
            .compress,
            .quickLook,
            .getInfo,
            .connectServer,
            .showHiddenFiles,
            .newTab,
            .share,
        ])
        toolbar.layoutSubtreeIfNeeded()

        // Empty selection disables selection-dependent actions
        toolbar.setSelectionState(
            ToolbarSelectionState(
                canCreateFolder: true,
                canTrashSelection: false,
                canRenameSelection: false,
                canCompressSelection: false,
                canQuickLookSelection: false,
                canGetInfoSelection: true,
                canShareSelection: false,
                showHiddenFiles: false
            )
        )
        #expect(toolbar.buttonForTesting(.newFolder).isEnabled == true)
        #expect(toolbar.buttonForTesting(.moveToTrash).isEnabled == false)
        #expect(toolbar.buttonForTesting(.rename).isEnabled == false)
        #expect(toolbar.buttonForTesting(.compress).isEnabled == false)
        #expect(toolbar.buttonForTesting(.quickLook).isEnabled == false)
        #expect(toolbar.buttonForTesting(.share).isEnabled == false)
        #expect(toolbar.buttonForTesting(.showHiddenFiles).isToggledOn == false)

        // Single-item selection enables all actions and reflects showHiddenFiles toggle
        toolbar.setSelectionState(
            ToolbarSelectionState(
                canCreateFolder: true,
                canTrashSelection: true,
                canRenameSelection: true,
                canCompressSelection: true,
                canQuickLookSelection: true,
                canGetInfoSelection: true,
                canShareSelection: true,
                showHiddenFiles: true
            )
        )
        #expect(toolbar.buttonForTesting(.moveToTrash).isEnabled == true)
        #expect(toolbar.buttonForTesting(.rename).isEnabled == true)
        #expect(toolbar.buttonForTesting(.compress).isEnabled == true)
        #expect(toolbar.buttonForTesting(.quickLook).isEnabled == true)
        #expect(toolbar.buttonForTesting(.share).isEnabled == true)
        #expect(toolbar.buttonForTesting(.showHiddenFiles).isToggledOn == true)

        // Live shortcut tooltip check
        toolbar.refreshShortcutTooltips()
        let newFolderShortcut = AppState.shared.binding(for: .newFolder).displayString
        if !newFolderShortcut.isEmpty {
            #expect(toolbar.buttonForTesting(.newFolder).toolTip?.contains(newFolderShortcut) == true)
        }

        // Clicking every custom action invokes its handler
        var invoked: [ToolbarActionID] = []
        toolbar.onNewFolder = { invoked.append(.newFolder) }
        toolbar.onMoveToTrash = { invoked.append(.moveToTrash) }
        toolbar.onRename = { invoked.append(.rename) }
        toolbar.onCompress = { invoked.append(.compress) }
        toolbar.onQuickLook = { invoked.append(.quickLook) }
        toolbar.onGetInfo = { invoked.append(.getInfo) }
        toolbar.onConnectServer = { invoked.append(.connectServer) }
        toolbar.onToggleHiddenFiles = { invoked.append(.showHiddenFiles) }
        toolbar.onNewTab = { invoked.append(.newTab) }

        let fileActions: [ToolbarActionID] = [
            .newFolder,
            .moveToTrash,
            .rename,
            .compress,
            .quickLook,
            .getInfo,
            .connectServer,
            .showHiddenFiles,
            .newTab,
        ]
        for action in fileActions {
            toolbar.buttonForTesting(action).onClick?()
        }
        #expect(invoked == fileActions)
    }

    @MainActor
    @Test("Toolbar right-click context menu and customizer popover sync live across open windows")
    func contextMenuAndCustomizerCrossWindowSync() {
        let shared = AppState.shared
        let origSettings = shared.settings
        defer { shared.updateSettings { $0 = origSettings } }

        shared.updateSettings { $0.resetToolbarActionsToDefault() }

        let childWindowState = AppState.makeWindowScoped(parent: shared, initialTabs: [])
        defer { childWindowState.detachFromSharedParent() }

        var childReceivedInteractionUpdate = 0
        let observerID = childWindowState.observe(.interactionSettings) {
            childReceivedInteractionUpdate += 1
        }
        defer { childWindowState.removeObserver(observerID) }

        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 40))
        toolbar.setConfiguredActionIDs(shared.settings.toolbarActionIDs)

        // Default toolbar context menu has Customize Toolbar (enabled) and Reset Default Toolbar (disabled)
        let defaultMenu = toolbar.makeContextMenuForTesting()
        #expect(defaultMenu.items.count == 2)
        #expect(defaultMenu.items[0].isEnabled == true)
        #expect(defaultMenu.items[1].isEnabled == false)

        // Customizer popover adds, reorders, and removes actions with live cross-window sync
        let customizer = ToolbarCustomizerPopoverController()
        customizer.loadViewIfNeeded()
        customizer.reloadData()
        #expect(customizer.activeActionIDsForTesting == ToolbarActionID.defaultOrder)
        #expect(customizer.availableActionIDsForTesting.contains(.newFolder))

        customizer.addAction(.newFolder)
        #expect(shared.settings.toolbarActionIDs.contains(.newFolder))
        #expect(childWindowState.settings.toolbarActionIDs == shared.settings.toolbarActionIDs)
        #expect(childReceivedInteractionUpdate >= 1)

        // Keyboard reorder: move newly added .newFolder up by one slot
        let addedIndex = customizer.activeActionIDsForTesting.firstIndex(of: .newFolder)!
        customizer.selectActiveRowForTesting(addedIndex)
        customizer.moveSelectedUp()
        #expect(shared.settings.toolbarActionIDs[addedIndex - 1] == .newFolder)
        #expect(childWindowState.settings.toolbarActionIDs == shared.settings.toolbarActionIDs)

        toolbar.setConfiguredActionIDs(shared.settings.toolbarActionIDs)
        let customizedMenu = toolbar.makeContextMenuForTesting()
        #expect(customizedMenu.items[1].isEnabled == true)

        // Reset restores defaults across shared and child window state
        customizer.resetToDefault()
        #expect(shared.settings.toolbarActionIDs == ToolbarActionID.defaultOrder)
        #expect(childWindowState.settings.toolbarActionIDs == ToolbarActionID.defaultOrder)
        #expect(customizer.resetButtonForTesting.isEnabled == false)
    }

    private struct RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?
    }

    @MainActor
    private final class MockToolbarPoster: AccessibilityAnnouncementPosting {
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
    private final class ManualToolbarScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(action: action)
            entries.append(entry)
            return entry
        }

        func flush() {
            let pending = entries
            entries.removeAll()
            for entry in pending where !entry.isCancelled {
                entry.action()
            }
        }
    }

    @MainActor
    @Test("ToolbarCustomizer row buttons meet >= 24pt target size with >= 2pt spacing and scale at 200%")
    func customizerRowTargetSizesAndTextScaling() {
        let shared = AppState.shared
        let origSettings = shared.settings
        let origScale = DesignTokens.activeTextScale
        defer {
            shared.updateSettings { $0 = origSettings }
            DesignTokens.configureTextScale(origScale)
        }

        shared.updateSettings { $0.resetToolbarActionsToDefault() }
        DesignTokens.configureTextScale(1.0)

        let customizer = ToolbarCustomizerPopoverController()
        customizer.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        customizer.loadViewIfNeeded()
        customizer.applyTextScale()
        customizer.reloadData()
        customizer.view.layoutSubtreeIfNeeded()

        let basePopoverSize = customizer.popoverContentSizeForTesting
        let baseRowHeight = customizer.activeTableViewForTesting.rowHeight
        let baseTitleHeight = customizer.titleLabelForTesting.frame.height
        let baseSectionHeight = customizer.activeSectionLabelForTesting.frame.height

        let activeCell1x = customizer.rowCellForTesting(isActiveList: true, row: 1)
        #expect(activeCell1x != nil)
        if let cell = activeCell1x {
            cell.frame = NSRect(x: 0, y: 0, width: customizer.activeScrollViewForTesting.bounds.width, height: baseRowHeight)
            cell.layoutSubtreeIfNeeded()

            #expect(cell.moveUpButtonForTesting.frame.width >= DesignTokens.minPointerTarget)
            #expect(cell.moveUpButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
            #expect(cell.moveDownButtonForTesting.frame.width >= DesignTokens.minPointerTarget)
            #expect(cell.moveDownButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
            #expect(cell.actionButtonForTesting.frame.width >= DesignTokens.minPointerTarget)
            #expect(cell.actionButtonForTesting.frame.height >= DesignTokens.minPointerTarget)

            #expect(cell.moveDownButtonForTesting.frame.minX - cell.moveUpButtonForTesting.frame.maxX >= 2)
            #expect(cell.actionButtonForTesting.frame.minX - cell.moveDownButtonForTesting.frame.maxX >= 2)
        }

        #expect(customizer.resetButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(customizer.doneButtonForTesting.frame.height >= DesignTokens.minPointerTarget)

        // Default contrast mode preserves 0.5pt hairline border on list cards (Guardrail 5)
        if !shared.resolvedTheme.isIncreasedContrast {
            #expect(customizer.activeListCardForTesting.borderWidth == DesignTokens.strokeHairline)
            #expect(customizer.availableListCardForTesting.borderWidth == DesignTokens.strokeHairline)
        }

        // Verify TextScaleResponsive conformance and 200% scaling without clipping
        let responsive: any TextScaleResponsive = customizer
        DesignTokens.configureTextScale(2.0)
        responsive.applyTextScale()
        customizer.view.layoutSubtreeIfNeeded()

        #expect(customizer.popoverContentSizeForTesting.width > basePopoverSize.width)
        #expect(customizer.popoverContentSizeForTesting.height > basePopoverSize.height)
        #expect(customizer.activeTableViewForTesting.rowHeight > baseRowHeight)
        #expect(customizer.availableTableViewForTesting.rowHeight == customizer.activeTableViewForTesting.rowHeight)
        #expect(customizer.titleLabelForTesting.frame.height > baseTitleHeight)
        #expect(customizer.activeSectionLabelForTesting.frame.height > baseSectionHeight)
        #expect(customizer.resetButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(customizer.doneButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(customizer.resetButtonForTesting.frame.maxX <= customizer.doneButtonForTesting.frame.minX)

        if let cell2x = customizer.rowCellForTesting(isActiveList: true, row: 1) {
            cell2x.frame = NSRect(
                x: 0,
                y: 0,
                width: customizer.activeScrollViewForTesting.bounds.width,
                height: customizer.activeTableViewForTesting.rowHeight
            )
            cell2x.layoutSubtreeIfNeeded()

            #expect(cell2x.moveUpButtonForTesting.frame.width >= DesignTokens.scaledDimension(24))
            #expect(cell2x.moveUpButtonForTesting.frame.height >= DesignTokens.scaledDimension(24))
            #expect(cell2x.actionButtonForTesting.frame.minX - cell2x.moveDownButtonForTesting.frame.maxX >= 2)
            #expect(cell2x.actionButtonForTesting.frame.maxY <= cell2x.bounds.height)
            #expect(cell2x.actionButtonForTesting.frame.minY >= 0)
        }

        // Compact display clamping keeps popover within visibleFrame while keeping both lists scrollable
        let compactScreen = NSRect(x: 0, y: 0, width: 700, height: 520)
        customizer.screenVisibleFrameOverrideForTesting = compactScreen
        customizer.applyTextScale()
        customizer.view.layoutSubtreeIfNeeded()

        #expect(customizer.popoverContentSizeForTesting.width <= compactScreen.width)
        #expect(customizer.popoverContentSizeForTesting.height <= compactScreen.height)
        #expect(customizer.activeScrollViewForTesting.hasVerticalScroller == true)
        #expect(customizer.availableScrollViewForTesting.hasVerticalScroller == true)
        #expect(customizer.activeScrollViewForTesting.bounds.height >= 36)
        #expect(customizer.availableScrollViewForTesting.bounds.height >= 36)

        // Empty list labels remain readable and wrapped at 200% scale
        shared.updateSettings { $0.toolbarActionIDs = [] }
        customizer.reloadData()
        customizer.view.layoutSubtreeIfNeeded()
        #expect(customizer.activeEmptyLabelForTesting.isHidden == false)
        #expect(customizer.activeEmptyLabelForTesting.maximumNumberOfLines == 0)
        #expect(customizer.activeEmptyLabelForTesting.frame.height > 0)
        #expect(customizer.activeEmptyLabelForTesting.frame.maxY <= customizer.activeListCardForTesting.bounds.height)

        shared.updateSettings { $0.toolbarActionIDs = ToolbarActionID.allCases }
        customizer.reloadData()
        customizer.view.layoutSubtreeIfNeeded()
        #expect(customizer.availableEmptyLabelForTesting.isHidden == false)
        #expect(customizer.availableEmptyLabelForTesting.maximumNumberOfLines == 0)
        #expect(customizer.availableEmptyLabelForTesting.frame.height > 0)
        #expect(customizer.availableEmptyLabelForTesting.frame.maxY <= customizer.availableListCardForTesting.bounds.height)
    }

    @MainActor
    @Test("ToolbarCustomizer rebuilds key-view loop, focuses appropriate list, and restores focus safely on close")
    func customizerKeyViewLoopAndFocusRestoration() {
        _ = NSApplication.shared
        let shared = AppState.shared
        let origSettings = shared.settings
        defer { shared.updateSettings { $0 = origSettings } }
        shared.updateSettings { $0.resetToolbarActionsToDefault() }

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let hostContent = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        hostWindow.contentView = hostContent
        let triggerButton = IconToolButton(symbol: "slider.horizontal.3", tooltip: "Customize Toolbar")
        triggerButton.frame = NSRect(x: 20, y: 420, width: 28, height: 28)
        hostContent.addSubview(triggerButton)
        hostWindow.makeFirstResponder(triggerButton)

        let customizer = ToolbarCustomizerPopoverController()
        customizer.loadViewIfNeeded()
        customizer.reloadData()

        // Host customizer view in a window to verify deterministic GotooKeyViewLoop wiring
        let popoverHostWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: ToolbarCustomizerPopoverController.preferredPopoverSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        popoverHostWindow.contentView = customizer.view

        let loop = customizer.rebuildKeyViewLoop(assignInitialFocus: true)
        #expect(loop.count >= 3)
        #expect(loop.contains(where: { $0 === customizer.activeTableViewForTesting }))
        #expect(loop.contains(where: { $0 === customizer.availableTableViewForTesting }))
        #expect(loop.contains(where: { $0 === customizer.doneButtonForTesting }))
        #expect(loop.last?.nextKeyView === loop.first)
        #expect(popoverHostWindow.initialFirstResponder === customizer.activeTableViewForTesting)

        // When active list is empty, initial focus shifts to availableTableView
        shared.updateSettings { $0.toolbarActionIDs = [] }
        customizer.reloadData()
        #expect(popoverHostWindow.initialFirstResponder === customizer.availableTableViewForTesting)
        #expect(customizer.rebuildKeyViewLoop().contains(where: { $0 === customizer.resetButtonForTesting }))

        // Restore focus to attached trigger view on close
        let closeCustomizer = ToolbarCustomizerPopoverController()
        closeCustomizer.show(relativeTo: triggerButton.bounds, of: triggerButton, preferredEdge: .minY)
        hostWindow.makeFirstResponder(nil)
        closeCustomizer.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        #expect(hostWindow.firstResponder === triggerButton)

        // Safely skip focus restoration when trigger view has been detached before close
        let detachedTrigger = IconToolButton(symbol: "slider.horizontal.3", tooltip: "Customize Toolbar")
        detachedTrigger.frame = NSRect(x: 60, y: 420, width: 28, height: 28)
        hostContent.addSubview(detachedTrigger)
        hostWindow.makeFirstResponder(detachedTrigger)

        let detachedCustomizer = ToolbarCustomizerPopoverController()
        detachedCustomizer.show(relativeTo: detachedTrigger.bounds, of: detachedTrigger, preferredEdge: .minY)
        detachedTrigger.removeFromSuperview()
        hostWindow.makeFirstResponder(nil)
        detachedCustomizer.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        #expect(hostWindow.firstResponder !== detachedTrigger)
    }

    @MainActor
    @Test("ToolbarCustomizer exposes VoiceOver table and button labels, hides decorative icons, and announces mutations")
    func customizerVoiceOverLabelsAndStatusAnnouncements() {
        let shared = AppState.shared
        let origSettings = shared.settings
        defer { shared.updateSettings { $0 = origSettings } }
        shared.updateSettings { $0.resetToolbarActionsToDefault() }

        let poster = MockToolbarPoster()
        let scheduler = ManualToolbarScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let customizer = ToolbarCustomizerPopoverController()
        customizer.announcementService = service
        customizer.loadViewIfNeeded()
        customizer.reloadData()

        // Tables link to their section labels via accessibilityTitleUIElement and accessibilityLabel
        #expect((customizer.activeTableViewForTesting.accessibilityTitleUIElement() as? NSObject) === customizer.activeSectionLabelForTesting)
        #expect(customizer.activeTableViewForTesting.accessibilityLabel() == customizer.activeSectionLabelForTesting.stringValue)
        #expect((customizer.availableTableViewForTesting.accessibilityTitleUIElement() as? NSObject) === customizer.availableSectionLabelForTesting)
        #expect(customizer.availableTableViewForTesting.accessibilityLabel() == customizer.availableSectionLabelForTesting.stringValue)

        // Active row cell hides decorative drag handle and icon and labels buttons with action title
        let firstActiveAction = customizer.activeActionIDsForTesting[0]
        let activeCell = customizer.rowCellForTesting(isActiveList: true, row: 0)
        #expect(activeCell != nil)
        if let cell = activeCell {
            #expect(cell.dragHandleViewForTesting.isAccessibilityElement() == false)
            #expect(cell.iconViewForTesting.isAccessibilityElement() == false)
            #expect(cell.iconViewForTesting.accessibilityLabel == nil)

            let moveUpLabel = cell.moveUpButtonForTesting.accessibilityLabel() ?? ""
            let moveDownLabel = cell.moveDownButtonForTesting.accessibilityLabel() ?? ""
            let removeLabel = cell.actionButtonForTesting.accessibilityLabel() ?? ""
            #expect(moveUpLabel.contains(firstActiveAction.localizedTitle))
            #expect(moveDownLabel.contains(firstActiveAction.localizedTitle))
            #expect(removeLabel.contains(firstActiveAction.localizedTitle))
        }

        // Available row cell labels add button with action title and hides decorative icon
        let firstAvailableAction = customizer.availableActionIDsForTesting[0]
        let availableCell = customizer.rowCellForTesting(isActiveList: false, row: 0)
        #expect(availableCell != nil)
        if let cell = availableCell {
            #expect(cell.dragHandleViewForTesting.isAccessibilityElement() == false)
            #expect(cell.iconViewForTesting.isAccessibilityElement() == false)
            #expect(cell.iconViewForTesting.accessibilityLabel == nil)
            let addLabel = cell.actionButtonForTesting.accessibilityLabel() ?? ""
            #expect(addLabel.contains(firstAvailableAction.localizedTitle))
        }

        // Mutations emit status announcements via injected AccessibilityAnnouncementService
        customizer.addAction(.newFolder)
        scheduler.flush()
        let addedIndex = customizer.activeActionIDsForTesting.firstIndex(of: .newFolder)!
        customizer.moveAction(from: addedIndex, to: addedIndex - 1)
        scheduler.flush()
        customizer.removeAction(.newFolder)
        scheduler.flush()
        customizer.resetToDefault()
        scheduler.flush()

        #expect(poster.posted.count == 4)
        #expect(poster.posted[0].priority == .medium)
        #expect(poster.posted[0].message.contains(ToolbarActionID.newFolder.localizedTitle))
        #expect(poster.posted[1].priority == .medium)
        #expect(poster.posted[1].message.contains(ToolbarActionID.newFolder.localizedTitle))
        #expect(poster.posted[2].priority == .medium)
        #expect(poster.posted[2].message.contains(ToolbarActionID.newFolder.localizedTitle))
        #expect(poster.posted[3].priority == .medium)
        #expect(!poster.posted[3].message.isEmpty)
    }

    @MainActor
    @Test("ToolbarActionID.airDrop is optional, reflects canAirDropSelection, shows shortcut tooltip, and spills into overflow")
    func airDropToolbarActionEnablementTooltipAndOverflow() throws {
        #expect(!ToolbarActionID.defaultOrder.contains(.airDrop))
        #expect(!ToolbarActionID.airDrop.isWorkspaceTool)
        #expect(ToolbarActionID.airDrop.symbolName == "airdrop")
        #expect(ToolbarActionID.airDrop.shortcutActionID == .airDrop)

        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.setConfiguredActionIDs([.layout, .share, .airDrop, .appearance])
        toolbar.setSelectionState(
            ToolbarSelectionState(
                canShareSelection: true,
                canAirDropSelection: false
            )
        )
        toolbar.layoutSubtreeIfNeeded()

        let airDropBtn = toolbar.buttonForTesting(.airDrop)
        #expect(airDropBtn.symbolName == "airdrop")
        #expect(airDropBtn.isHidden == false)
        #expect(airDropBtn.isEnabled == false)

        toolbar.refreshShortcutTooltips()
        let airDropShortcut = AppState.shared.binding(for: .airDrop).displayString
        if !airDropShortcut.isEmpty {
            #expect(airDropBtn.toolTip?.contains(airDropShortcut) == true)
        }

        var airDropInvoked = 0
        toolbar.onAirDrop = { airDropInvoked += 1 }
        toolbar.setSelectionState(
            ToolbarSelectionState(
                canShareSelection: true,
                canAirDropSelection: true
            )
        )
        #expect(airDropBtn.isEnabled == true)
        airDropBtn.onClick?()
        #expect(airDropInvoked == 1)

        // Narrow width collapses airDropBtn into overflow menu with shortcut and live enablement
        toolbar.frame = NSRect(x: 0, y: 0, width: 320, height: DesignTokens.titleToolbarHeight)
        toolbar.layoutSubtreeIfNeeded()
        #expect(airDropBtn.isHidden == true)
        #expect(toolbar.overflowButtonForTesting.isHidden == false)

        toolbar.clickTriggerForTesting(.overflow)
        let overflowItems = toolbar.hoverMenuItemsForTesting()
        let overflowAirDrop = try #require(overflowItems.first { $0.id == "overflow-airDrop" })
        #expect(overflowAirDrop.symbol == "airdrop")
        #expect(overflowAirDrop.isEnabled == true)
        #expect(overflowAirDrop.shortcut == (airDropShortcut.isEmpty ? nil : airDropShortcut))
        toolbar.dismissHoverMenus()
    }
}
