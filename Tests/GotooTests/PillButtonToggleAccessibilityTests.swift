import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("WCAG 2.2 SC 4.1.2 GotooPillButton Toggle Accessibility Tests", .serialized)
@MainActor
struct PillButtonToggleAccessibilityTests {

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

    @Test("Toggleable GotooPillButton reports .toggle subrole and 1/0 accessibilityValue")
    func toggleablePillReportsToggleSubroleAndStateValues() {
        _ = NSApplication.shared

        let pill = GotooPillButton(title: "当前目录", style: .ghost, isToggleable: true)
        #expect(pill.isToggleable == true)
        #expect(pill.isToggledOn == false)
        #expect(pill.accessibilityRole() == .button)
        #expect(pill.accessibilitySubrole() == .toggle)
        #expect((pill.accessibilityValue() as? Int) == 0)

        pill.isToggledOn = true
        #expect(pill.accessibilityRole() == .button)
        #expect(pill.accessibilitySubrole() == .toggle)
        #expect((pill.accessibilityValue() as? Int) == 1)

        pill.isToggledOn = false
        #expect(pill.accessibilitySubrole() == .toggle)
        #expect((pill.accessibilityValue() as? Int) == 0)
    }

    @Test("Momentary GotooPillButton keeps .button role with nil subrole and nil value")
    func momentaryPillReportsButtonRoleWithoutToggleSemantics() {
        _ = NSApplication.shared

        let pill = GotooPillButton(title: "确定", style: .accent)
        #expect(pill.isToggleable == false)
        #expect(pill.isToggledOn == false)
        #expect(pill.accessibilityRole() == .button)
        #expect(pill.accessibilitySubrole() == nil)
        #expect(pill.accessibilityValue() == nil)
    }

    @Test("Momentary GotooPillButton falls back to toggle semantics only when isToggledOn is true")
    func defensiveFallbackExposesToggleSemanticsWhenMomentaryPillIsToggledOn() {
        _ = NSApplication.shared

        let pill = GotooPillButton(title: "提示操作", style: .neutral)
        #expect(pill.accessibilityRole() == .button)
        #expect(pill.accessibilitySubrole() == nil)
        #expect(pill.accessibilityValue() == nil)

        pill.isToggledOn = true
        #expect(pill.accessibilityRole() == .button)
        #expect(pill.accessibilitySubrole() == .toggle)
        #expect((pill.accessibilityValue() as? Int) == 1)

        pill.isToggledOn = false
        #expect(pill.accessibilitySubrole() == nil)
        #expect(pill.accessibilityValue() == nil)
    }

    @Test("Changing isToggledOn posts .valueChanged once per transition and skips unchanged assignments")
    func toggledOnPostsValueChangedOnlyOnStateTransition() {
        _ = NSApplication.shared

        let pill = GotooPillButton(title: "递归扫描", style: .ghost, isToggleable: true)
        var posted: [NSAccessibility.Notification] = []
        pill.onAccessibilityNotificationPostedForTesting = { notification in
            posted.append(notification)
        }

        pill.isToggledOn = false
        #expect(posted.isEmpty)

        pill.isToggledOn = true
        #expect(posted == [.valueChanged])

        pill.isToggledOn = true
        #expect(posted == [.valueChanged])

        pill.isToggledOn = false
        #expect(posted == [.valueChanged, .valueChanged])

        pill.isToggledOn = false
        #expect(posted == [.valueChanged, .valueChanged])
    }

    @Test("Stateful views opt into toggleable GotooPillButton while momentary pills remain quiet")
    func statefulViewsOptInToggleablePillButtonsAndKeepMomentaryPillsQuiet() throws {
        _ = NSApplication.shared

        let searchBar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 640, height: SearchFilterBarView.barHeight))
        let searchPills: [GotooPillButton] = findViews(in: searchBar)
        let toggleableSearchPills = searchPills.filter(\.isToggleable)
        let momentarySearchPills = searchPills.filter { !$0.isToggleable }
        #expect(toggleableSearchPills.count == 3)
        #expect(momentarySearchPills.count == 2)
        for pill in toggleableSearchPills {
            #expect(pill.accessibilitySubrole() == .toggle)
        }
        #expect(toggleableSearchPills.filter { ($0.accessibilityValue() as? Int) == 1 }.count == 1)
        #expect(toggleableSearchPills.filter { ($0.accessibilityValue() as? Int) == 0 }.count == 2)
        for pill in momentarySearchPills {
            #expect(pill.accessibilitySubrole() == nil)
            #expect(pill.accessibilityValue() == nil)
        }

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 640, height: DesignTokens.statusBarHeight))
        let statusPills: [GotooPillButton] = findViews(in: statusBar)
        let toggleableStatusPills = statusPills.filter(\.isToggleable)
        #expect(toggleableStatusPills.count == 5)
        for pill in toggleableStatusPills {
            #expect(pill.accessibilitySubrole() == .toggle)
            #expect((pill.accessibilityValue() as? Int) == 0)
        }
        let paneHeader = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.paneHeaderHeight))
        let headerPills: [GotooPillButton] = findViews(in: paneHeader)
        let organizePill = try #require(
            headerPills.first { $0.title == GotooL10n.text("paneHeader.aiOrganize.title", defaultValue: "AI Organize") }
        )
        #expect(organizePill.isToggleable == false)
        #expect(organizePill.accessibilitySubrole() == nil)
        #expect(organizePill.accessibilityValue() == nil)

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarMinWidth, height: 480))
        let searchTrigger = sidebar.searchTriggerButtonForTesting
        #expect(searchTrigger.isToggleable == true)
        #expect(searchTrigger.accessibilitySubrole() == .toggle)
        #expect((searchTrigger.accessibilityValue() as? Int) == 0)

        let completionPopup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        completionPopup.configure(mode: .historySearch, suggestions: [], limitToCurrentScope: true)
        #expect(completionPopup.scopeButton.isToggleable == true)
        #expect(completionPopup.scopeButton.accessibilitySubrole() == .toggle)
        #expect((completionPopup.scopeButton.accessibilityValue() as? Int) == 1)
        completionPopup.configure(mode: .historySearch, suggestions: [], limitToCurrentScope: false)
        #expect((completionPopup.scopeButton.accessibilityValue() as? Int) == 0)

        let stashShelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 520, height: 44))
        let stashPills: [GotooPillButton] = findViews(in: stashShelf)
        #expect(stashPills.count == 3)
        for pill in stashPills {
            #expect(pill.isToggleable)
            #expect(pill.accessibilitySubrole() == .toggle)
            #expect((pill.accessibilityValue() as? Int) == 0)
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-pill-a11y-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dedupeWC = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        let dedupePills: [GotooPillButton] = findViews(in: dedupeWC.embeddedHeaderAccessoryView)
        let toggleableDedupePills = dedupePills.filter(\.isToggleable)
        let momentaryDedupePills = dedupePills.filter { !$0.isToggleable }
        #expect(toggleableDedupePills.count == 1)
        #expect(momentaryDedupePills.count == 3)
        #expect(toggleableDedupePills[0].accessibilitySubrole() == .toggle)
        #expect((toggleableDedupePills[0].accessibilityValue() as? Int) == 0)
        for pill in momentaryDedupePills {
            #expect(pill.accessibilitySubrole() == nil)
            #expect(pill.accessibilityValue() == nil)
        }
    }
}
