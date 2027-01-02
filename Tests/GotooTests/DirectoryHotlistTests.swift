import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Directory Hotlist Tests", .serialized)
struct DirectoryHotlistTests {

    // MARK: - 1. Codable Round-Trip & Legacy Settings Migration

    @Test("DirectoryHotlistEntry supports Codable round-trips for item, group, and separator")
    func hotlistEntryCodableRoundTrip() throws {
        let groupID = UUID()
        let serverID = UUID()

        let entries: [DirectoryHotlistEntry] = [
            .group(id: groupID, title: "Deployments", iconName: "shippingbox"),
            .item(
                title: "Build -> Prod",
                primaryPath: "/tmp/build",
                targetPath: "/var/www/release",
                targetServerID: serverID,
                iconName: "rectangle.split.2x1",
                groupID: groupID
            ),
            .separator(groupID: groupID),
            .item(
                title: "Single Local",
                primaryPath: "/tmp/notes"
            ),
        ]

        let encoder = JSONEncoder()
        let data = try encoder.encode(entries)
        let decoded = try JSONDecoder().decode([DirectoryHotlistEntry].self, from: data)

        #expect(decoded.count == 4)
        #expect(decoded[0].kind == .group)
        #expect(decoded[0].id == groupID)
        #expect(decoded[0].title == "Deployments")
        #expect(decoded[0].iconName == "shippingbox")

        #expect(decoded[1].kind == .item)
        #expect(decoded[1].isPaired)
        #expect(decoded[1].primaryPath == "/tmp/build")
        #expect(decoded[1].targetPath == "/var/www/release")
        #expect(decoded[1].targetServerID == serverID)
        #expect(decoded[1].groupID == groupID)

        #expect(decoded[2].kind == .separator)
        #expect(!decoded[2].isPaired)

        #expect(decoded[3].kind == .item)
        #expect(!decoded[3].isPaired)
        #expect(decoded[3].hasPrimary)
        #expect(!decoded[3].hasTarget)
    }

    @Test("Legacy UserSettings JSON without directoryHotlist decodes cleanly with empty array")
    func legacyUserSettingsDecodeWithoutHotlist() throws {
        let legacyJSON = Data(#"{"showHiddenFiles": true}"#.utf8)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decoded.showHiddenFiles == true)
        #expect(decoded.directoryHotlist.isEmpty)
    }

    // MARK: - 2. ShortcutRegistry Ctrl+D Registration & Conflict Checks

    @Test("ShortcutRegistry binds openDirectoryHotlist to Ctrl+D with zero conflicts and preserves Cmd+Shift+D")
    func shortcutRegistryCtrlDNoConflicts() throws {
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)

        let descriptor = try #require(ShortcutRegistry.descriptor(for: .openDirectoryHotlist))
        #expect(descriptor.defaultBinding == KeyBinding(key: "d", modifiers: [.control]))
        #expect(descriptor.defaultBinding.displayString == "⌃D")

        for preset in ShortcutPreset.allCases {
            let binding = ShortcutRegistry.effectiveBinding(for: .openDirectoryHotlist, preset: preset, custom: [:])
            #expect(binding == KeyBinding(key: "d", modifiers: [.control]))
            #expect(ShortcutRegistry.findConflict(for: binding, excluding: .openDirectoryHotlist, preset: preset, custom: [:]) == nil)
        }

        // Verify Cmd+Shift+D remains untouched for toggleDarkMode (.gotooDefault) and goDesktop (.finderCompatible)
        #expect(
            ShortcutRegistry.effectiveBinding(for: .toggleDarkMode, preset: .gotooDefault, custom: [:])
                == KeyBinding(key: "d", modifiers: [.command, .shift])
        )
        #expect(
            ShortcutRegistry.effectiveBinding(for: .goDesktop, preset: .finderCompatible, custom: [:])
                == KeyBinding(key: "d", modifiers: [.command, .shift])
        )
    }

    // MARK: - 3. DirectoryHotlistPopover Filtering, Navigation, Swap, & Hairline Borders

    @MainActor
    @Test("DirectoryHotlistPopover filters entries, skips groups/separators on arrow navigation, and dispatches Return and Shift+Return")
    func popoverFilteringNavigationAndSwap() throws {
        let groupID = UUID()
        let entryA = DirectoryHotlistEntry.item(
            title: "Alpha Release",
            primaryPath: "/tmp/alpha-src",
            targetPath: "/tmp/alpha-dst",
            groupID: groupID
        )
        let entryB = DirectoryHotlistEntry.item(
            title: "Beta Archive",
            primaryPath: "/tmp/beta-src",
            targetPath: "/tmp/beta-dst"
        )
        let entries: [DirectoryHotlistEntry] = [
            .group(id: groupID, title: "Work"),
            entryA,
            .separator(),
            entryB,
        ]

        let popover = DirectoryHotlistPopover()
        popover.entriesProvider = { entries }
        popover.serversProvider = { [] }

        var selectedResults: [(DirectoryHotlistEntry, Bool)] = []
        popover.onSelectEntry = { entry, swap in
            selectedResults.append((entry, swap))
        }

        popover.reloadEntries()
        #expect(popover.displayedEntriesForTesting.count == 4)
        // Initial selection skips group header at row 0 and selects entryA at row 1
        #expect(popover.selectedRowForTesting == 1)

        // Arrow down skips separator at row 2 and lands on entryB at row 3
        popover.moveSelectionForTesting(delta: 1)
        #expect(popover.selectedRowForTesting == 3)

        // Submit with Shift+Return (swapPanes: true)
        popover.submitForTesting(swapPanes: true)
        #expect(selectedResults.count == 1)
        #expect(selectedResults[0].0.id == entryB.id)
        #expect(selectedResults[0].1 == true)

        // Filter to "alpha" — separator hidden, Work group + entryA preserved
        popover.setFilterQueryForTesting("alpha")
        #expect(popover.displayedEntriesForTesting.count == 2)
        #expect(popover.displayedEntriesForTesting[0].kind == .group)
        #expect(popover.displayedEntriesForTesting[1].id == entryA.id)
        #expect(popover.selectedRowForTesting == 1)

        // Submit normal Return (swapPanes: false)
        popover.submitForTesting(swapPanes: false)
        #expect(selectedResults.count == 2)
        #expect(selectedResults[1].0.id == entryA.id)
        #expect(selectedResults[1].1 == false)

        // Footer hint reflects dynamic ShortcutRegistry binding
        let expectedShortcut = AppState.shared.binding(for: .openDirectoryHotlist).displayString
        #expect(popover.footerHintTextForTesting.contains(expectedShortcut))

        // Default contrast mode uses 0.5pt hairline dividers
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(popover.topDividerForTesting.frame.height == DesignTokens.strokeHairline)
            #expect(popover.footerActionsDividerForTesting.frame.height == DesignTokens.strokeHairline)
            #expect(popover.footerHintDividerForTesting.frame.height == DesignTokens.strokeHairline)
        }
    }

    // MARK: - 4. MainWindowController Dual-Pane Dispatch, Auto-Expansion, Swap, & Capture

    @MainActor
    @Test("navigateHotlistEntry updates both panes, expands single-pane layout, swaps panes, and addCurrentPanePair persists")
    func dualPaneDispatchExpandSwapAndCapture() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-hotlist-\(UUID().uuidString)", isDirectory: true)
        let dirA = tempRoot.appendingPathComponent("SourceA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("TargetB", isDirectory: true)
        let dirC = tempRoot.appendingPathComponent("OtherTabC", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirC, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let settingsURL = tempRoot.appendingPathComponent("settings.json")
        let isolatedState = AppState(
            settingsURL: settingsURL,
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let controller = MainWindowController(state: isolatedState)
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        // Initialize an active single-pane tab plus a background tab to ensure hotlist switching never closes other tabs
        _ = isolatedState.addTab(url: tempRoot, layout: .single, activate: true)
        _ = isolatedState.addTab(url: dirC, layout: .single, activate: false)
        let initialTabCount = isolatedState.tabs.count
        #expect(initialTabCount == 2)
        isolatedState.setActiveTabLayout(.single)
        #expect(isolatedState.activeTab?.layout == .single)

        // 1. Selecting a paired entry in single-pane layout expands to .vertical and loads both destinations
        let initialActivePaneID = try #require(isolatedState.activePane?.id)
        let pairEntry = DirectoryHotlistEntry.item(
            title: "A <-> B",
            primaryPath: dirA.path,
            targetPath: dirB.path
        )
        controller.navigateHotlistEntry(pairEntry, swapPanes: false)

        #expect(isolatedState.tabs.count == initialTabCount)
        #expect(isolatedState.activeTab?.layout == .vertical)
        #expect(isolatedState.activePane?.id == initialActivePaneID)
        let expandedPanes = try #require(isolatedState.activeTab?.visiblePanes)
        #expect(expandedPanes.count == 2)
        #expect(expandedPanes[0].currentURL.standardizedFileURL.path == dirA.standardizedFileURL.path)
        #expect(expandedPanes[1].currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)

        // 2. Shift+Return (swapPanes: true) swaps primary and target between active and opposite panes
        controller.navigateHotlistEntry(pairEntry, swapPanes: true)
        #expect(isolatedState.activePane?.id == initialActivePaneID)
        let swappedPanes = try #require(isolatedState.activeTab?.visiblePanes)
        #expect(swappedPanes[0].currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)
        #expect(swappedPanes[1].currentURL.standardizedFileURL.path == dirA.standardizedFileURL.path)

        // 3. Capturing current pane pair persists both pane paths immediately
        let saved = try #require(controller.addCurrentPanePairToHotlist())
        #expect(saved.isPaired)
        #expect(saved.primaryPath == dirB.standardizedFileURL.path)
        #expect(saved.targetPath == dirA.standardizedFileURL.path)
        #expect(isolatedState.settings.directoryHotlist.contains(where: { $0.id == saved.id }))
    }
}
