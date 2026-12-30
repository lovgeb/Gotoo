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

    @Test("ProjectHubView conforms to TextScaleResponsive and scales header, empty state, docked rail, and popover")
    func projectHubTextScaleResponsiveConformanceAndScaling() throws {
        _ = NSApplication.shared
        let previousScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(previousScale) }

        DesignTokens.configureTextScale(1.0)
        let pinnedItem = ProjectHubItem(
            kind: .document,
            title: "Launch Plan.md",
            target: "/tmp/LaunchPlan.md",
            isDirectory: false,
            pinnedSlot: 1
        )
        let hub = ProjectHub(name: "Core Platform", items: [pinnedItem])
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
        let window = makeTestWindow(contentView: hubView, width: 640, height: 520)
        hubView.update(hub: hub)
        hubView.layoutSubtreeIfNeeded()

        #expect((hubView as NSView) is any TextScaleResponsive)
        #expect((hubView.activityRailViewForTesting as NSView) is any TextScaleResponsive)
        let chip = try #require(hubView.pinnedChipViewsForTesting.first)
        #expect((chip as NSView) is any TextScaleResponsive)
        let card = try #require(hubView.itemCardViewsForTesting.first)
        #expect((card as NSView) is any TextScaleResponsive)

        let baselineHeaderH = hubView.headerContainerForTesting.frame.height
        let baselineRailHeaderH = hubView.activityRailViewForTesting.headerTitleForTesting.frame.height

        hubView.triggerToggleActivityPopoverForTesting()
        let popover = try #require(hubView.activityPopoverForTesting)
        let popoverRail = try #require(hubView.popoverRailViewForTesting)
        let baselinePopoverH = popover.contentSize.height

        let contentView = try #require(window.contentView)
        for targetScale: CGFloat in [1.5, 2.0] {
            DesignTokens.configureTextScale(targetScale)
            DesignTokens.refreshFonts(in: hubView)
            hubView.layoutSubtreeIfNeeded()
            popoverRail.layoutSubtreeIfNeeded()

            #expect(hubView.headerContainerForTesting.frame.height >= baselineHeaderH)
            #expect(popover.contentSize.height >= baselinePopoverH)
            #expect(popover.contentSize.width <= contentView.bounds.width)
            #expect(popover.contentSize.height <= contentView.bounds.height)
            #expect(popoverRail.headerTitleForTesting.frame.height >= baselineRailHeaderH)
            #expect(popoverRail.emptyLabelForTesting.frame.height >= DesignTokens.scaledDimension(44, for: targetScale))
        }

        // Empty-state labels wrap cleanly at 200% scale
        hubView.setInlineFilter("zzzz-no-match")
        hubView.layoutSubtreeIfNeeded()
        #expect(hubView.emptyTitleLabelForTesting.maximumNumberOfLines == 0)
        #expect(hubView.emptyHintLabelForTesting.maximumNumberOfLines == 0)
        #expect(hubView.emptyTitleLabelForTesting.frame.height > 22)
        #expect(hubView.emptyHintLabelForTesting.frame.height > 22)
        #expect(hubView.emptyTitleLabelForTesting.frame.maxY <= hubView.emptyHintLabelForTesting.frame.minY + 0.5)
        hubView.stopActivityMonitoring()
    }

    @Test("ProjectHubView wraps category buttons, pinned chips, and reflows inline filter below 420pt without hiding controls")
    func projectHubNarrowWidthWrappingAndReflow() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let previousScale = DesignTokens.activeTextScale
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            DesignTokens.configureTextScale(previousScale)
        }

        let pinnedItems = (1...6).map { slot in
            ProjectHubItem(
                kind: .document,
                title: "Pinned Spec Document \(slot)",
                target: "/tmp/spec-\(slot).md",
                isDirectory: false,
                pinnedSlot: slot
            )
        }
        let hub = ProjectHub(name: "Narrow Hub", items: pinnedItems)
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 380, height: 640))
        _ = makeTestWindow(contentView: hubView, width: 380, height: 640)
        var rebuildCount = 0
        hubView.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }
        hubView.update(hub: hub)

        for scale: CGFloat in [1.0, 2.0] {
            DesignTokens.configureTextScale(scale)
            DesignTokens.refreshFonts(in: hubView)
            hubView.frame = NSRect(x: 0, y: 0, width: 380, height: 640)
            hubView.layoutSubtreeIfNeeded()

            // Inline filter reflows to row 2 instead of hiding
            #expect(hubView.filterContainerForTesting.isHidden == false)
            #expect(hubView.filterContainerForTesting.frame.minY > 0)
            #expect(hubView.filterContainerForTesting.frame.maxY <= hubView.headerContainerForTesting.bounds.height + 0.5)

            // Every category button stays visible and inside categoryBar bounds
            let catBarBounds = hubView.categoryBarForTesting.bounds
            for btn in hubView.categoryButtonsForTesting {
                #expect(btn.isHidden == false)
                #expect(btn.frame.width >= DesignTokens.minPointerTarget)
                #expect(btn.frame.height >= DesignTokens.minPointerTarget)
                #expect(btn.frame.maxX <= catBarBounds.width + 0.5)
                #expect(btn.frame.maxY <= catBarBounds.height + 0.5)
            }
            #expect(hubView.activityToggleButtonForTesting.isHidden == false)
            #expect(hubView.activityToggleButtonForTesting.frame.maxY <= catBarBounds.height + 0.5)

            // Every pinned chip stays visible and wraps inside pinnedStripContainer
            let stripBounds = hubView.pinnedStripContainerForTesting.bounds
            for chip in hubView.pinnedChipViewsForTesting {
                #expect(chip.isHidden == false)
                #expect(chip.frame.height >= DesignTokens.minPointerTarget)
                #expect(chip.frame.maxX <= stripBounds.width + 0.5)
                #expect(chip.frame.maxY <= stripBounds.height + 0.5)
            }

            // Key-view order keeps pasteLinkBtn before reflowed filterField
            let focusables = GotooKeyViewLoop.focusableViews(in: hubView)
            let pasteIdx = try #require(focusables.firstIndex { $0 === hubView.pasteLinkButtonForTesting })
            let filterIdx = try #require(focusables.firstIndex { $0 === hubView.filterFieldForTesting })
            #expect(pasteIdx < filterIdx)
        }
        #expect(rebuildCount >= 1)
    }

    @Test("ProjectHubItemCardView enforces 24pt pointer targets and exposes VoiceOver selection, actions, and toggle notifications")
    func projectHubCardTargetsAndVoiceOverSemantics() throws {
        _ = NSApplication.shared
        let previousScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(previousScale) }

        let missingPath = "/tmp/gotoo-missing-\(UUID().uuidString)/Spec.md"
        let item = ProjectHubItem(
            kind: .document,
            title: "Design Spec.md",
            target: missingPath,
            isDirectory: false,
            isStarred: false,
            pinnedSlot: nil
        )
        let card = ProjectHubItemCardView(item: item, availability: .missingMoved, isSelected: false, typographyTier: .standard)

        for tier in [TypographyTier.tight, .compact, .standard] {
            for scale: CGFloat in [1.0, 1.5, 2.0] {
                DesignTokens.configureTextScale(scale)
                card.setTypographyTier(tier)
                card.applyTextScale()
                let cardH = ProjectHubItemCardView.cardMetrics(for: tier).cardHeight
                card.frame = NSRect(x: 0, y: 0, width: 320, height: cardH)
                card.layoutSubtreeIfNeeded()

                let pinFrame = card.pinButtonForTesting.frame
                let starFrame = card.starButtonForTesting.frame
                let removeFrame = card.removeButtonForTesting.frame
                let locateFrame = card.locateButtonForTesting.frame

                for frame in [pinFrame, starFrame, removeFrame, locateFrame] {
                    #expect(frame.width >= DesignTokens.minPointerTarget)
                    #expect(frame.height >= DesignTokens.minPointerTarget)
                    #expect(frame.maxY <= card.bounds.height + 0.5)
                }
                #expect(starFrame.minX - pinFrame.maxX >= 4 - 0.5)
                #expect(removeFrame.minX - starFrame.maxX >= 4 - 0.5)
            }
        }

        // Programmatic selection state
        #expect(card.isAccessibilitySelected() == false)
        card.isSelected = true
        #expect(card.isAccessibilitySelected() == true)

        // Toggle state & .valueChanged notifications on pinBtn and starBtn
        #expect(card.pinButtonForTesting.accessibilitySubrole() == .toggle)
        #expect((card.pinButtonForTesting.accessibilityValue() as? Int) == 0)
        #expect(card.starButtonForTesting.accessibilitySubrole() == .toggle)
        #expect((card.starButtonForTesting.accessibilityValue() as? Int) == 0)

        var pinNotifications: [NSAccessibility.Notification] = []
        var starNotifications: [NSAccessibility.Notification] = []
        card.pinButtonForTesting.onAccessibilityNotificationPostedForTesting = { pinNotifications.append($0) }
        card.starButtonForTesting.onAccessibilityNotificationPostedForTesting = { starNotifications.append($0) }

        var opened = false
        var pinned = false
        var starred = false
        var located = false
        var removed = false
        card.onOpen = { _ in opened = true }
        card.onTogglePin = { _ in pinned = true }
        card.onToggleStar = { _ in starred = true }
        card.onLocate = { _ in located = true }
        card.onRemove = { _ in removed = true }

        card.pinButtonForTesting.performClick(nil)
        card.starButtonForTesting.performClick(nil)
        #expect(pinned == true)
        #expect(starred == true)
        #expect((card.pinButtonForTesting.accessibilityValue() as? Int) == 1)
        #expect((card.starButtonForTesting.accessibilityValue() as? Int) == 1)
        #expect(pinNotifications.contains(.valueChanged))
        #expect(starNotifications.contains(.valueChanged))

        // Custom VoiceOver actions (Open, Pin/Unpin, Toggle favorite, Locate, Remove)
        let actions = try #require(card.accessibilityCustomActions())
        #expect(actions.count == 5)
        for action in actions {
            _ = action.handler?()
        }
        #expect(opened == true)
        #expect(located == true)
        #expect(removed == true)
    }

    @Test("ProjectHubView activity popover delegate syncs toggle state and restores focus unless dismissed via navigation")
    func projectHubActivityPopoverDelegateFocusReturn() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let hub = ProjectHub(name: "Activity Hub", items: [])
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 600, height: 520))
        let window = makeTestWindow(contentView: hubView, width: 600, height: 520)
        hubView.update(hub: hub)
        hubView.layoutSubtreeIfNeeded()

        #expect(hubView.isActivityRailDockedForTesting == false)
        hubView.triggerToggleActivityPopoverForTesting()
        let popover = try #require(hubView.activityPopoverForTesting)
        #expect(popover.delegate === hubView)
        #expect(hubView.activityToggleButtonForTesting.isToggledOn == true)

        // Dismiss via Escape / outside click triggers popoverDidClose -> resets toggle & restores focus
        hubView.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        #expect(hubView.activityToggleButtonForTesting.isToggledOn == false)
        #expect(window.firstResponder === hubView.activityToggleButtonForTesting)

        // Dismiss via selecting an activity row triggers external navigation -> resets toggle without stealing focus
        var revealedItem: ProjectHubActivityItem?
        hubView.onRevealActivityItem = { item in
            revealedItem = item
            _ = window.makeFirstResponder(hubView.filterFieldForTesting)
        }
        hubView.triggerToggleActivityPopoverForTesting()
        let popoverRail = try #require(hubView.popoverRailViewForTesting)
        let sampleActivity = ProjectHubActivityItem(
            fileURL: URL(fileURLWithPath: "/tmp/Spec.md"),
            parentFolderURL: URL(fileURLWithPath: "/tmp"),
            fileName: "Spec.md",
            sourceFolderName: "Docs",
            modifiedAt: Date()
        )
        popoverRail.onSelectActivityItem?(sampleActivity)
        hubView.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        #expect(revealedItem?.fileName == "Spec.md")
        #expect(hubView.activityToggleButtonForTesting.isToggledOn == false)
        #expect(window.firstResponder !== hubView.activityToggleButtonForTesting)
    }

    @Test("ProjectHubView announces filtered item counts and empty-state transitions without shifting focus")
    func projectHubFilterStatusAnnouncements() throws {
        _ = NSApplication.shared

        @MainActor
        final class ImmediatePoster: AccessibilityAnnouncementPosting {
            var messages: [String] = []
            func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
                messages.append(message)
            }
        }

        @MainActor
        final class ImmediateScheduler: AccessibilityAnnouncementScheduling {
            final class Token: AccessibilityScheduledWork {
                func cancel() {}
            }
            func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) -> AccessibilityScheduledWork {
                action()
                return Token()
            }
        }

        #expect(AccessibilityAnnouncementChannel.projectHub.defaultDebounceInterval == 0.20)
        let poster = ImmediatePoster()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: ImmediateScheduler(),
            deduplicationWindow: 0
        )

        let hub = ProjectHub(
            name: "Announcements Hub",
            items: [
                ProjectHubItem(kind: .folder, title: "Sources", target: "/tmp/Sources", isDirectory: true),
                ProjectHubItem(kind: .webLink, title: "Swift Docs", target: "https://swift.org", isDirectory: false),
                ProjectHubItem(kind: .image, title: "Mockup.png", target: "/tmp/Mockup.png", isDirectory: false),
            ]
        )
        let hubView = ProjectHubView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        hubView.announcementService = service
        let window = makeTestWindow(contentView: hubView)
        hubView.update(hub: hub)
        hubView.layoutSubtreeIfNeeded()
        #expect(poster.messages.isEmpty)

        // Focus filter field and verify announcements do not move focus
        _ = window.makeFirstResponder(hubView.filterFieldForTesting)
        let activeResponder = window.firstResponder

        hubView.setCategoryFilter(.links)
        #expect(poster.messages.count == 1)
        #expect(window.firstResponder === activeResponder)

        hubView.setInlineFilter("does-not-exist")
        #expect(poster.messages.count == 2)
        #expect(poster.messages.last == GotooL10n.text("hub.empty.filtered.title", defaultValue: "No matching items"))
        #expect(window.firstResponder === activeResponder)

        hubView.setCategoryFilter(.all)
        hubView.setInlineFilter("")
        #expect(poster.messages.count == 4)
        #expect(window.firstResponder === activeResponder)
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
