import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Shared Shape-Coded Button Badge Accessibility & Text Scale Tests", .serialized)
@MainActor
struct ButtonBadgeAccessibilityAndScaleTests {

    // MARK: - Non-Color Shape & Glyph Cues (WCAG 2.2 SC 1.4.1)

    @Test("Every indicator tone maps to a distinct non-color badge shape, prefix, and dot shape")
    func indicatorTonesExposeDistinctNonColorCues() {
        #expect(GotooButtonBadgePresenter.badgeShape(for: .danger) == .notchedRoundedSquare)
        #expect(GotooButtonBadgePresenter.badgeShape(for: .accent) == .capsule)
        #expect(GotooButtonBadgePresenter.badgeShape(for: .success) == .chamferedHexagon)

        #expect(GotooButtonBadgePresenter.badgeTextPrefix(for: .danger) == "!")
        #expect(GotooButtonBadgePresenter.badgeTextPrefix(for: .accent) == "")
        #expect(GotooButtonBadgePresenter.badgeTextPrefix(for: .success) == "✓")

        #expect(GotooButtonBadgePresenter.formattedBadgeText(count: 3, tone: .danger, maxDisplayCount: 99) == "!3")
        #expect(GotooButtonBadgePresenter.formattedBadgeText(count: 3, tone: .accent, maxDisplayCount: 99) == "3")
        #expect(GotooButtonBadgePresenter.formattedBadgeText(count: 3, tone: .success, maxDisplayCount: 99) == "✓3")

        #expect(GotooButtonBadgePresenter.indicatorDotShape(for: .danger) == .notchedSquareAlert)
        #expect(GotooButtonBadgePresenter.indicatorDotShape(for: .accent) == .circle)
        #expect(GotooButtonBadgePresenter.indicatorDotShape(for: .success) == .diamondCheckmark)
        #expect(GotooButtonBadgePresenter.indicatorDotShape(for: .warning) == .warningTriangle)
        #expect(GotooButtonBadgePresenter.indicatorDotShape(for: .neutral) == .hollowRing)
    }

    @Test("Differentiate without color reinforces indicator dot sizing within container bounds")
    func differentiateWithoutColorReinforcesDotGeometry() throws {
        let bounds = NSRect(x: 0, y: 0, width: 24, height: 24)
        let standard = try #require(
            GotooButtonBadgePresenter.measureIndicatorDotLayout(
                tone: .success,
                in: bounds,
                isFlipped: true,
                textScale: 1.0,
                differentiateWithoutColor: false
            )
        )
        let reinforced = try #require(
            GotooButtonBadgePresenter.measureIndicatorDotLayout(
                tone: .success,
                in: bounds,
                isFlipped: true,
                textScale: 1.0,
                differentiateWithoutColor: true
            )
        )
        #expect(standard.shape == .diamondCheckmark)
        #expect(reinforced.shape == .diamondCheckmark)
        #expect(reinforced.rect.width > standard.rect.width)
        #expect(bounds.contains(reinforced.rect))
    }

    // MARK: - Dynamic Text-Measured Sizing (WCAG 2.2 SC 1.4.4)

    @Test("Badge rects expand from 100% to 200% text scale and stay unclipped inside button bounds")
    func badgeRectsScaleWithoutClippingAcrossTextScales() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let expandedBounds = NSRect(x: 0, y: 0, width: 52, height: 48)
        let compactBounds = NSRect(x: 0, y: 0, width: 24, height: 20)

        DesignTokens.configureTextScale(1.0)
        let layout1x = try #require(
            GotooButtonBadgePresenter.measureBadgeLayout(
                count: 12,
                tone: .danger,
                in: expandedBounds,
                baseFont: DesignTokens.fontMicro(9),
                maxDisplayCount: 99,
                minHeight: 13,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: false
            )
        )
        #expect(layout1x.text == "!12")
        #expect(layout1x.rect.width >= layout1x.measuredTextSize.width)
        #expect(layout1x.rect.height >= layout1x.measuredTextSize.height)
        #expect(expandedBounds.contains(layout1x.rect))

        DesignTokens.configureTextScale(1.5)
        let layout15x = try #require(
            GotooButtonBadgePresenter.measureBadgeLayout(
                count: 12,
                tone: .danger,
                in: expandedBounds,
                baseFont: DesignTokens.fontMicro(9),
                maxDisplayCount: 99,
                minHeight: 13,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: false
            )
        )
        #expect(layout15x.rect.height > layout1x.rect.height)
        #expect(layout15x.rect.width > layout1x.rect.width)
        #expect(layout15x.rect.width >= layout15x.measuredTextSize.width)
        #expect(layout15x.rect.height >= layout15x.measuredTextSize.height)
        #expect(expandedBounds.contains(layout15x.rect))

        DesignTokens.configureTextScale(2.0)
        let layout2x = try #require(
            GotooButtonBadgePresenter.measureBadgeLayout(
                count: 12,
                tone: .danger,
                in: expandedBounds,
                baseFont: DesignTokens.fontMicro(9),
                maxDisplayCount: 99,
                minHeight: 13,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: false
            )
        )
        #expect(layout2x.rect.height > layout15x.rect.height)
        #expect(layout2x.rect.width > layout15x.rect.width)
        #expect(layout2x.rect.width >= layout2x.measuredTextSize.width)
        #expect(layout2x.rect.height >= layout2x.measuredTextSize.height)
        #expect(expandedBounds.contains(layout2x.rect))

        // Compact 24x20 button at 200% scale clamps cleanly and abbreviates overflow without clipping
        for count in [1, 12, 120] {
            for tone: GotooIndicatorTone in [.danger, .accent, .success] {
                let compactLayout = try #require(
                    GotooButtonBadgePresenter.measureBadgeLayout(
                        count: count,
                        tone: tone,
                        in: compactBounds,
                        baseFont: DesignTokens.fontMonoDigits(8.0, weight: .bold),
                        maxDisplayCount: 99,
                        minHeight: 11,
                        trailingInset: 0,
                        topInset: 0,
                        isFlipped: true
                    )
                )
                #expect(compactBounds.contains(compactLayout.rect))
                #expect(compactLayout.rect.width >= compactLayout.measuredTextSize.width)
                #expect(compactLayout.rect.height >= compactLayout.measuredTextSize.height)
            }
        }
    }

    // MARK: - VoiceOver Labels, Help, Toggle Value & Notifications (WCAG 2.2 SC 4.1.2)

    @Test("GotooPillButton exposes badge summary in label/help, preserves toggle value, and posts .titleChanged")
    func pillButtonExposesBadgeAccessibilityAndPostsTitleChanged() throws {
        _ = NSApplication.shared

        let pill = GotooPillButton(
            title: "",
            symbol: "checklist",
            style: .ghost,
            compactIconOnly: true,
            tooltip: "Task Queue",
            isToggleable: true
        )
        var posted: [NSAccessibility.Notification] = []
        pill.onAccessibilityNotificationPostedForTesting = { notification in
            posted.append(notification)
        }

        #expect(pill.accessibilityLabel() == "Task Queue")
        #expect((pill.accessibilityValue() as? Int) == 0)

        pill.badgeCount = 2
        pill.badgeTone = .danger
        #expect(posted == [.titleChanged, .titleChanged])

        let dangerSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 2,
                badgeTone: .danger,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect((pill.accessibilityLabel() ?? "").contains("Task Queue"))
        #expect((pill.accessibilityLabel() ?? "").contains(dangerSummary))
        #expect((pill.accessibilityHelp() ?? "").contains(dangerSummary))

        // Toggle semantics remain intact while badged
        pill.isToggledOn = true
        #expect(pill.accessibilitySubrole() == .toggle)
        #expect((pill.accessibilityValue() as? Int) == 1)

        // Assigning unchanged values skips duplicate notifications
        let countBeforeNoOp = posted.count
        pill.badgeCount = 2
        pill.badgeTone = .danger
        #expect(posted.count == countBeforeNoOp)

        // Switching to success indicator dot posts .titleChanged and updates label
        pill.badgeCount = 0
        pill.showsIndicatorDot = true
        pill.indicatorDotTone = .success
        let dotSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 0,
                badgeTone: .danger,
                showsIndicatorDot: true,
                indicatorDotTone: .success
            )
        )
        #expect((pill.accessibilityLabel() ?? "").contains(dotSummary))
        #expect(posted.filter { $0 == .titleChanged }.count >= 4)
    }

    @Test("IconToolButton exposes badge summary in label/help, preserves toggle value, and posts .titleChanged")
    func iconToolButtonExposesBadgeAccessibilityAndPostsTitleChanged() throws {
        _ = NSApplication.shared

        let btn = IconToolButton(symbol: "tray.and.arrow.down", tooltip: "Stash")
        var posted: [NSAccessibility.Notification] = []
        btn.onAccessibilityNotificationPostedForTesting = { notification in
            posted.append(notification)
        }

        #expect(btn.accessibilityLabel() == "Stash")
        #expect((btn.accessibilityValue() as? Int) == 0)

        btn.badgeCount = 4
        #expect(posted == [.titleChanged])
        let unreadSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 4,
                badgeTone: .accent,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect((btn.accessibilityLabel() ?? "").contains("Stash"))
        #expect((btn.accessibilityLabel() ?? "").contains(unreadSummary))
        #expect((btn.accessibilityHelp() ?? "").contains(unreadSummary))

        btn.isToggledOn = true
        #expect((btn.accessibilityValue() as? Int) == 1)

        btn.badgeTone = .danger
        #expect(posted == [.titleChanged, .titleChanged])
        let alertSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 4,
                badgeTone: .danger,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect((btn.accessibilityLabel() ?? "").contains(alertSummary))
    }

    // MARK: - ToolbarView & StatusBarView Integration

    @Test("ToolbarView exposes live unread counts on pluginBtn, terminalBtn, stashBtn, and overflowBtn")
    func toolbarButtonsExposeLiveBadgeAccessibilityLabels() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSSHActive = state.activeSSHSessionCount
        let prevSSHAlerts = state.unreadSSHAlertCount
        let prevPluginReminders = state.unreadPluginReminderCount
        defer {
            state.activeSSHSessionCount = prevSSHActive
            if prevSSHAlerts == 0 {
                state.markSSHAlertsSeen()
            } else {
                state.unreadSSHAlertCount = prevSSHAlerts
            }
            state.unreadPluginReminderCount = prevPluginReminders
        }

        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 960, height: 40))
        state.activeSSHSessionCount = 2
        state.unreadSSHAlertCount = 0
        state.unreadPluginReminderCount = 3
        toolbar.syncNotificationIndicators()

        let pluginLabel = try #require(toolbar.pluginButtonForTesting.accessibilityLabel())
        let pluginSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 3,
                badgeTone: .accent,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect(pluginLabel.contains("3"))
        #expect(pluginLabel.contains(pluginSummary))

        let terminalActiveLabel = try #require(toolbar.terminalButtonForTesting.accessibilityLabel())
        let activeSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 2,
                badgeTone: .success,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect(terminalActiveLabel.contains(activeSummary))

        state.recordSSHAlert(summary: "SSH disconnect: prod-db")
        toolbar.syncNotificationIndicators()
        let terminalAlertLabel = try #require(toolbar.terminalButtonForTesting.accessibilityLabel())
        let dangerSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 1,
                badgeTone: .danger,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect(terminalAlertLabel.contains(dangerSummary))

        toolbar.stashButtonForTesting.badgeCount = 5
        toolbar.overflowButtonForTesting.badgeCount = 5
        let stashSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 5,
                badgeTone: .accent,
                showsIndicatorDot: false,
                indicatorDotTone: .success
            )
        )
        #expect((toolbar.stashButtonForTesting.accessibilityLabel() ?? "").contains(stashSummary))
        #expect((toolbar.overflowButtonForTesting.accessibilityLabel() ?? "").contains(stashSummary))
    }

    @Test("StatusBarView exposes remote transfer completion count in taskButton tooltip and accessibilityLabel")
    func statusBarTaskButtonExposesRemoteTransferCompletionInTooltipAndAccessibility() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevRemoteCompleted = state.unreadRemoteTransferCompletedCount
        defer {
            state.unreadRemoteTransferCompletedCount = prevRemoteCompleted
        }

        state.unreadRemoteTransferCompletedCount = 2
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: DesignTokens.statusBarHeight))
        statusBar.update(pane: nil, statusText: "Ready", activeTasks: 0, totalTasks: 2)

        #expect(statusBar.taskShowsIndicatorDotForTesting == true)
        let expectedTooltipFragment = String(
            format: GotooL10n.text(
                "statusbar.tasks.remoteTransferCompleted",
                defaultValue: "Task Queue (%d remote transfer(s) completed)"
            ),
            2
        )
        let dotSummary = try #require(
            GotooAccessibilityHelpers.badgeSummary(
                badgeCount: 0,
                badgeTone: .accent,
                showsIndicatorDot: true,
                indicatorDotTone: .success
            )
        )
        #expect((statusBar.taskButtonForTesting.toolTip ?? "").contains(expectedTooltipFragment))
        #expect((statusBar.taskButtonForTesting.accessibilityLabel() ?? "").contains(expectedTooltipFragment))
        #expect((statusBar.taskButtonForTesting.accessibilityLabel() ?? "").contains(dotSummary))
    }
}
