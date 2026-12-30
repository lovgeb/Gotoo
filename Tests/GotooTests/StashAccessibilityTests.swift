import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Stash Accessibility & Key-Capable Hover Panels", .serialized)
struct StashAccessibilityTests {

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message, priority))
        }
    }

    @MainActor
    private final class ManualScheduler: AccessibilityAnnouncementScheduling {
        private final class Token: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var tokens: [Token] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let token = Token(action: action)
            tokens.append(token)
            return token
        }

        func flushAll() {
            let active = tokens.filter { !$0.isCancelled }
            tokens.removeAll()
            for token in active {
                token.action()
            }
        }
    }

    @MainActor
    private func makeHostWindow(contentView: NSView, width: CGFloat = 920, height: CGFloat = 600) -> NSWindow {
        _ = NSApplication.shared
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.autorecalculatesKeyViewLoop = false
        win.contentView = contentView
        win.orderFront(nil)
        return win
    }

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

    private func makeSampleSuggestion(name: String, selected: Bool = true) -> StashMoveSuggestion {
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            isDirectory: false,
            fileSize: 128
        )
        return StashMoveSuggestion(
            entry: entry,
            action: .moveToDirectory(URL(fileURLWithPath: "/tmp/Documents", isDirectory: true)),
            categoryName: "Documents",
            rationale: "Matched by extension",
            confidence: 0.9,
            isSelected: selected
        )
    }

    @MainActor
    @Test("Hover-opened panels stay non-key while pinned panels become key-capable and restore focus on dismiss")
    func hoverVsPinnedKeyFocusAndRestoration() {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 600))
        let anchorBtn = GotooPillButton(title: "Trigger", style: .neutral)
        anchorBtn.frame = NSRect(x: 40, y: 40, width: 80, height: 24)
        root.addSubview(anchorBtn)
        let hostWin = makeHostWindow(contentView: root)
        defer { hostWin.orderOut(nil); hostWin.contentView = nil }

        let coordinator = HoverMenuCoordinator<String>(preferAbove: true)
        coordinator.bypassAppActiveCheckForTesting = true
        defer { coordinator.dismiss() }

        let item = HoverMenuActionItem(id: "act", title: "Action", symbol: "star") {}
        let menuVC = HoverActionMenuController(sections: [HoverMenuActionSection(items: [item])])

        // 1. Pointer hover opens non-activating panel without key focus
        coordinator.handleTriggerHoverChanged(
            trigger: "menu",
            anchor: anchorBtn,
            isHovered: true,
            immediateForTesting: true
        ) { menuVC }
        #expect(coordinator.isPanelVisible)
        #expect(!coordinator.isPinned)
        #expect(!coordinator.allowsKeyFocusForTesting)
        #expect(coordinator.panelForTesting?.canBecomeKey == false)

        // 2. Pinning promotes panel to key-capable and sets initial first responder
        coordinator.pinActivePanel()
        #expect(coordinator.isPinned)
        #expect(coordinator.allowsKeyFocusForTesting)
        #expect(coordinator.panelForTesting?.canBecomeKey == true)
        #expect(coordinator.panelForTesting?.initialFirstResponder === menuVC.rowViewsForTesting.first)

        // 3. Dismissing resets allowsKeyFocus and restores first responder to anchorBtn in hostWindow
        coordinator.isPanelKeyOverrideForTesting = { true }
        coordinator.dismiss()
        #expect(!coordinator.isPanelVisible)
        #expect(!coordinator.allowsKeyFocusForTesting)
        #expect(coordinator.panelForTesting?.canBecomeKey == false)
        #expect(hostWin.firstResponder === anchorBtn)
    }

    @MainActor
    @Test("Host window didResignKeyNotification does not dismiss when pinned panel is key or modal child is active")
    func hostDidResignKeySuppression() {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 600))
        let anchorBtn = GotooPillButton(title: "Trigger", style: .neutral)
        anchorBtn.frame = NSRect(x: 40, y: 40, width: 80, height: 24)
        root.addSubview(anchorBtn)
        let hostWin = makeHostWindow(contentView: root)
        defer { hostWin.orderOut(nil); hostWin.contentView = nil }

        let coordinator = HoverMenuCoordinator<String>(preferAbove: true)
        coordinator.bypassAppActiveCheckForTesting = true
        defer { coordinator.dismiss() }

        let item = HoverMenuActionItem(id: "act", title: "Action", symbol: "star") {}
        let menuVC = HoverActionMenuController(sections: [HoverMenuActionSection(items: [item])])

        coordinator.presentPinned(menuVC, for: "menu", anchor: anchorBtn)
        #expect(coordinator.isPanelVisible)
        #expect(coordinator.allowsKeyFocusForTesting)

        // Panel is key -> host window resigning key must NOT dismiss panel
        coordinator.isPanelKeyOverrideForTesting = { true }
        coordinator.handleWindowNotification(NSWindow.didResignKeyNotification)
        #expect(coordinator.isPanelVisible)

        // Modal child active (e.g. NSOpenPanel) -> resign key must NOT dismiss panel
        coordinator.isPanelKeyOverrideForTesting = { false }
        coordinator.setModalChildActive(true)
        coordinator.handleWindowNotification(NSWindow.didResignKeyNotification)
        #expect(coordinator.isPanelVisible)

        // Neither panel key nor modal child -> resign key dismisses panel
        coordinator.setModalChildActive(false)
        coordinator.handleWindowNotification(NSWindow.didResignKeyNotification)
        #expect(!coordinator.isPanelVisible)
    }

    @MainActor
    @Test("StashItemsPopoverController closes key-view loop and supports Right/Left arrow focus")
    func stashItemsPopoverKeyViewLoopAndArrows() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let item1 = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), isDirectory: false, fileSize: 10))
        let item2 = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), isDirectory: false, fileSize: 20))

        let popVC = StashItemsPopoverController(
            items: [item1, item2],
            expireMinutes: 30,
            onRemoveItem: { _ in },
            onRevealItem: { _ in },
            onClearAll: {},
            onClose: {}
        )
        _ = popVC.view
        let win = makeHostWindow(contentView: popVC.view, width: 420, height: 220)
        defer { win.orderOut(nil); win.contentView = nil }
        popVC.refreshKeyViewLoop()

        let clearBtn = popVC.clearAllButtonForTesting
        let rows = popVC.rowViewsForTesting
        #expect(rows.count == 2)
        #expect(popVC.initialKeyFocusView === clearBtn)

        // Closed key-view loop: clearAllBtn -> row0 -> move -> copy -> remove -> row1 -> move -> copy -> remove -> clearAllBtn
        #expect(clearBtn.nextKeyView === rows[0])
        #expect(rows[0].nextKeyView === rows[0].moveBtn)
        #expect(rows[0].moveBtn.nextKeyView === rows[0].copyBtn)
        #expect(rows[0].copyBtn.nextKeyView === rows[0].removeBtn)
        #expect(rows[0].removeBtn.nextKeyView === rows[1])
        #expect(rows[1].removeBtn.nextKeyView === clearBtn)

        // Right arrow moves from row to moveBtn; Left arrow returns to row
        #expect(win.makeFirstResponder(rows[0]))
        rows[0].keyDown(with: try makeKeyEvent(keyCode: 124))
        #expect(win.firstResponder === rows[0].moveBtn)
        rows[0].moveBtn.keyDown(with: try makeKeyEvent(keyCode: 123))
        #expect(win.firstResponder === rows[0])

        // Return does not hijack button activation when an NSButton is focused
        #expect(win.makeFirstResponder(clearBtn))
        #expect(popVC.activateKeyboardSelection() == false)
    }

    @MainActor
    @Test("StashSmartClassifyPopoverController provides closed key-view loop, toggle semantics, filename labels, focus preservation, and safe Return handling")
    func stashSmartClassifyAccessibilityAndFocusPreservation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let s1 = makeSampleSuggestion(name: "budget-2026.xlsx", selected: true)
        let s2 = makeSampleSuggestion(name: "architecture.pdf", selected: true)
        var confirmCount = 0

        let vc = StashSmartClassifyPopoverController(
            suggestions: [s1, s2],
            currentScope: .systemFolders,
            onConfirm: { _ in confirmCount += 1 },
            onOpenGhostDiff: { _ in },
            onCancel: {},
            onScopeChanged: { _ in }
        )
        _ = vc.view
        let win = makeHostWindow(contentView: vc.view, width: 520, height: 260)
        defer { win.orderOut(nil); win.contentView = nil }
        vc.refreshKeyViewLoop()

        let scopeSeg = vc.scopeSegmentedControlForTesting
        let ghostBtn = vc.ghostDiffButtonForTesting
        let confirmBtn = vc.confirmButtonForTesting
        let initialControls = vc.rowControlsForTesting
        #expect(initialControls.count == 2)
        #expect(vc.initialKeyFocusView === scopeSeg)

        // Closed key-view loop across scopeSeg -> rows -> ghostDiffBtn -> confirmBtn -> scopeSeg
        #expect(scopeSeg.nextKeyView === initialControls[0].checkBtn)
        #expect(initialControls[0].checkBtn.nextKeyView === initialControls[0].pickBtn)
        #expect(initialControls[0].pickBtn.nextKeyView === initialControls[1].checkBtn)
        #expect(initialControls[1].checkBtn.nextKeyView === initialControls[1].pickBtn)
        #expect(initialControls[1].pickBtn.nextKeyView === ghostBtn)
        #expect(ghostBtn.nextKeyView === confirmBtn)
        #expect(confirmBtn.nextKeyView === scopeSeg)

        // Toggle semantics and filename-scoped accessible labels
        let check0 = initialControls[0].checkBtn
        let pick0 = initialControls[0].pickBtn
        #expect(check0.isToggleable)
        #expect(check0.isToggledOn)
        #expect(check0.accessibilitySubrole() == .toggle)
        #expect((check0.accessibilityValue() as? Int) == 1)
        #expect((check0.accessibilityLabel() ?? "").contains("budget-2026.xlsx"))
        #expect((pick0.accessibilityLabel() ?? "").contains("budget-2026.xlsx"))

        // Toggling row 0 preserves keyboard focus on row 0 checkBtn (use sendAction instead of
        // NSButton.performClick, which pumps a nested AppKit highlight runloop that truncates
        // headless Swift Testing runs on macOS 27).
        #expect(win.makeFirstResponder(check0))
        #expect(check0.sendAction(check0.action, to: check0.target))
        let afterToggle = vc.rowControlsForTesting
        #expect(afterToggle[0].checkBtn.isToggledOn == false)
        #expect((afterToggle[0].checkBtn.accessibilityValue() as? Int) == 0)
        #expect(win.firstResponder === afterToggle[0].checkBtn)

        // Picking a custom folder on row 1 preserves keyboard focus on rebuilt row 1 pickBtn
        #expect(win.makeFirstResponder(afterToggle[1].pickBtn))
        // disabled
        let afterPick = vc.rowControlsForTesting
        #expect(win.firstResponder === afterPick[1].pickBtn)

        // Return does not trigger confirmClicked when firstResponder is a button or segmented control
        let returnEvent = try makeKeyEvent(keyCode: 36, characters: "\r")
        #expect(vc.handleKeyMonitorEvent(returnEvent) != nil)
        #expect(vc.activateKeyboardSelection() == false)
        #expect(confirmCount == 0)

        #expect(win.makeFirstResponder(scopeSeg))
        #expect(vc.handleKeyMonitorEvent(returnEvent) != nil)
        #expect(vc.activateKeyboardSelection() == false)
        #expect(confirmCount == 0)

        // Return triggers confirm when firstResponder is not a button or segmented control
        #expect(win.makeFirstResponder(win))
        #expect(vc.handleKeyMonitorEvent(returnEvent) == nil)
        #expect(confirmCount == 1)
    }

    @MainActor
    @Test("StashShelfView compact buttons keep accessible labels and status views expose NSAccessibility semantics")
    func stashShelfCompactLabelsAndStatusViews() {
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 600, height: 52))
        shelf.layoutSubtreeIfNeeded()

        for width in [CGFloat(600), CGFloat(460), CGFloat(340)] {
            shelf.frame = NSRect(x: 0, y: 0, width: width, height: 52)
            shelf.layoutSubtreeIfNeeded()

            let smartLabel = shelf.smartClassifyButtonForTesting.accessibilityLabel() ?? ""
            let putLabel = shelf.putHereButtonForTesting.accessibilityLabel() ?? ""
            let moreLabel = shelf.moreButtonForTesting.accessibilityLabel() ?? ""
            #expect(!smartLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!putLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!moreLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        // StashAutoIndicatorView NSAccessibility
        let indicator = shelf.autoStashIndicatorViewForTesting
        #expect(indicator.isAccessibilityElement())
        #expect(indicator.accessibilityRole() == .staticText)
        #expect(!(indicator.accessibilityLabel() ?? "").isEmpty)
        shelf.setAutoStashEnabled(false)
        let disabledVal = indicator.accessibilityValue() as? String ?? ""
        shelf.setAutoStashEnabled(true)
        let enabledVal = indicator.accessibilityValue() as? String ?? ""
        #expect(!disabledVal.isEmpty)
        #expect(!enabledVal.isEmpty)
        #expect(disabledVal != enabledVal)

        // StashCountdownBadgeView NSAccessibility
        let badge = shelf.countdownBadgeViewForTesting
        #expect(badge.isAccessibilityElement())
        #expect(badge.accessibilityRole() == .staticText)
        #expect(!(badge.accessibilityLabel() ?? "").isEmpty)
        #expect(badge.accessibilityValue() == nil)

        shelf.startAutoHideCountdown(seconds: 5.0)
        let runningVal = badge.accessibilityValue() as? String ?? ""
        #expect(!runningVal.isEmpty)

        shelf.handleHoverChangedForTesting(isHovered: true)
        let pausedVal = badge.accessibilityValue() as? String ?? ""
        #expect(!pausedVal.isEmpty)
        #expect(pausedVal != runningVal)
        shelf.cancelAutoHideCountdown()
    }

    @MainActor
    @Test("Stash loading and Smart Classify completion post announcements on .stash channel")
    func stashLoadingAndCompletionAnnouncements() {
        #expect(AccessibilityAnnouncementChannel.stash.defaultDebounceInterval == 0.15)

        let poster = MockAnnouncementPoster()
        let scheduler = ManualScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            isLowPriorityEnabled: { true }
        )

        // 1. Loading controller announces on viewDidAppear
        let loadingVC = StashHoverLoadingController(
            message: "Analyzing suggestions…",
            announcementService: service
        )
        _ = loadingVC.view
        loadingVC.viewDidAppear()
        scheduler.flushAll()
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].message == "Analyzing suggestions…")
        #expect(poster.posted[0].priority == .medium)

        // 2. Smart Classify completion announces suggestion count on .stash channel
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 720, height: 52))
        shelf.announcementService = service
        shelf.hoverCoordinator.bypassAppActiveCheckForTesting = true
        let hostWin = makeHostWindow(contentView: shelf)
        defer { hostWin.orderOut(nil); hostWin.contentView = nil }
        defer { shelf.dismissAllHoverPanels() }

        let s1 = makeSampleSuggestion(name: "report.pdf")
        let s2 = makeSampleSuggestion(name: "photo.png")
        shelf.setEntries([s1.entry, s2.entry])

        var deliverReady: (@MainActor (NSViewController) -> Void)?
        shelf.onRequestSmartClassifyHover = { _, _, onReady in
            deliverReady = onReady
        }

        shelf.triggerSmartClassifyForTesting()
        let readyVC = StashSmartClassifyPopoverController(
            suggestions: [s1, s2],
            onConfirm: { _ in },
            onOpenGhostDiff: { _ in },
            onCancel: {}
        )
        deliverReady?(readyVC)
        scheduler.flushAll()

        #expect(poster.posted.count >= 2)
        #expect(poster.posted.last?.message.contains("2") == true)
        #expect(poster.posted.last?.priority == .medium)
    }

    @MainActor
    @Test("StashShelfView pauses 5s auto-hide countdown while keyboard focus is inside shelf and allows pinning")
    func stashShelfCountdownPausesOnKeyboardFocus() {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 200))
        let outsideBtn = GotooPillButton(title: "Outside", style: .neutral)
        outsideBtn.frame = NSRect(x: 20, y: 140, width: 80, height: 24)
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 20, width: 920, height: 56))
        container.addSubview(outsideBtn)
        container.addSubview(shelf)

        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/stage.txt"), isDirectory: false, fileSize: 16)
        shelf.setEntries([entry])
        shelf.layoutSubtreeIfNeeded()

        let win = makeHostWindow(contentView: container, width: 920, height: 200)
        defer { win.orderOut(nil); win.contentView = nil }
        #expect(win.makeFirstResponder(outsideBtn))

        var autoHideCount = 0
        shelf.onAutoHideTriggered = { autoHideCount += 1 }

        // Start countdown while focus is outside -> running
        shelf.startAutoHideCountdown(seconds: 5.0)
        guard case .running = shelf.countdownState else {
            Issue.record("Expected countdown to start running when focus is outside shelf")
            return
        }

        // Move keyboard focus into shelf -> pauses countdown
        #expect(win.makeFirstResponder(shelf.smartClassifyButtonForTesting))
        #expect(shelf.isKeyboardFocusInsideShelf())
        guard case .paused = shelf.countdownState else {
            Issue.record("Expected countdown to pause when keyboard focus enters shelf")
            return
        }

        // Advancing time and pointer exit must not hide while keyboard focus stays inside
        shelf.handleHoverChangedForTesting(isHovered: false)
        shelf.advanceCountdownForTesting(by: 6.0)
        #expect(autoHideCount == 0)
        guard case .paused = shelf.countdownState else {
            Issue.record("Expected countdown to remain paused after pointer exit while keyboard focused")
            return
        }

        // Moving keyboard focus outside shelf resumes countdown
        #expect(win.makeFirstResponder(outsideBtn))
        #expect(!shelf.isKeyboardFocusInsideShelf())
        guard case .running = shelf.countdownState else {
            Issue.record("Expected countdown to resume once keyboard focus leaves shelf")
            return
        }

        // Starting countdown while shelf already holds keyboard focus starts paused
        #expect(win.makeFirstResponder(shelf.moreButtonForTesting))
        shelf.startAutoHideCountdown(seconds: 5.0)
        guard case .paused = shelf.countdownState else {
            Issue.record("Expected countdown started during keyboard focus to begin paused")
            return
        }

        // Pinning shelf cancels auto-hide countdown permanently
        shelf.pinShelf()
        #expect(shelf.countdownState == .inactive)
    }

    @MainActor
    @Test("HoverActionMenuController and HoverMenuCoordinator scale rows, headers, and footer at 200% and reflow live")
    func hoverMenuTextScaleResponsiveAndLiveReflow() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let plainItem = HoverMenuActionItem(id: "plain", title: "Sort by Name", symbol: "arrow.up.arrow.down") {}
        let subtitleItem = HoverMenuActionItem(
            id: "sub",
            title: "Auto-Add to Stash",
            symbol: "tray.and.arrow.down",
            badgeText: "On",
            isToggledOn: true,
            subtitle: "Watch Downloads folder"
        ) {}
        let section = HoverMenuActionSection(title: "Options", items: [plainItem, subtitleItem])
        let menuVC = HoverActionMenuController(sections: [section])
        #expect((menuVC as AnyObject) is any TextScaleResponsive)

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 600))
        let anchorBtn = GotooPillButton(title: "Trigger", style: .neutral)
        anchorBtn.frame = NSRect(x: 40, y: 40, width: 80, height: 24)
        root.addSubview(anchorBtn)
        let hostWin = makeHostWindow(contentView: root)
        defer { hostWin.orderOut(nil); hostWin.contentView = nil }

        let coordinator = HoverMenuCoordinator<String>(preferAbove: true)
        coordinator.bypassAppActiveCheckForTesting = true
        defer { coordinator.dismiss() }

        coordinator.presentPinned(menuVC, for: "menu", anchor: anchorBtn)
        #expect(HoverActionRowView.preferredHeight(for: plainItem) == 32)
        #expect(HoverActionRowView.preferredHeight(for: subtitleItem) == 42)
        #expect(menuVC.sectionHeaderViewsForTesting.first?.frame.height == 22)
        #expect(menuVC.footerLabelForTesting.frame.height == 26)
        let height100 = menuVC.preferredContentSize.height

        DesignTokens.configureTextScale(2.0)
        coordinator.applyTextScale()

        let titleFont200 = DesignTokens.fontMedium(12)
        let subFont200 = DesignTokens.fontSmall(10.5)
        let titleLineH = ceil(titleFont200.ascender - titleFont200.descender)
        let subLineH = ceil(subFont200.ascender - subFont200.descender)

        #expect(HoverActionRowView.preferredHeight(for: plainItem) == 64)
        #expect(HoverActionRowView.preferredHeight(for: subtitleItem) == 84)
        #expect(HoverActionRowView.preferredHeight(for: plainItem) > titleLineH)
        #expect(HoverActionRowView.preferredHeight(for: subtitleItem) > titleLineH + subLineH)
        #expect(menuVC.sectionHeaderViewsForTesting.first?.frame.height == 44)
        #expect(menuVC.footerLabelForTesting.frame.height == 52)
        #expect(menuVC.preferredContentSize.height > height100)
        #expect(menuVC.rowViewsForTesting.count == 2)
        #expect(menuVC.rowViewsForTesting[0].nextKeyView === menuVC.rowViewsForTesting[1])
        #expect(menuVC.rowViewsForTesting[1].nextKeyView === menuVC.rowViewsForTesting[0])
    }

    @MainActor
    @Test("DesignTokens.scaledStashShelfHeight and StashShelfView conform to TextScaleResponsive and reflow cleanly at 200%")
    func stashShelfScaledHeightAndTextScaleReflow() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        #expect(DesignTokens.scaledStashShelfHeight(for: 1.0) == DesignTokens.stashShelfHeight)
        #expect(DesignTokens.scaledStashShelfHeight(for: 1.5) == 84)
        #expect(DesignTokens.scaledStashShelfHeight(for: 2.0) == 112)

        DesignTokens.configureTextScale(1.0)
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.scaledStashShelfHeight))
        #expect((shelf as AnyObject) is any TextScaleResponsive)
        shelf.startAutoHideCountdown(seconds: 5.0)
        defer { shelf.cancelAutoHideCountdown() }
        shelf.layoutSubtreeIfNeeded()

        #expect(shelf.titleLabelForTesting.frame.height == 24)
        #expect(shelf.emptyHintLabelForTesting.frame.height == 24)
        #expect(shelf.countdownBadgeViewForTesting.frame.height == 22)
        #expect(shelf.smartClassifyButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)

        DesignTokens.configureTextScale(2.0)
        shelf.frame = NSRect(x: 0, y: 0, width: 960, height: DesignTokens.scaledStashShelfHeight)
        DesignTokens.refreshFonts(in: shelf)
        shelf.layoutSubtreeIfNeeded()

        #expect(DesignTokens.scaledStashShelfHeight == 112)
        #expect(shelf.titleLabelForTesting.frame.height == 48)
        #expect(shelf.emptyHintLabelForTesting.frame.height == 48)
        #expect(shelf.countdownBadgeViewForTesting.frame.height == 44)
        #expect(shelf.smartClassifyButtonForTesting.frame.height == 48)
        #expect(shelf.putHereButtonForTesting.frame.height == 48)
        #expect(shelf.moreButtonForTesting.frame.height == 48)
        #expect(shelf.stackSummaryViewForTesting.frame.height == 64)
    }

    @MainActor
    @Test("Stash popovers enforce >= 24pt pointer targets at 100% and scale cleanly via TextScaleResponsive at 200%")
    func stashPopoversTargetSizesAndTextScaleReflow() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let item = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/doc.pdf"), isDirectory: false, fileSize: 256))
        let itemsVC = StashItemsPopoverController(
            items: [item],
            expireMinutes: 30,
            onRemoveItem: { _ in },
            onRevealItem: { _ in },
            onClearAll: {},
            onClose: {}
        )
        #expect((itemsVC as AnyObject) is any TextScaleResponsive)
        _ = itemsVC.view

        // WCAG 2.5.8 >= 24pt pointer targets at 100%
        #expect(itemsVC.clearAllButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
        #expect(itemsVC.clearAllButtonForTesting.frame.width >= DesignTokens.minPointerTargetSize)
        #expect(itemsVC.rowViewsForTesting.first?.moveBtn.frame.width ?? 0 >= DesignTokens.minPointerTargetSize)
        #expect(itemsVC.rowViewsForTesting.first?.moveBtn.frame.height ?? 0 >= DesignTokens.minPointerTargetSize)

        let suggestion = makeSampleSuggestion(name: "proposal.pdf", selected: true)
        let smartVC = StashSmartClassifyPopoverController(
            suggestions: [suggestion],
            currentScope: .systemFolders,
            onConfirm: { _ in },
            onOpenGhostDiff: { _ in },
            onCancel: {},
            onScopeChanged: { _ in }
        )
        #expect((smartVC as AnyObject) is any TextScaleResponsive)
        _ = smartVC.view

        let check100 = smartVC.rowControlsForTesting.first?.checkBtn
        #expect(check100?.frame.width ?? 0 >= DesignTokens.minPointerTargetSize)
        #expect(check100?.frame.height ?? 0 >= DesignTokens.minPointerTargetSize)

        // Live 200% text scale reflow
        DesignTokens.configureTextScale(2.0)
        itemsVC.applyTextScale()
        smartVC.applyTextScale()

        #expect(itemsVC.clearAllButtonForTesting.frame.height == 48)
        #expect(itemsVC.rowViewsForTesting.first?.frame.height == 92)
        #expect(itemsVC.rowViewsForTesting.first?.nameLabelForTesting.frame.height == 36)
        #expect(itemsVC.rowViewsForTesting.first?.subLabelForTesting.frame.height == 30)
        #expect(itemsVC.footerHintLabelForTesting.frame.height == 56)

        let check200 = smartVC.rowControlsForTesting.first?.checkBtn
        let labels200 = smartVC.rowLabelsForTesting.first
        #expect(check200?.frame.width == 48)
        #expect(check200?.frame.height == 48)
        #expect(smartVC.titleLabelForTesting.frame.height == 40)
        #expect(smartVC.subtitleLabelForTesting.frame.height == 34)
        #expect(labels200?.titleLabel.frame.height == 36)
        #expect(labels200?.subLabel.frame.height == 32)
    }

    @MainActor
    @Test("Smart Classify scope switches and Stash item removals announce on .stash channel and preserve keyboard selection")
    func stashScopeSwitchAndItemRemovalAnnouncementsAndFocus() {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let poster = MockAnnouncementPoster()
        let scheduler = ManualScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            isLowPriorityEnabled: { true }
        )

        // 1. Smart Classify scope switch announces new scope and suggestion count
        let s1 = makeSampleSuggestion(name: "alpha.pdf", selected: true)
        let s2 = makeSampleSuggestion(name: "beta.png", selected: true)
        let smartVC = StashSmartClassifyPopoverController(
            suggestions: [s1],
            currentScope: .systemFolders,
            onConfirm: { _ in },
            onOpenGhostDiff: { _ in },
            onCancel: {},
            onScopeChanged: { _ in },
            announcementService: service
        )
        _ = smartVC.view
        smartVC.updateSuggestions([s1, s2], scope: .activeFolder)
        scheduler.flushAll()

        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)
        #expect(poster.posted[0].message.contains(StashClassifyScope.activeFolder.localizedTitle))
        #expect(poster.posted[0].message.contains("2"))

        // 2. StashItemsPopoverController.removeItemLocally announces remaining count and preserves selection & focus
        let item1 = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/one.txt"), isDirectory: false, fileSize: 10))
        let item2 = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/two.txt"), isDirectory: false, fileSize: 20))
        let item3 = StashItem(entry: FileEntry(url: URL(fileURLWithPath: "/tmp/three.txt"), isDirectory: false, fileSize: 30))

        let itemsVC = StashItemsPopoverController(
            items: [item1, item2, item3],
            expireMinutes: 30,
            onRemoveItem: { _ in },
            onRevealItem: { _ in },
            onClearAll: {},
            onClose: {},
            announcementService: service
        )
        _ = itemsVC.view
        let win = makeHostWindow(contentView: itemsVC.view, width: 420, height: 240)
        defer { win.orderOut(nil); win.contentView = nil }
        itemsVC.refreshKeyViewLoop()

        // Select last row (index 2) and focus it, then remove it -> clamps selection to index 1 and keeps focus
        itemsVC.moveSelection(delta: -1)
        #expect(itemsVC.keyboardSelectedIndexForTesting == 2)
        #expect(win.makeFirstResponder(itemsVC.rowViewsForTesting[2]))

        itemsVC.removeItemLocally(id: item3.id)
        scheduler.flushAll()

        #expect(itemsVC.rowViewsForTesting.count == 2)
        #expect(itemsVC.keyboardSelectedIndexForTesting == 1)
        #expect(win.firstResponder === itemsVC.rowViewsForTesting[1])
        #expect(poster.posted.count == 2)
        #expect(poster.posted[1].priority == .medium)
        #expect(poster.posted[1].message.contains("2"))
    }
}
