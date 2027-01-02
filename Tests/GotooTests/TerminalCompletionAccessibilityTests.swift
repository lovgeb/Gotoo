import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Terminal Completion Popup Accessibility & Text Scale", .serialized)
struct TerminalCompletionAccessibilityTests {

    @MainActor
    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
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
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }
    }

    @MainActor
    private final class ManualTestScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        var pendingCount: Int {
            entries.filter { !$0.isCancelled }.count
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    private func makeAnnouncementHarness() -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
        scheduler: ManualTestScheduler
    ) {
        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )
        return (service, poster, scheduler)
    }

    private func makeSuggestion(_ command: String, count: Int = 2, scopeMatched: Bool = true) -> TerminalCommandSuggestion {
        TerminalCommandSuggestion(
            command: command,
            ghostSuffix: "",
            score: 100,
            count: count,
            lastUsedAt: Date(),
            scopeMatched: scopeMatched,
            source: .gotoo,
            matchedRanges: []
        )
    }

    // MARK: - 1. Tab / Shift-Tab Focus Traversal & Ctrl+R Scope Toggle

    @MainActor
    @Test("History search does not trap Tab/Shift-Tab and wires sequential nextKeyView loop")
    func tabFocusTraversalAndCtrlRScopeShortcut() {
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 220))
        let suggestions = [makeSuggestion("git status"), makeSuggestion("git diff", count: 1)]
        popup.configure(
            mode: .historySearch,
            suggestions: suggestions,
            selectedIndex: 0,
            limitToCurrentScope: true,
            scopeLabel: "Gotoo"
        )

        let dummyTextView = NSTextView(frame: .zero)
        #expect(!popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(!popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        #expect(popup.limitToCurrentScope == true)

        // Sequential key-view loop: searchField.textField -> scopeButton -> listView -> searchField.textField
        let listView = popup.suggestionListViewForTesting
        #expect(listView.isKeyboardFocusable == true)
        #expect(popup.searchField.textField.nextKeyView === popup.scopeButton)
        #expect(popup.scopeButton.nextKeyView === listView)
        #expect(listView.nextKeyView === popup.searchField.textField)

        // Scope tooltip & footer hint advertise ⌃R instead of Tab
        let tooltip = popup.scopeButton.toolTip ?? ""
        #expect(tooltip.contains("⌃R"))
        #expect(!tooltip.contains("Tab"))

        let footerHint = popup.footerViewForTesting.hintText
        #expect(footerHint.contains("⌃R"))
        #expect(!footerHint.contains("Tab"))

        // Ctrl+R / toggleScopeFromKeyboard still toggles scope
        var lastQueryScope: Bool?
        popup.onQueryChanged = { _, limitToScope in
            lastQueryScope = limitToScope
        }
        popup.toggleScopeFromKeyboard()
        #expect(popup.limitToCurrentScope == false)
        #expect(lastQueryScope == false)

        // When suggestions become empty, listView is not focusable and Tab cycles cleanly between searchField and scopeButton
        popup.configure(
            mode: .historySearch,
            suggestions: [],
            selectedIndex: 0,
            limitToCurrentScope: false,
            scopeLabel: "Gotoo"
        )
        #expect(listView.isKeyboardFocusable == false)
        #expect(popup.searchField.textField.nextKeyView === popup.scopeButton)
        #expect(popup.scopeButton.nextKeyView === popup.searchField.textField)
        #expect(listView.nextKeyView == nil)
    }

    // MARK: - 2. Delete Target Size & Non-Overlapping Geometry

    @MainActor
    @Test("Inline delete hit target is at least 24x24pt and scales with rowHeight without overflowing row bounds")
    func deleteHitTargetMeetsMinimumPointerSizeAndScales() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 220))
        let suggestions = [
            makeSuggestion("swift test --filter TerminalCompletionPopupAccessibilityTests", count: 12),
            makeSuggestion("git status", count: 3),
        ]
        popup.configure(mode: .historySearch, suggestions: suggestions, selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            popup.applyTextScale()
            popup.frame = NSRect(x: 0, y: 0, width: 340, height: popup.preferredHeight())
            popup.layoutSubtreeIfNeeded()

            let listView = popup.suggestionListViewForTesting
            let expectedRowH = DesignTokens.scaledRowHeight(24)
            #expect(listView.rowHeight == expectedRowH)

            let del0 = listView.deleteRect(forRow: 0)
            let del1 = listView.deleteRect(forRow: 1)
            #expect(del0.width >= DesignTokens.minPointerTargetSize)
            #expect(del0.height >= DesignTokens.minPointerTargetSize)
            #expect(del0.width == expectedRowH)
            #expect(del0.height == expectedRowH)
            #expect(del0.maxX <= listView.bounds.width)
            #expect(del0.maxY <= del1.minY)
        }
    }

    // MARK: - 3. VoiceOver Semantics (Search Label, Empty State Proxy, Footer)

    @MainActor
    @Test("VoiceOver exposes search field label, empty-state staticText proxy, and footer bar hints")
    func voiceOverSemanticsForSearchEmptyStateAndFooter() throws {
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        #expect(
            popup.searchField.textField.accessibilityLabel()
                == GotooL10n.text("terminal.completion.historySearchA11y", defaultValue: "Search terminal command history")
        )

        // Empty state exposes staticText proxy element
        popup.configure(mode: .historySearch, suggestions: [], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        let emptyChildren = try #require(popup.suggestionListViewForTesting.accessibilityChildren())
        #expect(emptyChildren.count == 1)
        let emptyProxy = try #require(emptyChildren.first as? GotooAccessibilityProxyElement)
        #expect(emptyProxy.accessibilityRole() == .staticText)
        #expect(emptyProxy.accessibilityLabel() == GotooL10n.text("terminal.completion.empty", defaultValue: "No matching command history"))

        // Footer bar exposes NSAccessibility metadata in both modes
        let footer = popup.footerViewForTesting
        #expect(footer.isAccessibilityElement() == true)
        #expect(footer.accessibilityRole() == .staticText)
        #expect(footer.accessibilityLabel() == footer.hintText)
        let historyFooterLabel = footer.accessibilityLabel() ?? ""
        #expect(historyFooterLabel.contains("⌃R"))

        popup.configure(mode: .inlineSuggestions, suggestions: [makeSuggestion("ls -la")], selectedIndex: 0)
        let inlineFooterLabel = footer.accessibilityLabel() ?? ""
        #expect(inlineFooterLabel == footer.hintText)
        #expect(inlineFooterLabel.contains("Esc"))
    }

    // MARK: - 4. Debounced Accessibility Announcements

    @MainActor
    @Test("AccessibilityAnnouncementChannel.terminalCompletion debounces 0.25s, posts in visible historySearch, and cancels on hide/dismiss")
    func debouncedTerminalCompletionAnnouncements() {
        #expect(AccessibilityAnnouncementChannel.terminalCompletion.defaultDebounceInterval == 0.25)

        let (service, poster, scheduler) = makeAnnouncementHarness()
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        popup.announcementService = service

        // Inline suggestions must NOT announce
        popup.isHidden = false
        popup.configure(mode: .inlineSuggestions, suggestions: [makeSuggestion("git status")], selectedIndex: 0)
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty)

        // Hidden historySearch must NOT announce
        popup.isHidden = true
        popup.configure(mode: .historySearch, suggestions: [makeSuggestion("git status")], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty)

        // Visible historySearch debounces rapid updates and posts latest result count after 0.25s
        popup.isHidden = false
        popup.configure(mode: .historySearch, suggestions: [makeSuggestion("git status")], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        scheduler.advance(by: 0.1)
        #expect(poster.posted.isEmpty)

        popup.configure(
            mode: .historySearch,
            suggestions: [makeSuggestion("git status"), makeSuggestion("git diff"), makeSuggestion("git log")],
            selectedIndex: 0,
            limitToCurrentScope: true,
            scopeLabel: "Gotoo"
        )
        scheduler.advance(by: 0.2)
        #expect(poster.posted.isEmpty)

        scheduler.advance(by: 0.06)
        #expect(poster.posted.count == 1)
        #expect(
            poster.posted[0].message
                == GotooL10n.format("terminal.completion.a11y.matchCountFormat", defaultValue: "Found %lld matching commands", Int64(3))
        )
        #expect(poster.posted[0].priority == .low)

        // Empty results announce empty-state message after 0.25s
        popup.configure(mode: .historySearch, suggestions: [], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        scheduler.advance(by: 0.26)
        #expect(poster.posted.count == 2)
        #expect(poster.posted[1].message == GotooL10n.text("terminal.completion.empty", defaultValue: "No matching command history"))

        // Hiding popup cancels pending announcement
        popup.configure(mode: .historySearch, suggestions: [makeSuggestion("pwd")], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        #expect(scheduler.pendingCount == 1)
        popup.isHidden = true
        scheduler.advance(by: 0.5)
        #expect(poster.posted.count == 2)

        // Escape dismissal cancels pending announcement
        popup.isHidden = false
        popup.configure(mode: .historySearch, suggestions: [makeSuggestion("pwd")], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        #expect(scheduler.pendingCount == 1)
        let dummyTextView = NSTextView(frame: .zero)
        _ = popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        scheduler.advance(by: 0.5)
        #expect(poster.posted.count == 2)
    }

    // MARK: - 5. Text Scaling (100% / 150% / 200%) & Clamping in EmbeddedTerminalPanelView

    @MainActor
    @Test("TerminalCompletionPopupView scales preferredHeight and controls at 100%, 150%, and 200% and clamps inside short terminal panels")
    func textScalingAndEmbeddedTerminalClamping() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let suggestions = (1...8).map { makeSuggestion("echo command-\($0)", count: $0) }

        DesignTokens.configureTextScale(1.0)
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 220))
        popup.configure(mode: .historySearch, suggestions: suggestions, selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        let h100 = popup.preferredHeight()
        let expected100: CGFloat = 38 + 8 * 24 + 6 + 22
        #expect(h100 == expected100)

        DesignTokens.configureTextScale(1.5)
        popup.applyTextScale()
        let h150 = popup.preferredHeight()
        #expect(h150 > h100)
        #expect(popup.suggestionListViewForTesting.rowHeight == DesignTokens.scaledRowHeight(24))
        #expect(popup.searchField.frame.height >= popup.searchField.intrinsicContentSize.height)

        DesignTokens.configureTextScale(2.0)
        popup.applyTextScale()
        let h200 = popup.preferredHeight()
        #expect(h200 > h150)
        #expect(popup.suggestionListViewForTesting.rowHeight == 48)
        #expect(popup.searchField.frame.height >= popup.searchField.intrinsicContentSize.height)

        // Short EmbeddedTerminalPanelView must clamp height to available space so scrollView scrolls vertically
        DesignTokens.configureTextScale(1.0)
        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 260))
        panel.layoutSubtreeIfNeeded()
        panel.showCompletionPopupForTesting(mode: .historySearch, suggestions: suggestions, limitToCurrentScope: true, scopeLabel: "Gotoo")
        let frameAt100 = panel.completionPopup.frame

        DesignTokens.configureTextScale(2.0)
        panel.applyTextScale()
        panel.layoutSubtreeIfNeeded()
        panel.completionPopup.layoutSubtreeIfNeeded()

        let frameAt200 = panel.completionPopup.frame
        #expect(panel.completionPopup.preferredHeight() > frameAt200.height)
        #expect(frameAt200.height >= frameAt100.height)
        #expect(frameAt200.maxY <= panel.cardContainerBounds.height)

        let listView = panel.completionPopup.suggestionListViewForTesting
        let scrollView = try #require(listView.enclosingScrollView)
        #expect(listView.frame.height > scrollView.frame.height)
        #expect(scrollView.frame.maxY <= panel.completionPopup.footerViewForTesting.frame.minY + 0.5)
    }
}
