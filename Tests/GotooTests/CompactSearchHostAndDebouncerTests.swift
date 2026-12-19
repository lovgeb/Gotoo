import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("CompactSearchHostAndDebouncerTests")
struct CompactSearchHostAndDebouncerTests {

    @MainActor
    private func makeHostWindow(width: CGFloat = 640, height: CGFloat = 420) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        win.orderFront(nil)
        return win
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval, condition: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(Int(timeout * 1000)))
        while !condition() {
            let isPastDeadline = clock.now >= deadline
            try? await Task.sleep(for: .milliseconds(10))
            // Drain already-due DispatchQueue.main work (such as debouncer asyncAfter callbacks)
            // before declaring timeout, so heavy parallel MainActor contention cannot starve the timer.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    continuation.resume()
                }
            }
            if isPastDeadline {
                break
            }
        }
        return condition()
    }

    // MARK: - SearchQueryDebouncer

    @MainActor
    @Test("SearchQueryDebouncer dispatches immediately for empty queries and non-positive intervals")
    func debouncerImmediateDispatch() {
        var dispatched: [(query: String, scope: SearchScope)] = []
        let debouncer = SearchQueryDebouncer(interval: 0.2) { query, scope in
            dispatched.append((query, scope))
        }

        // Empty and whitespace-only queries bypass the debounce timer even when interval > 0.
        let deferredEmpty = debouncer.schedule(query: "", scope: .currentFolder)
        let deferredWhitespace = debouncer.schedule(query: "   ", scope: .spotlight)
        #expect(deferredEmpty == false)
        #expect(deferredWhitespace == false)
        #expect(debouncer.pending == nil)
        #expect(dispatched.count == 2)
        #expect(dispatched[0].query == "")
        #expect(dispatched[0].scope == .currentFolder)
        #expect(dispatched[1].query == "   ")
        #expect(dispatched[1].scope == .spotlight)

        // Non-positive intervals dispatch synchronously for non-empty queries as well.
        debouncer.interval = 0
        let deferredZero = debouncer.schedule(query: "invoice", scope: .currentFolder)
        #expect(deferredZero == false)
        #expect(debouncer.pending == nil)
        #expect(dispatched.last?.query == "invoice")

        debouncer.interval = -0.1
        let deferredNegative = debouncer.schedule(query: "report", scope: .spotlight)
        #expect(deferredNegative == false)
        #expect(debouncer.pending == nil)
        #expect(dispatched.last?.query == "report")
        #expect(dispatched.last?.scope == .spotlight)
    }

    @MainActor
    @Test("SearchQueryDebouncer coalesces rapid queries when interval is positive")
    func debouncerCoalescesRapidQueries() async throws {
        var dispatched: [(query: String, scope: SearchScope)] = []
        let debouncer = SearchQueryDebouncer(interval: 0.04) { query, scope in
            dispatched.append((query, scope))
        }

        let deferred1 = debouncer.schedule(query: "re", scope: .currentFolder)
        let deferred2 = debouncer.schedule(query: "rep", scope: .currentFolder)
        let deferred3 = debouncer.schedule(query: "report", scope: .spotlight)

        #expect(deferred1 == true)
        #expect(deferred2 == true)
        #expect(deferred3 == true)
        #expect(dispatched.isEmpty)
        #expect(debouncer.pending?.query == "report")
        #expect(debouncer.pending?.scope == .spotlight)

        let fired = await waitUntil(timeout: 5.0) {
            dispatched.count == 1
        }
        #expect(fired == true)
        #expect(dispatched.count == 1)
        let first = try #require(dispatched.first)
        #expect(first.query == "report")
        #expect(first.scope == .spotlight)
        #expect(debouncer.pending == nil)
    }

    @MainActor
    @Test("SearchQueryDebouncer cancel prevents pending query from firing")
    func debouncerCancelPreventsDispatch() async {
        var dispatched: [(query: String, scope: SearchScope)] = []
        let debouncer = SearchQueryDebouncer(interval: 0.04) { query, scope in
            dispatched.append((query, scope))
        }

        let deferred = debouncer.schedule(query: "draft", scope: .currentFolder)
        #expect(deferred == true)
        #expect(debouncer.pending?.query == "draft")

        debouncer.cancel()
        #expect(debouncer.pending == nil)

        try? await Task.sleep(for: .milliseconds(90))
        #expect(dispatched.isEmpty)
    }

    @MainActor
    @Test("SearchQueryDebouncer flush dispatches pending query once and clears timer")
    func debouncerFlushDispatchesOnce() async {
        var dispatched: [(query: String, scope: SearchScope)] = []
        let debouncer = SearchQueryDebouncer(interval: 0.05) { query, scope in
            dispatched.append((query, scope))
        }

        let deferred = debouncer.schedule(query: "notes", scope: .spotlight)
        #expect(deferred == true)
        #expect(dispatched.isEmpty)

        debouncer.flush()
        #expect(debouncer.pending == nil)
        #expect(dispatched.count == 1)
        #expect(dispatched[0].query == "notes")
        #expect(dispatched[0].scope == .spotlight)

        // Calling flush again or waiting past the interval must not re-fire.
        debouncer.flush()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(dispatched.count == 1)
    }

    // MARK: - Host Debounce Interval & Typography Propagation

    @MainActor
    @Test("StatusBarView propagates searchDebounceInterval and typographyTier to CompactSearchPopoverController on creation and reopen")
    func statusBarPropagatesDebounceIntervalAndTypography() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 28))
        hostWindow.contentView?.addSubview(statusBar)
        statusBar.setSidebarVisible(false)
        statusBar.setTypographyTier(.compact)
        statusBar.searchDebounceInterval = 0.08
        statusBar.layoutSubtreeIfNeeded()

        statusBar.focusSearch()
        let popover = try #require(statusBar.compactSearchPopoverForTesting)
        defer { popover.closePopover(reason: .hostWindowEvent) }

        #expect(statusBar.isCompactSearchPopoverShownForTesting == true)
        #expect(popover.searchDebounceInterval == 0.08)
        #expect(popover.currentTypographyTier == .compact)

        popover.closePopover(reason: .hostWindowEvent)
        #expect(statusBar.isCompactSearchPopoverShownForTesting == false)

        statusBar.setTypographyTier(.tight)
        statusBar.searchDebounceInterval = 0.15
        statusBar.focusSearch()

        #expect(statusBar.isCompactSearchPopoverShownForTesting == true)
        #expect(popover.searchDebounceInterval == 0.15)
        #expect(popover.currentTypographyTier == .tight)
    }

    @MainActor
    @Test("SidebarView propagates searchDebounceInterval and typographyTier to CompactSearchPopoverController on creation and reopen")
    func sidebarPropagatesDebounceIntervalAndTypography() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 380))
        hostWindow.contentView?.addSubview(sidebar)
        sidebar.setCompactRail(true)
        sidebar.setTypographyTier(.compact)
        sidebar.searchDebounceInterval = 0.07
        sidebar.layoutSubtreeIfNeeded()

        sidebar.focusSearch()
        let popover = try #require(sidebar.compactSearchPopoverForTesting)
        defer { popover.closePopover(reason: .hostWindowEvent) }

        #expect(sidebar.isCompactSearchPopoverShownForTesting == true)
        #expect(popover.searchDebounceInterval == 0.07)
        #expect(popover.currentTypographyTier == .compact)

        popover.closePopover(reason: .hostWindowEvent)
        #expect(sidebar.isCompactSearchPopoverShownForTesting == false)

        sidebar.setTypographyTier(.tight)
        sidebar.searchDebounceInterval = 0.14
        sidebar.focusSearch()

        #expect(sidebar.isCompactSearchPopoverShownForTesting == true)
        #expect(popover.searchDebounceInterval == 0.14)
        #expect(popover.currentTypographyTier == .tight)
    }
}
