import AppKit
import Foundation
import Testing
@testable import GotooCore

@MainActor
private final class FocusableMigrationTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("Focusable Views Migration Accessibility & Key-View Loop Tests", .serialized)
@MainActor
struct FocusableViewsMigrationTests {

    private func makeKeyEvent(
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

    private func makeTestWindow(contentView: NSView, width: CGFloat = 760, height: CGFloat = 600) -> NSWindow {
        let win = FocusableMigrationTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        win.contentView = contentView
        return win
    }

    // MARK: - 1. ProjectHubView & ProjectHubItemCardView

    @Test("ProjectHubItemCardView participates in key-view loop, activates on Space/Return, and exposes child buttons")
    func projectHubCardKeyboardAndVoiceOverAccess() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let item = ProjectHubItem(
            kind: .webLink,
            title: "Architecture Spec",
            target: "https://example.com/spec",
            isDirectory: false
        )
        let hub = ProjectHub(name: "Core Platform", items: [item])

        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        var rebuildCount = 0
        hubView.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        var selectedIDs: [UUID] = []
        var openedIDs: [UUID] = []
        hubView.onSelectItem = { selected in
            if let selected { selectedIDs.append(selected.id) }
        }
        hubView.onOpenItem = { opened in
            openedIDs.append(opened.id)
        }

        let window = makeTestWindow(contentView: hubView)
        hubView.update(hub: hub)
        hubView.layoutSubtreeIfNeeded()

        #expect(rebuildCount >= 1)
        let card = try #require(hubView.itemCardViewsForTesting.first)
        let focusable = GotooKeyViewLoop.focusableViews(in: hubView)
        #expect(focusable.contains { $0 === card })
        #expect(focusable.contains { $0 === card.starButtonForTesting })
        #expect(focusable.contains { $0 === card.removeButtonForTesting })

        // Focus ring & keyboard activation
        #expect(window.makeFirstResponder(card))
        #expect(card.showsKeyboardFocusRing == true)
        #expect(card.isKeyboardFocused == true)

        card.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(selectedIDs == [item.id])
        #expect(openedIDs == [item.id])

        card.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(openedIDs.count == 2)

        #expect(card.accessibilityPerformPress() == true)
        #expect(openedIDs.count == 3)

        // Group accessibility structure exposes child star & remove buttons with item-scoped labels
        #expect(card.isAccessibilityElement() == false)
        #expect(card.accessibilityRole() == .group)
        #expect(card.accessibilityLabel() == item.displayTitle)
        #expect(card.starButtonForTesting.accessibilityLabel()?.contains(item.displayTitle) == true)
        #expect(card.removeButtonForTesting.accessibilityLabel()?.contains(item.displayTitle) == true)

        // Unselected default contrast border stays at 0.5pt hairline
        let unselectedCard = ProjectHubItemCardView(item: item, isSelected: false)
        let expectedBorder =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline
        #expect(hubView.cardBorderWidthForTesting == expectedBorder)
        #expect(unselectedCard.layer?.borderWidth == expectedBorder)
    }

    @Test("ProjectHubView category filter pills expose toggle state synchronized with activeCategory")
    func projectHubCategoryPillsExposeToggleState() {
        _ = NSApplication.shared

        let hub = ProjectHub(
            name: "Design",
            items: [
                ProjectHubItem(kind: .folder, title: "Icons", target: "/tmp/Icons", isDirectory: true),
                ProjectHubItem(kind: .webLink, title: "Figma", target: "https://figma.com", isDirectory: false),
            ]
        )
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        hubView.update(hub: hub)

        let pills = hubView.categoryButtonsForTesting
        #expect(pills.count == ProjectHubCategoryFilter.allCases.count)
        for pill in pills {
            #expect(pill.isToggleable == true)
            #expect(pill.accessibilitySubrole() == .toggle)
        }
        #expect(pills.filter { ($0.accessibilityValue() as? Int) == 1 }.count == 1)
        #expect((pills[0].accessibilityValue() as? Int) == 1)

        var rebuildCount = 0
        hubView.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        hubView.setCategoryFilter(.links)
        #expect(rebuildCount == 1)
        #expect((pills[0].accessibilityValue() as? Int) == 0)
        if let linksIndex = ProjectHubCategoryFilter.allCases.firstIndex(of: .links) {
            #expect(pills[linksIndex].isToggledOn == true)
            #expect((pills[linksIndex].accessibilityValue() as? Int) == 1)
        }
    }

    @Test("ProjectHubView scales card and label heights across TypographyTier and 200% text scale without clipping")
    func projectHubCardScaledGeometry() throws {
        _ = NSApplication.shared
        let previousScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(previousScale) }

        DesignTokens.configureTextScale(1.0)
        let missingPath = "/tmp/gotoo-missing-volume-\(UUID().uuidString)/roadmap.pdf"
        let offlineItem = ProjectHubItem(
            kind: .document,
            title: "Q4 Launch Roadmap",
            target: missingPath,
            isDirectory: false
        )
        let hub = ProjectHub(name: "Launch", items: [offlineItem])
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        hubView.update(hub: hub)

        hubView.setTypographyTier(.tight)
        hubView.layoutSubtreeIfNeeded()
        let tightCard = try #require(hubView.itemCardViewsForTesting.first)
        let tightCardHeight = tightCard.frame.height
        let tightTitleHeight = tightCard.titleLabelForTesting.frame.height

        hubView.setTypographyTier(.standard)
        hubView.layoutSubtreeIfNeeded()
        let standardCardHeight = tightCard.frame.height
        let standardTitleHeight = tightCard.titleLabelForTesting.frame.height
        #expect(standardCardHeight > tightCardHeight)
        #expect(standardTitleHeight >= tightTitleHeight)

        DesignTokens.configureTextScale(2.0)
        hubView.applyTheme()
        hubView.layoutSubtreeIfNeeded()
        let scaledCardHeight = tightCard.frame.height
        let scaledTitleFrame = tightCard.titleLabelForTesting.frame
        let scaledSubtitleFrame = tightCard.subtitleLabelForTesting.frame
        let badgeSuperviewFrame = tightCard.offlineBadgeLabelForTesting.superview?.frame ?? .zero

        #expect(scaledCardHeight >= DesignTokens.scaledDimension(76, for: 2.0))
        #expect(scaledTitleFrame.height > standardTitleHeight)
        #expect(scaledTitleFrame.maxY <= scaledSubtitleFrame.minY + 0.5)
        #expect(scaledSubtitleFrame.maxY <= tightCard.bounds.height + 0.5)
        #expect(badgeSuperviewFrame.maxY <= tightCard.bounds.height + 0.5)
        #expect(badgeSuperviewFrame.maxX <= tightCard.bounds.width + 0.5)
    }

    // MARK: - 2. HomeStartView Rows & Downloads Buttons

    @Test("HomeActionRowView and HomeVolumeRowView support keyboard focus, Space/Return, and VoiceOver semantics")
    func homeStartRowsKeyboardAndVoiceOverAccess() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let folderURL = URL(fileURLWithPath: "/tmp")
        let recentFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/design-notes.md"),
            name: "design-notes.md",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: Date()
        )
        let downloadEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/quarterly-budget.xlsx"),
            name: "quarterly-budget.xlsx",
            isDirectory: false,
            fileSize: 512_000,
            modificationDate: Date()
        )
        let volume = VolumeInfo(
            id: "vol-ssd",
            name: "Macintosh HD",
            url: URL(fileURLWithPath: "/"),
            volumeUUID: "uuid-ssd",
            isStartupDisk: true,
            isInternal: true,
            isEjectable: false,
            isRemovable: false,
            isReadOnly: false,
            fileSystem: "APFS",
            totalBytes: 500_000_000_000,
            availableBytes: 175_000_000_000
        )
        let snapshot = HomeStartSnapshot(
            recentFolders: [folderURL],
            recentFiles: [recentFile],
            downloadsItems: [downloadEntry],
            volumes: [volume]
        )

        let homeView = HomeStartView(frame: NSRect(x: 0, y: 0, width: 800, height: 640))
        var rebuildCount = 0
        homeView.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        var navigatedURLs: [URL] = []
        var openedEntries: [FileEntry] = []
        homeView.onNavigateURL = { navigatedURLs.append($0) }
        homeView.onOpenEntry = { openedEntries.append($0) }

        let window = makeTestWindow(contentView: homeView, width: 800, height: 640)
        homeView.applySnapshot(snapshot)
        let defaultTheme = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: false)
        homeView.applyTheme(defaultTheme)
        homeView.layoutSubtreeIfNeeded()

        #expect(rebuildCount == 1)

        let folderRow = try #require(homeView.recentFolderRowsForTesting.first)
        let fileRow = try #require(homeView.recentFileRowsForTesting.first)
        let volumeRow = try #require(homeView.volumeRowsForTesting.first)
        let downloadRow = try #require(homeView.downloadRowsForTesting.first)

        let focusable = GotooKeyViewLoop.focusableViews(in: homeView)
        #expect(focusable.contains { $0 === folderRow })
        #expect(focusable.contains { $0 === fileRow })
        #expect(focusable.contains { $0 === volumeRow })

        // HomeActionRowView focus, Space/Return, and VoiceOver press
        #expect(folderRow.isAccessibilityElement() == true)
        #expect(folderRow.accessibilityRole() == .button)
        #expect(window.makeFirstResponder(folderRow))
        #expect(folderRow.isKeyboardFocused == true)
        folderRow.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(navigatedURLs == [folderURL])

        #expect(fileRow.accessibilityPerformPress() == true)
        #expect(openedEntries.map(\.name) == ["design-notes.md"])

        // HomeVolumeRowView focus, Space/Return, capacity + percentage accessibilityValue, and hairline border
        #expect(volumeRow.isAccessibilityElement() == true)
        #expect(volumeRow.accessibilityRole() == .button)
        let volumeValue = try #require(volumeRow.accessibilityValue() as? String)
        #expect(volumeValue.contains("65%"))
        #expect(volumeValue.contains("GB"))
        #expect(volumeRow.borderWidthForTesting == DesignTokens.strokeHairline)

        let highContrastTheme = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: true)
        homeView.applyTheme(highContrastTheme)
        #expect(volumeRow.borderWidthForTesting == DesignTokens.strokeRegular)

        #expect(window.makeFirstResponder(volumeRow))
        #expect(volumeRow.isKeyboardFocused == true)
        volumeRow.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(navigatedURLs.last == volume.url)
        #expect(volumeRow.accessibilityPerformPress() == true)

        // HomeDownloadRowView buttons include entry.name while remaining compact icon-only
        let actionButtons = downloadRow.actionButtonsForTesting
        #expect(actionButtons.count == 4)
        for button in actionButtons {
            #expect(button.compactIconOnly == true)
            #expect(button.accessibilityLabel()?.contains(downloadEntry.name) == true)
        }

        // updateRecentFiles also notifies key-view loop rebuild
        homeView.updateRecentFiles([recentFile])
        #expect(rebuildCount == 2)
    }

    // MARK: - 3. DualPaneFooterActionButton

    @Test("DualPaneFooterActionButton excludes disabled actions from key-view loop and activates enabled actions by keyboard")
    func dualPaneFooterActionButtonKeyboardAccess() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let footer = DualPaneHintFooterView(frame: NSRect(x: 0, y: 0, width: 640, height: DualPaneHintFooterView.barHeight))
        var rebuildCount = 0
        footer.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        var copyCount = 0
        var moveCount = 0
        var switchCount = 0
        footer.onCopyToOtherPane = { copyCount += 1 }
        footer.onMoveToOtherPane = { moveCount += 1 }
        footer.onCyclePane = { switchCount += 1 }

        let window = makeTestWindow(contentView: footer, width: 640, height: DualPaneHintFooterView.barHeight)
        footer.configure(
            targetFolderName: "Destination",
            hasSelection: false,
            sourceIsReadOnlyArchive: false,
            targetIsReadOnlyArchive: false,
            targetIsLocal: true
        )
        footer.layoutSubtreeIfNeeded()

        let copyBtn = footer.copyButtonForTesting
        let moveBtn = footer.moveButtonForTesting
        let switchBtn = footer.switchButtonForTesting

        // Disabled copy/move buttons stay out of the key-view loop and reject activation
        let disabledFocusable = GotooKeyViewLoop.focusableViews(in: footer)
        #expect(!disabledFocusable.contains { $0 === copyBtn })
        #expect(!disabledFocusable.contains { $0 === moveBtn })
        #expect(disabledFocusable.contains { $0 === switchBtn })
        #expect(copyBtn.isKeyboardFocusable == false)
        #expect(copyBtn.accessibilityPerformPress() == false)
        copyBtn.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(copyCount == 0)

        // Enabling selection brings copy/move buttons into key-view loop and notifies rebuild
        let rebuildsBeforeEnable = rebuildCount
        footer.configure(
            targetFolderName: "Destination",
            hasSelection: true,
            sourceIsReadOnlyArchive: false,
            targetIsReadOnlyArchive: false,
            targetIsLocal: true
        )
        #expect(rebuildCount == rebuildsBeforeEnable + 1)

        let enabledFocusable = GotooKeyViewLoop.focusableViews(in: footer)
        #expect(enabledFocusable.contains { $0 === copyBtn })
        #expect(enabledFocusable.contains { $0 === moveBtn })
        #expect(enabledFocusable.contains { $0 === switchBtn })

        #expect(window.makeFirstResponder(copyBtn))
        #expect(copyBtn.isKeyboardFocused == true)
        copyBtn.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(copyCount == 1)

        #expect(window.makeFirstResponder(moveBtn))
        moveBtn.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(moveCount == 1)

        #expect(switchBtn.accessibilityPerformPress() == true)
        #expect(switchCount == 1)
    }

    // MARK: - 4. FileBrowserView Key-View Loop Propagation

    @Test("FileBrowserView propagates key-view loop rebuild notifications from ProjectHubView and HomeStartView")
    func fileBrowserPropagatesDynamicRowRebuildCallbacks() {
        _ = NSApplication.shared

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        var rebuildCount = 0
        browser.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }

        let hub = ProjectHub(
            name: "Sync Hub",
            items: [ProjectHubItem(kind: .folder, title: "Docs", target: "/tmp/Docs", isDirectory: true)]
        )
        browser.projectHubView.update(hub: hub)
        #expect(rebuildCount == 1)

        browser.homeStartView.applySnapshot(
            HomeStartSnapshot(
                recentFolders: [URL(fileURLWithPath: "/tmp")],
                recentFiles: [],
                downloadsItems: [],
                volumes: []
            )
        )
        #expect(rebuildCount == 2)
    }
}
