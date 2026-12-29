import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Quick Actions Bar & Context Menu Customization Tests", .serialized)
struct QuickActionsBarAndMenuCustomizationTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-qa-bar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. UserSettings Persistence & Codable Migration

    @Test("Legacy UserSettings JSON decodes with 6 default pinned Quick Actions and empty menu customization")
    func legacyUserSettingsMigrationDefaults() throws {
        let legacyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)

        #expect(decoded.pinnedQuickActionIDs == UserSettings.defaultPinnedQuickActionIDs)
        #expect(decoded.pinnedQuickActionIDs.count == UserSettings.maxPinnedQuickActions)
        #expect(decoded.hiddenContextMenuItemIDs.isEmpty)
        #expect(decoded.contextMenuItemOrder.isEmpty)
    }

    @Test("UserSettings enforces 6-item cap, protects non-hideable Trash, reorders, and round-trips Codable")
    func userSettingsQuickActionsAndMenuMutations() throws {
        var settings = UserSettings()
        settings.pinnedQuickActionIDs = [
            CoreQuickActionID.quickLook.rawValue,
            CoreQuickActionID.copy.rawValue,
        ]

        // Duplicate pin ignored
        settings.pinQuickAction(CoreQuickActionID.copy.rawValue)
        #expect(settings.pinnedQuickActionIDs.count == 2)

        // Pin up to cap of 6
        settings.pinQuickAction(CoreQuickActionID.rename.rawValue)
        settings.pinQuickAction(CoreQuickActionID.duplicate.rawValue)
        settings.pinQuickAction(CoreQuickActionID.share.rawValue)
        settings.pinQuickAction(CoreQuickActionID.showInfo.rawValue)
        #expect(settings.pinnedQuickActionIDs.count == UserSettings.maxPinnedQuickActions)

        // 7th pin ignored
        settings.pinQuickAction(CoreQuickActionID.moveToTrash.rawValue)
        #expect(settings.pinnedQuickActionIDs.count == UserSettings.maxPinnedQuickActions)
        #expect(!settings.pinnedQuickActionIDs.contains(CoreQuickActionID.moveToTrash.rawValue))

        // Reorder pinned actions
        settings.movePinnedQuickAction(from: 0, to: 2)
        #expect(settings.pinnedQuickActionIDs[2] == CoreQuickActionID.quickLook.rawValue)

        // Unpin action
        settings.unpinQuickAction(CoreQuickActionID.copy.rawValue)
        #expect(!settings.pinnedQuickActionIDs.contains(CoreQuickActionID.copy.rawValue))
        #expect(settings.pinnedQuickActionIDs.count == 5)

        // Context menu visibility: hideable item hides; .trash cannot be hidden
        settings.setContextMenuItem(.duplicate, hidden: true)
        settings.setContextMenuItem(.trash, hidden: true)
        #expect(settings.hiddenContextMenuItemIDs.contains(ContextMenuItemID.duplicate.rawValue))
        #expect(!settings.hiddenContextMenuItemIDs.contains(ContextMenuItemID.trash.rawValue))

        // Context menu reorder
        let initialOrder = QuickActionsCatalog.resolvedContextMenuOrder(savedOrder: settings.contextMenuItemOrder)
        let firstItem = initialOrder[0]
        settings.moveContextMenuItem(from: 0, to: 2)
        let reordered = QuickActionsCatalog.resolvedContextMenuOrder(savedOrder: settings.contextMenuItemOrder)
        #expect(reordered[2] == firstItem)

        // Round-trip Codable
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.pinnedQuickActionIDs == settings.pinnedQuickActionIDs)
        #expect(decoded.hiddenContextMenuItemIDs == settings.hiddenContextMenuItemIDs)
        #expect(decoded.contextMenuItemOrder == settings.contextMenuItemOrder)

        // Reset restores defaults
        settings.resetQuickActionsAndContextMenuToDefaults()
        #expect(settings.pinnedQuickActionIDs == UserSettings.defaultPinnedQuickActionIDs)
        #expect(settings.hiddenContextMenuItemIDs.isEmpty)
        #expect(settings.contextMenuItemOrder.isEmpty)
    }

    // MARK: - 2. ShortcutRegistry & Main Menu Binding

    @MainActor
    @Test("ShortcutRegistry registers .showQuickActionsBar as Command-. without conflicting with Shift-Command-.")
    func shortcutRegistryQuickActionsBarBinding() throws {
        let descriptor = try #require(ShortcutRegistry.descriptor(for: .showQuickActionsBar))
        let toggleHidden = try #require(ShortcutRegistry.descriptor(for: .toggleHidden))

        #expect(descriptor.defaultBinding == KeyBinding(key: ".", modifiers: [.command]))
        #expect(descriptor.defaultBinding != toggleHidden.defaultBinding)

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let fileTitle = GotooL10n.text("menu.file", defaultValue: "File")
        let fileMenu = try #require(mainMenu.items.first { $0.submenu?.title == fileTitle }?.submenu)
        let qaTitle = GotooL10n.text("menu.file.showQuickActionsBar", defaultValue: "Quick Actions Bar")
        let qaItem = try #require(fileMenu.items.first { $0.title == qaTitle })
        #expect(qaItem.keyEquivalent == ".")
        #expect(qaItem.keyEquivalentModifierMask == [.command])
    }

    // MARK: - 3. FileContextMenu Top Strip, Visibility, Ordering & Option-Alternate Preservation

    @MainActor
    @Test("FileContextMenu shows top Quick Actions strip for local files and omits it for remote, archive, cloudOnly, or empty pins")
    func fileContextMenuQuickActionsStripPlacement() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: fileA)
        let localEntry = FileService.makeEntry(for: fileA)
        let remoteEntry = FileEntry(
            url: URL(string: "sftp://example.com/tmp/remote.txt")!,
            name: "remote.txt",
            isDirectory: false,
            isRemote: true
        )
        let cloudOnlyEntry = FileEntry(
            url: fileA,
            name: "cloud.txt",
            isDirectory: false,
            cloudSyncState: .cloudOnly
        )
        let archiveEntry = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("box.zip"), internalPath: "inside.txt"),
            name: "inside.txt",
            isDirectory: false
        )

        let menuBuilder = FileContextMenu()
        var settings = UserSettings()
        let localMenu = menuBuilder.buildMenu(
            for: [localEntry],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )
        let stripView = localMenu.items.first?.view as? QuickActionsStripView
        #expect(stripView != nil)
        #expect(stripView?.buttons.count == UserSettings.defaultPinnedQuickActionIDs.count)

        // Empty pinned actions -> no strip
        settings.pinnedQuickActionIDs = []
        let emptyPinMenu = menuBuilder.buildMenu(
            for: [localEntry],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )
        #expect(emptyPinMenu.items.first?.view == nil)

        // Remote, archive, cloudOnly -> no strip
        let defaultSettings = UserSettings()
        for entry in [remoteEntry, archiveEntry, cloudOnlyEntry] {
            let menu = menuBuilder.buildMenu(
                for: [entry],
                directory: dir,
                hasClipboard: false,
                hasOtherPane: false,
                settings: defaultSettings
            )
            #expect(!(menu.items.first?.view is QuickActionsStripView))
        }
    }

    @MainActor
    @Test("FileContextMenu respects hidden items, custom ordering, clean separators, and Option-alternate Trash pair")
    func fileContextMenuVisibilityOrderingAndAlternates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("sample.txt")
        try Data("sample".utf8).write(to: fileA)
        let localEntry = FileService.makeEntry(for: fileA)

        var settings = UserSettings()
        settings.pinnedQuickActionIDs = []
        settings.setContextMenuItem(.duplicate, hidden: true)
        settings.setContextMenuItem(.aiSmart, hidden: true)
        settings.setContextMenuItem(.moreActions, hidden: true)
        // Force attempt to hide .trash (must be ignored)
        settings.hiddenContextMenuItemIDs.append(ContextMenuItemID.trash.rawValue)
        // Place .showInfo first and .trash second
        settings.contextMenuItemOrder = [
            ContextMenuItemID.showInfo.rawValue,
            ContextMenuItemID.trash.rawValue,
            ContextMenuItemID.open.rawValue,
        ]

        let menuBuilder = FileContextMenu()
        let menu = menuBuilder.buildMenu(
            for: [localEntry],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )

        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let getInfoTitle = GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")
        let trashTitle = GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash")
        let deleteTitle = GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately")
        let openTitle = GotooL10n.text("contextMenu.open", defaultValue: "Open")
        let duplicateTitle = GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate")

        // Hidden item removed
        #expect(!titles.contains(duplicateTitle))

        // Ordering respected
        let getInfoIdx = try #require(titles.firstIndex(of: getInfoTitle))
        let trashIdx = try #require(titles.firstIndex(of: trashTitle))
        let openIdx = try #require(titles.firstIndex(of: openTitle))
        #expect(getInfoIdx < trashIdx)
        #expect(trashIdx < openIdx)

        // Option-alternate Delete Immediately stays immediately after Move to Trash
        let rawTrashIdx = try #require(menu.items.firstIndex { $0.title == trashTitle })
        #expect(rawTrashIdx + 1 < menu.items.count)
        let alternateItem = menu.items[rawTrashIdx + 1]
        #expect(alternateItem.title == deleteTitle)
        #expect(alternateItem.isAlternate)
        #expect(alternateItem.keyEquivalentModifierMask.contains(.option))

        // Clean separators: no leading, no trailing, no consecutive separators
        #expect(menu.items.first?.isSeparatorItem == false)
        #expect(menu.items.last?.isSeparatorItem == false)
        for idx in 1..<menu.items.count {
            #expect(!(menu.items[idx - 1].isSeparatorItem && menu.items[idx].isSeparatorItem))
        }
    }

    // MARK: - 4. QuickActionsBarPanel Anchoring, Clamping & Dismissal

    @MainActor
    @Test("QuickActionsBarPanel.computePanelFrame anchors above, flips below when clipped, and clamps to screen bounds")
    func quickActionsBarPanelAnchoringAndClamping() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = NSSize(width: 240, height: 42)

        // Centered item with ample space above -> anchored above
        let midAnchor = NSRect(x: 600, y: 400, width: 200, height: 24)
        let aboveFrame = QuickActionsBarPanel.computePanelFrame(
            panelSize: panelSize,
            anchorRect: midAnchor,
            visibleFrame: screen
        )
        #expect(aboveFrame.minY >= midAnchor.maxY)
        #expect(aboveFrame.minX >= screen.minX)
        #expect(aboveFrame.maxX <= screen.maxX)

        // Item near top of screen -> flips below
        let topAnchor = NSRect(x: 600, y: 865, width: 200, height: 24)
        let belowFrame = QuickActionsBarPanel.computePanelFrame(
            panelSize: panelSize,
            anchorRect: topAnchor,
            visibleFrame: screen
        )
        #expect(belowFrame.maxY <= topAnchor.minY)
        #expect(belowFrame.minY >= screen.minY)

        // Item near left edge -> clamped inside visibleFrame
        let leftAnchor = NSRect(x: 4, y: 400, width: 40, height: 24)
        let clampedLeft = QuickActionsBarPanel.computePanelFrame(
            panelSize: panelSize,
            anchorRect: leftAnchor,
            visibleFrame: screen
        )
        #expect(clampedLeft.minX >= screen.minX + 8)

        // Item near right edge -> clamped inside visibleFrame
        let rightAnchor = NSRect(x: 1400, y: 400, width: 40, height: 24)
        let clampedRight = QuickActionsBarPanel.computePanelFrame(
            panelSize: panelSize,
            anchorRect: rightAnchor,
            visibleFrame: screen
        )
        #expect(clampedRight.maxX <= screen.maxX - 8)
    }

    @MainActor
    @Test("QuickActionsBarPanel triggers action on 1-6 digit press and dismisses on Esc")
    func quickActionsBarPanelKeyboardHandling() throws {
        let panel = QuickActionsBarPanel()
        defer { panel.dismiss() }

        let actions = [
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.quickLook.rawValue,
                title: "Quick Look",
                symbolName: "eye",
                shortcutActionID: .quickLook,
                isEnabled: true,
                isDestructive: false,
                payload: .core(.quickLook)
            ),
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.copy.rawValue,
                title: "Copy",
                symbolName: "doc.on.doc",
                shortcutActionID: .copy,
                isEnabled: true,
                isDestructive: false,
                payload: .core(.copy)
            ),
        ]

        var triggeredIDs: [String] = []
        panel.present(
            actions: actions,
            anchorRect: NSRect(x: 400, y: 400, width: 120, height: 24),
            relativeTo: nil,
            onSelect: { action in
                triggeredIDs.append(action.id)
            }
        )
        #expect(panel.stripView.buttons.count == 2)

        // Shift+2 must not trigger quick action
        let shiftKey2 = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "@",
                charactersIgnoringModifiers: "2",
                isARepeat: false,
                keyCode: 19
            )
        )
        panel.keyDown(with: shiftKey2)
        #expect(triggeredIDs.isEmpty)
        #expect(panel.isVisible)

        // Press "2" -> triggers second action and dismisses
        let key2 = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "2",
                charactersIgnoringModifiers: "2",
                isARepeat: false,
                keyCode: 19
            )
        )
        panel.keyDown(with: key2)
        #expect(triggeredIDs == [CoreQuickActionID.copy.rawValue])
        #expect(!panel.isVisible)
    }

    // MARK: - 5. Press-and-Hold Gesture Tracker

    @MainActor
    @Test("PressAndHoldGestureTracker cancels cleanly when cancelled before threshold")
    func pressAndHoldGestureTrackerCancel() {
        let tracker = PressAndHoldGestureTracker()
        #expect(PressAndHoldGestureTracker.defaultHoldDuration == 0.50)
        #expect(PressAndHoldGestureTracker.defaultDragThreshold == 5.0)
        #expect(tracker.holdDuration == 0.50)
        #expect(tracker.dragThreshold == 5.0)
        #expect(!tracker.isArmed)
        tracker.cancel()
        #expect(!tracker.isArmed)
    }

    // MARK: - 6. Retina 2x Optical Centering Verification

    @MainActor
    @Test("QuickActionIconButton renders symbol ink optically centered at Retina 2x")
    func quickActionIconButtonOpticalCentering2x() throws {
        let action = ResolvedPinnedQuickAction(
            id: CoreQuickActionID.quickLook.rawValue,
            title: "Quick Look",
            symbolName: "eye",
            shortcutActionID: .quickLook,
            isEnabled: true,
            isDestructive: false,
            payload: .core(.quickLook)
        )
        let button = QuickActionIconButton(action: action, slotIndex: 0, showNumberHintInTooltip: false)
        button.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        button.layoutSubtreeIfNeeded()

        let size = button.bounds.size
        let pw = Int(ceil(size.width * 2))
        let ph = Int(ceil(size.height * 2))
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = ctx
        NSColor.clear.setFill()
        button.bounds.fill()
        button.draw(button.bounds)
        NSGraphicsContext.restoreGraphicsState()

        var minY = ph
        var maxY = -1
        for y in 0..<ph {
            for x in 0..<pw {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.15 {
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        #expect(maxY >= minY, "Expected visible glyph ink in QuickActionIconButton")
        let inkMidY = CGFloat(minY + maxY) / 2.0
        let centerY = CGFloat(ph - 1) / 2.0
        // Within 1.0px at 2x (0.5pt) of geometric center
        #expect(abs(inkMidY - centerY) <= 1.0, "Expected optical ink midline \(inkMidY) within 1px of center \(centerY)")
    }

    // MARK: - 7. Preferences Page Integration

    @MainActor
    @Test("PreferencesCatalog and PreferencesWindowController expose and render .quickActions page")
    func preferencesQuickActionsPageIntegration() throws {
        #expect(PreferencesPageID.allCases.contains(.quickActions))
        #expect(PreferencesPageID.sidebarGroups.flatMap { $0 }.contains(.quickActions))
        #expect(NSImage(systemSymbolName: PreferencesPageID.quickActions.symbolName, accessibilityDescription: nil) != nil)
        #expect(PreferenceSearchIndex.entries.contains { $0.pageID == .quickActions })

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.window?.orderOut(nil) }
        prefs.showPage(.quickActions)
        #expect(prefs.selectedPageID == .quickActions)
        #expect(!prefs.bodyDocForTesting.subviews.isEmpty)
    }

    // MARK: - 8. Quick Actions Keyboard Navigation, Focus Restoration, Menu Strip & Text Scaling

    @MainActor
    private func makeKeyDownEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    private func makeSampleActions() -> [ResolvedPinnedQuickAction] {
        [
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.quickLook.rawValue,
                title: "Quick Look",
                symbolName: "eye",
                shortcutActionID: .quickLook,
                isEnabled: true,
                isDestructive: false,
                payload: .core(.quickLook)
            ),
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.rename.rawValue,
                title: "Rename",
                symbolName: "pencil",
                shortcutActionID: .rename,
                isEnabled: false,
                isDestructive: false,
                payload: .core(.rename)
            ),
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.copy.rawValue,
                title: "Copy",
                symbolName: "doc.on.doc",
                shortcutActionID: .copy,
                isEnabled: true,
                isDestructive: false,
                payload: .core(.copy)
            ),
            ResolvedPinnedQuickAction(
                id: CoreQuickActionID.moveToTrash.rawValue,
                title: "Move to Trash",
                symbolName: "trash",
                shortcutActionID: .moveToTrash,
                isEnabled: true,
                isDestructive: true,
                payload: .core(.moveToTrash)
            ),
        ]
    }

    @MainActor
    @Test("QuickActionIconButton inherits GotooFocusableView, activates via Space/Return/accessibilityPerformPress, and respects isEnabled")
    func quickActionIconButtonFocusableAndVoiceOver() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let actions = makeSampleActions()
        let enabledButton = QuickActionIconButton(action: actions[0], slotIndex: 0, showNumberHintInTooltip: true)
        let disabledButton = QuickActionIconButton(action: actions[1], slotIndex: 1, showNumberHintInTooltip: true)

        #expect((enabledButton as Any) is GotooFocusableView)
        #expect(enabledButton.isKeyboardFocusable == true)
        #expect(enabledButton.acceptsFirstResponder == true)
        #expect(enabledButton.canBecomeKeyView == true)
        #expect(enabledButton.accessibilityRole() == .button)
        #expect(enabledButton.accessibilityLabel() == "Quick Look")
        #expect(enabledButton.accessibilityHelp()?.contains("[1]") == true)

        #expect(disabledButton.isKeyboardFocusable == false)
        #expect(disabledButton.acceptsFirstResponder == false)
        #expect(disabledButton.canBecomeKeyView == false)

        var activations: [String] = []
        enabledButton.onActivate = { activations.append($0.id) }
        disabledButton.onActivate = { activations.append($0.id) }

        enabledButton.keyDown(with: try makeKeyDownEvent(keyCode: 49, characters: " "))
        enabledButton.keyDown(with: try makeKeyDownEvent(keyCode: 36, characters: "\r"))
        enabledButton.keyDown(with: try makeKeyDownEvent(keyCode: 76, characters: "\u{3}"))
        #expect(enabledButton.accessibilityPerformPress() == true)
        #expect(activations.count == 4)

        #expect(disabledButton.accessibilityPerformPress() == false)
        #expect(activations.count == 4)
    }

    @MainActor
    @Test("QuickActionsBarPanel builds key-view loop over enabled buttons and supports Arrow, Home, End, Tab, Space, and Return navigation")
    func quickActionsBarPanelKeyViewLoopAndNavigation() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let panel = QuickActionsBarPanel()
        defer { panel.dismiss(restoreHostFocus: false) }

        let actions = makeSampleActions()
        var triggeredIDs: [String] = []
        panel.present(
            actions: actions,
            anchorRect: NSRect(x: 400, y: 400, width: 120, height: 24),
            relativeTo: nil,
            onSelect: { triggeredIDs.append($0.id) }
        )

        #expect(panel.stripView.accessibilityRole() == .toolbar)
        #expect(panel.stripView.accessibilityLabel()?.isEmpty == false)
        #expect(panel.accessibilityLabel()?.isEmpty == false)

        // Key-view loop includes only enabled buttons in left-to-right order (indices 0, 2, 3)
        let btn0 = panel.stripView.buttons[0]
        let btn1Disabled = panel.stripView.buttons[1]
        let btn2 = panel.stripView.buttons[2]
        let btn3 = panel.stripView.buttons[3]

        #expect(panel.initialFirstResponder === btn0)
        #expect(panel.firstResponder === btn0)
        #expect(btn0.showsKeyboardFocusRing == true)
        #expect(btn0.nextKeyView === btn2)
        #expect(btn2.nextKeyView === btn3)
        #expect(btn3.nextKeyView === btn0)
        #expect(btn1Disabled.nextKeyView == nil)

        // Right Arrow -> btn2, Right Arrow -> btn3, Right Arrow wraps -> btn0
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 124))
        #expect(panel.firstResponder === btn2)
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 124))
        #expect(panel.firstResponder === btn3)
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 124))
        #expect(panel.firstResponder === btn0)

        // Left Arrow wraps -> btn3
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 123))
        #expect(panel.firstResponder === btn3)

        // Home -> btn0, End -> btn3
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 115))
        #expect(panel.firstResponder === btn0)
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 119))
        #expect(panel.firstResponder === btn3)

        // Shift-Tab -> btn2, Tab -> btn3
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 48, characters: "\t", modifiers: [.shift]))
        #expect(panel.firstResponder === btn2)
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 48, characters: "\t"))
        #expect(panel.firstResponder === btn3)

        // Return on focused button activates it and dismisses panel
        btn3.keyDown(with: try makeKeyDownEvent(keyCode: 36, characters: "\r"))
        #expect(triggeredIDs == [CoreQuickActionID.moveToTrash.rawValue])
        #expect(!panel.isVisible)
    }

    @MainActor
    @Test("QuickActionsBarPanel restores host window firstResponder on Escape and action execution, but not on passive dismissal")
    func quickActionsBarPanelFocusRestoration() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        let hostContent = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        let priorFocusView = GotooFocusableView(frame: NSRect(x: 20, y: 20, width: 120, height: 30))
        let otherFocusView = GotooFocusableView(frame: NSRect(x: 160, y: 20, width: 120, height: 30))
        hostContent.addSubview(priorFocusView)
        hostContent.addSubview(otherFocusView)
        hostWindow.contentView = hostContent
        defer { hostWindow.orderOut(nil) }

        #expect(hostWindow.makeFirstResponder(priorFocusView))
        #expect(hostWindow.firstResponder === priorFocusView)

        let panel = QuickActionsBarPanel()
        defer { panel.dismiss(restoreHostFocus: false) }

        // 1. Escape restores priorFocusView
        panel.present(
            actions: makeSampleActions(),
            anchorRect: NSRect(x: 200, y: 200, width: 100, height: 24),
            relativeTo: hostWindow,
            onSelect: { _ in }
        )
        #expect(panel.savedPreviousFirstResponderForTesting === priorFocusView)
        #expect(hostWindow.makeFirstResponder(otherFocusView))
        panel.keyDown(with: try makeKeyDownEvent(keyCode: 53))
        #expect(!panel.isVisible)
        #expect(hostWindow.firstResponder === priorFocusView)

        // 2. Action execution restores priorFocusView
        #expect(hostWindow.makeFirstResponder(priorFocusView))
        var triggered: [String] = []
        panel.present(
            actions: makeSampleActions(),
            anchorRect: NSRect(x: 200, y: 200, width: 100, height: 24),
            relativeTo: hostWindow,
            onSelect: { triggered.append($0.id) }
        )
        #expect(hostWindow.makeFirstResponder(otherFocusView))
        panel.stripView.buttons[0].keyDown(with: try makeKeyDownEvent(keyCode: 49, characters: " "))
        #expect(triggered == [CoreQuickActionID.quickLook.rawValue])
        #expect(hostWindow.firstResponder === priorFocusView)

        // 3. Passive dismissal (e.g., app deactivation / clicking another window) does NOT override host firstResponder
        #expect(hostWindow.makeFirstResponder(priorFocusView))
        panel.present(
            actions: makeSampleActions(),
            anchorRect: NSRect(x: 200, y: 200, width: 100, height: 24),
            relativeTo: hostWindow,
            onSelect: { _ in }
        )
        #expect(hostWindow.makeFirstResponder(otherFocusView))
        panel.dismiss(restoreHostFocus: false)
        #expect(hostWindow.firstResponder === otherFocusView)
    }

    @MainActor
    @Test("FileContextMenu quickActionsStrip supports Left/Right Arrow selection, Space/Return activation, and cleans up on menu close")
    func fileContextMenuQuickActionsStripKeyboardActivation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("report.txt")
        try Data("report".utf8).write(to: fileA)
        let localEntry = FileService.makeEntry(for: fileA)

        let menuBuilder = FileContextMenu()
        var triggeredActions: [FileContextMenu.ContextAction] = []
        menuBuilder.onAction = { triggeredActions.append($0) }

        let settings = UserSettings()
        let menu = menuBuilder.buildMenu(
            for: [localEntry],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )

        let stripItem = try #require(menu.items.first)
        #expect(stripItem.identifier == NSUserInterfaceItemIdentifier("quickActionsStrip"))
        let stripView = try #require(stripItem.view as? QuickActionsStripView)
        let controller = try #require(menuBuilder.activeStripMenuControllerForTesting)
        #expect(menu.delegate === controller)

        // Open menu -> installs key monitor; highlight strip item -> selects first enabled button
        controller.menuWillOpen(menu)
        #expect(stripView.isMenuKeyMonitorActiveForTesting == true)

        controller.menu(menu, willHighlight: stripItem)
        #expect(stripView.isMenuHighlighted == true)
        #expect(stripView.highlightedButtonIndex == 0)
        #expect(stripView.buttons[0].isMenuKeyboardSelected == true)

        // Right Arrow moves selection ring to second enabled button
        #expect(controller.handleKeyDown(try makeKeyDownEvent(keyCode: 124)) == true)
        #expect(stripView.highlightedButtonIndex == 1)
        #expect(stripView.buttons[0].isMenuKeyboardSelected == false)
        #expect(stripView.buttons[1].isMenuKeyboardSelected == true)

        // Left Arrow moves back to first enabled button
        #expect(controller.handleKeyDown(try makeKeyDownEvent(keyCode: 123)) == true)
        #expect(stripView.highlightedButtonIndex == 0)
        #expect(stripView.buttons[0].isMenuKeyboardSelected == true)

        // Highlighting a different item clears strip highlight and ignores arrow keys
        let otherItem = menu.items.last
        controller.menu(menu, willHighlight: otherItem)
        #expect(stripView.isMenuHighlighted == false)
        #expect(stripView.buttons.allSatisfy { !$0.isMenuKeyboardSelected })
        #expect(controller.handleKeyDown(try makeKeyDownEvent(keyCode: 124)) == false)

        // Re-highlight strip item and activate with Return
        controller.menu(menu, willHighlight: stripItem)
        #expect(controller.handleKeyDown(try makeKeyDownEvent(keyCode: 36, characters: "\r")) == true)
        #expect(triggeredActions.count == 1)
        #expect(stripView.isMenuKeyMonitorActiveForTesting == false)

        // Closing menu always cleans up highlight, key monitor, and retained controller
        controller.menuWillOpen(menu)
        controller.menu(menu, willHighlight: stripItem)
        controller.menuDidClose(menu)
        #expect(stripView.isMenuHighlighted == false)
        #expect(stripView.isMenuKeyMonitorActiveForTesting == false)
        #expect(stripView.buttons.allSatisfy { !$0.isMenuKeyboardSelected })
        #expect(menuBuilder.activeStripMenuControllerForTesting == nil)

        // Rebuilding a menu without a quick actions strip clears any previously retained controller
        _ = menuBuilder.buildMenu(
            for: [localEntry],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )
        #expect(menuBuilder.activeStripMenuControllerForTesting != nil)
        _ = menuBuilder.buildMenu(
            for: [],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false,
            settings: settings
        )
        #expect(menuBuilder.activeStripMenuControllerForTesting == nil)
    }

    @MainActor
    @Test("Real file views forward menuWillOpen, willHighlight, and menuDidClose after copying items from FileContextMenu")
    func fileViewHostMenusForwardStripDelegateAndClearController() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("host-menu.txt")
        try Data("host-menu".utf8).write(to: fileA)
        let localEntry = FileService.makeEntry(for: fileA)

        let menuBuilder = FileContextMenu()
        let settings = UserSettings()
        let buildForSelection: ([FileEntry]) -> NSMenu = { _ in
            menuBuilder.buildMenu(
                for: [localEntry],
                directory: dir,
                hasClipboard: false,
                hasOtherPane: false,
                settings: settings
            )
        }

        func verifyHostMenuLifecycle(menu: NSMenu, delegate: any NSMenuDelegate) throws {
            delegate.menuNeedsUpdate?(menu)
            let stripItem = try #require(menu.items.first)
            #expect(stripItem.identifier == NSUserInterfaceItemIdentifier("quickActionsStrip"))
            let stripView = try #require(stripItem.view as? QuickActionsStripView)
            #expect(stripItem.menu === menu)
            #expect(menuBuilder.activeStripMenuControllerForTesting != nil)

            delegate.menuWillOpen?(menu)
            #expect(stripView.isMenuKeyMonitorActiveForTesting == true)

            delegate.menu?(menu, willHighlight: stripItem)
            #expect(stripView.isMenuHighlighted == true)
            #expect(stripView.highlightedButtonIndex == 0)
            #expect(stripView.buttons[0].isMenuKeyboardSelected == true)

            #expect(stripView.handleMenuKeyDown(try makeKeyDownEvent(keyCode: 124)) == true)
            #expect(stripView.highlightedButtonIndex == 1)

            delegate.menu?(menu, willHighlight: menu.items.last)
            #expect(stripView.isMenuHighlighted == false)
            #expect(stripView.buttons.allSatisfy { !$0.isMenuKeyboardSelected })

            delegate.menuDidClose?(menu)
            #expect(stripView.isMenuHighlighted == false)
            #expect(stripView.isMenuKeyMonitorActiveForTesting == false)
            #expect(menuBuilder.activeStripMenuControllerForTesting == nil)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        listView.onContextMenuRequested = buildForSelection
        let listHostMenu = NSMenu()
        listHostMenu.delegate = listView
        try verifyHostMenuLifecycle(menu: listHostMenu, delegate: listView)

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        iconsView.onContextMenuRequested = buildForSelection
        let iconsHostMenu = NSMenu()
        iconsHostMenu.delegate = iconsView
        try verifyHostMenuLifecycle(menu: iconsHostMenu, delegate: iconsView)

        let galleryView = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        galleryView.onContextMenuRequested = buildForSelection
        let galleryHostMenu = NSMenu()
        galleryHostMenu.delegate = galleryView
        try verifyHostMenuLifecycle(menu: galleryHostMenu, delegate: galleryView)

        let columnsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        columnsView.onContextMenuRequested = buildForSelection
        columnsView.setEntries([localEntry])
        let colMenu = try #require(columnsView.columnTableForTesting(at: 0)?.menu)
        let colDelegate = try #require(colMenu.delegate)
        try verifyHostMenuLifecycle(menu: colMenu, delegate: colDelegate)
    }

    @MainActor
    @Test("QuickActionsStripView and QuickActionsBarPanel conform to TextScaleResponsive and scale cleanly up to 200% without clipping")
    func quickActionsTextScalingUpTo200Percent() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let panel = QuickActionsBarPanel()
        defer { panel.dismiss(restoreHostFocus: false) }

        #expect((panel as Any) is any TextScaleResponsive)
        #expect((panel.stripView as Any) is any TextScaleResponsive)

        let actions = makeSampleActions()
        panel.present(
            actions: actions,
            anchorRect: NSRect(x: 400, y: 400, width: 120, height: 24),
            relativeTo: nil,
            onSelect: { _ in }
        )
        let size1x = panel.stripView.intrinsicContentSize
        let buttonSize1x = panel.stripView.buttons[0].frame.size
        #expect(buttonSize1x == QuickActionIconButton.defaultSize)
        #expect(QuickActionIconButton.scaledSymbolPointSize() == QuickActionIconButton.defaultSymbolPointSize)

        // Scale to 200%
        DesignTokens.configureTextScale(2.0)
        panel.applyTextScale()

        let size2x = panel.stripView.intrinsicContentSize
        #expect(size2x.width > size1x.width * 1.8)
        #expect(size2x.height > size1x.height * 1.8)
        #expect(panel.frame.size == size2x)
        #expect(QuickActionIconButton.scaledSymbolPointSize() == DesignTokens.scaledDimension(QuickActionIconButton.defaultSymbolPointSize, for: 2.0))

        // Verify no button clipping or horizontal overlap at 200%
        let buttons = panel.stripView.buttons
        for idx in buttons.indices {
            let btnFrame = buttons[idx].frame
            #expect(btnFrame.width == QuickActionIconButton.scaledSize(for: 2.0).width)
            #expect(btnFrame.height == QuickActionIconButton.scaledSize(for: 2.0).height)
            #expect(panel.stripView.bounds.contains(btnFrame))
            if idx > 0 {
                #expect(btnFrame.minX >= buttons[idx - 1].frame.maxX)
            }
        }

        // Verify Retina 2x optical symbol centering still holds at 200% scale
        let scaledBtn = buttons[0]
        let renderSize = scaledBtn.bounds.size
        let pw = Int(ceil(renderSize.width * 2))
        let ph = Int(ceil(renderSize.height * 2))
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = renderSize

        NSGraphicsContext.saveGraphicsState()
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = ctx
        NSColor.clear.setFill()
        scaledBtn.bounds.fill()
        scaledBtn.draw(scaledBtn.bounds)
        NSGraphicsContext.restoreGraphicsState()

        var minY = ph
        var maxY = -1
        for y in 0..<ph {
            for x in 0..<pw {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.15 {
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        #expect(maxY >= minY)
        let inkMidY = CGFloat(minY + maxY) / 2.0
        let centerY = CGFloat(ph - 1) / 2.0
        #expect(abs(inkMidY - centerY) <= 1.0)
    }
}
