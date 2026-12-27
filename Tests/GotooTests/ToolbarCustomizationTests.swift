import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Toolbar Customization Tests", .serialized)
struct ToolbarCustomizationTests {

    @Test("ToolbarActionID catalog includes all 14 customizable actions and excludes locked switchers and search")
    func catalogCompletenessAndGuardrails() {
        let all = ToolbarActionID.allCases
        #expect(all.count == 14)

        let expected: Set<ToolbarActionID> = [
            .layout,
            .syncBrowsing,
            .stash,
            .share,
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
}
