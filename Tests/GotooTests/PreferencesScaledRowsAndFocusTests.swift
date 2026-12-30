import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Preferences Scaled Rows & Focus Restoration Tests", .serialized)
struct PreferencesScaledRowsAndFocusTests {

    @MainActor
    private func collectSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: collectSubviews(in: sub))
        }
        return result
    }

    @MainActor
    private func findView(in root: NSView, identifier rawValue: String) -> NSView? {
        if root.identifier?.rawValue == rawValue {
            return root
        }
        for sub in root.subviews {
            if let found = findView(in: sub, identifier: rawValue) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func activeControlView(in window: NSWindow) -> NSView? {
        guard let responder = window.firstResponder else { return nil }
        if let textView = responder as? NSTextView, let ownerField = textView.delegate as? NSTextField {
            return ownerField
        }
        return responder as? NSView
    }

    @MainActor
    @Test("Preferences header and setting rows scale dynamically at 1.0x, 1.5x, and 2.0x without label clipping")
    func scaledHeaderAndRowsGrowWithoutClippingAt100_150_200() throws {
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
        }

        let pagesToCheck: [PreferencesPageID] = [
            .general,
            .interface,
            .themes,
            .terminal,
            .ai,
            .locations,
            .remoteHosts,
            .developer,
        ]

        for page in pagesToCheck {
            var docHeights: [CGFloat] = []
            for scale in [1.0, 1.5, 2.0] {
                AppState.shared.applyTextScale(scale)
                prefs.applyTheme()
                prefs.showPage(page)

                let detail = prefs.detailContainerForTesting
                let titleLabel = prefs.headerTitleLabelForTesting
                let subtitleLabel = prefs.headerSubtitleLabelForTesting
                let hairline = prefs.headerHairlineForTesting

                #expect(titleLabel.frame.height > 0)
                #expect(subtitleLabel.frame.height > 0)
                #expect(titleLabel.frame.maxY <= detail.bounds.height + 1.0)
                #expect(titleLabel.frame.minY >= subtitleLabel.frame.maxY - 1.0)
                #expect(subtitleLabel.frame.minY >= hairline.frame.maxY - 1.0)
                #expect(hairline.frame.height == DesignTokens.strokeHairline)

                let doc = prefs.bodyDocForTesting
                docHeights.append(doc.frame.height)

                for groupBox in doc.subviews {
                    for row in groupBox.subviews where row.isFlipped && !row.isHidden {
                        for sub in row.subviews {
                            guard let label = sub as? NSTextField,
                                !label.isHidden,
                                !label.isEditable,
                                !label.stringValue.isEmpty
                            else { continue }
                            #expect(
                                label.frame.minY >= -1.0 && label.frame.maxY <= row.bounds.height + 1.0,
                                "Label '\(label.stringValue)' clipped in page \(page) at \(scale)x: frame=\(label.frame) rowH=\(row.bounds.height)"
                            )
                        }
                    }
                }
            }

            #expect(docHeights.count == 3)
            #expect(docHeights[1] > docHeights[0], "Page \(page) did not grow from 1.0x (\(docHeights[0])) to 1.5x (\(docHeights[1]))")
            #expect(docHeights[2] > docHeights[1], "Page \(page) did not grow from 1.5x (\(docHeights[1])) to 2.0x (\(docHeights[2]))")
        }
    }

    @MainActor
    @Test("Per-Path AI Permissions rows scale dynamically and expose folder-specific delete button accessibilityLabel")
    func perPathAIPermissionRowsScaleAndExposeFolderSpecificRemoveAccessibilityLabel() throws {
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
        }

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooClientDocs", permission: .allowCloud)
        let rule2 = AIPathPermissionRule(path: "/tmp/GotooPrivateVault", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.pathPermissionRules = [rule1, rule2]
        }

        var rule1RowHeights: [CGFloat] = []
        for scale in [1.0, 1.5, 2.0] {
            AppState.shared.applyTextScale(scale)
            prefs.applyTheme()
            prefs.showPage(.ai)

            let detail = prefs.detailContainerForTesting
            let delBtn1 = try #require(findView(in: detail, identifier: "aipathrule:\(rule1.id.uuidString)") as? NSButton)
            let delBtn2 = try #require(findView(in: detail, identifier: "aipathrule:\(rule2.id.uuidString)") as? NSButton)
            let permPill1 = try #require(findView(in: detail, identifier: "aipathrule.perm:\(rule1.id.uuidString)"))

            let delA11y1 = try #require(delBtn1.accessibilityLabel())
            let delA11y2 = try #require(delBtn2.accessibilityLabel())
            let permA11y1 = try #require(permPill1.accessibilityLabel())
            #expect(delA11y1.contains("GotooClientDocs"))
            #expect(delA11y2.contains("GotooPrivateVault"))
            #expect(permA11y1.contains("GotooClientDocs"))

            let row = try #require(delBtn1.superview)
            rule1RowHeights.append(row.bounds.height)

            for sub in row.subviews {
                guard let label = sub as? NSTextField, !label.isHidden, !label.stringValue.isEmpty else { continue }
                #expect(label.frame.minY >= -1.0 && label.frame.maxY <= row.bounds.height + 1.0)
                #expect(!label.frame.intersects(permPill1.frame))
                #expect(!label.frame.intersects(delBtn1.frame))
            }
        }

        #expect(rule1RowHeights.count == 3)
        #expect(rule1RowHeights[1] > rule1RowHeights[0])
        #expect(rule1RowHeights[2] > rule1RowHeights[1])
    }

    @MainActor
    @Test("In-place showPage rebuilds retain focus across privacyMode, permPill, textScale, font reset, and text fields")
    func inPlaceShowPageRetainsFocusAcrossRebuilds() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooFocusRule", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = [rule1]
            s.terminalFontFamily = "Menlo"
        }

        // 1. privacyMode segmented pill on .ai
        prefs.showPage(.ai)
        let privacySeg = try #require(
            collectSubviews(in: detail).compactMap { $0 as? GotooSegmentedPill }.first { view in
                view.identifier?.rawValue.hasPrefix("aipathrule.perm:") == false
            }
        )
        let privacyID = try #require(privacySeg.identifier)
        #expect(win.makeFirstResponder(privacySeg))
        privacySeg.onSelect?(1)

        let restoredPrivacy = try #require(activeControlView(in: win))
        #expect(restoredPrivacy.isDescendant(of: detail))
        #expect(restoredPrivacy.identifier == privacyID)
        #expect(restoredPrivacy !== privacySeg)

        // 2. Per-Path AI permission pill on .ai
        let permID = "aipathrule.perm:\(rule1.id.uuidString)"
        let permPill = try #require(findView(in: detail, identifier: permID) as? GotooSegmentedPill)
        #expect(win.makeFirstResponder(permPill))
        permPill.onSelect?(1)

        let restoredPerm = try #require(activeControlView(in: win))
        #expect(restoredPerm.isDescendant(of: detail))
        #expect(restoredPerm.identifier?.rawValue == permID)
        #expect(restoredPerm !== permPill)

        // 3. Text field with active NSTextView field editor on .ai
        let capsuleField = try #require(collectSubviews(in: detail).compactMap { $0 as? GotooCapsuleTextField }.first)
        let textFieldID = try #require(capsuleField.textField.identifier)
        #expect(win.makeFirstResponder(capsuleField.textField))
        prefs.showPage(.ai, preserveScroll: true)

        let restoredField = try #require(activeControlView(in: win))
        #expect(restoredField.isDescendant(of: detail))
        #expect(restoredField.identifier == textFieldID)

        // 4. Text scale change via applyTextScale + applyTheme on .interface
        prefs.showPage(.interface)
        let textScaleSeg = try #require(findView(in: detail, identifier: "prefs.interface.textScale.seg") as? GotooSegmentedPill)
        #expect(win.makeFirstResponder(textScaleSeg))
        AppState.shared.applyTextScale(1.5)
        prefs.applyTheme()

        let restoredScaleSeg = try #require(activeControlView(in: win))
        #expect(restoredScaleSeg.isDescendant(of: detail))
        #expect(restoredScaleSeg.identifier?.rawValue == "prefs.interface.textScale.seg")
        #expect(restoredScaleSeg !== textScaleSeg)

        // 5. Terminal font reset on .terminal: focused picker stays focused; focused disabled reset falls back in detail
        prefs.showPage(.terminal)
        let picker = try #require(findView(in: detail, identifier: "fontpicker.terminal"))
        let resetBtn = try #require(findView(in: detail, identifier: "fontpicker.terminal.reset") as? NSButton)
        #expect(resetBtn.isEnabled)
        #expect(win.makeFirstResponder(picker))
        resetBtn.performClick(nil)

        let restoredPicker = try #require(activeControlView(in: win))
        #expect(restoredPicker.isDescendant(of: detail))
        #expect(restoredPicker.identifier?.rawValue == "fontpicker.terminal")

        AppState.shared.updateSettings { $0.terminalFontFamily = "Menlo" }
        prefs.showPage(.terminal, preserveScroll: true)
        let resetBtn2 = try #require(findView(in: detail, identifier: "fontpicker.terminal.reset") as? NSButton)
        #expect(resetBtn2.isEnabled)
        #expect(win.makeFirstResponder(resetBtn2))
        resetBtn2.performClick(nil)

        let fallbackAfterReset = try #require(activeControlView(in: win))
        #expect(fallbackAfterReset.isDescendant(of: detail))
        #expect(fallbackAfterReset !== prefs.sidebarTableForTesting)
    }

    @MainActor
    @Test("Deleting a focused Per-Path AI permission rule moves focus to an eligible neighbor inside detailContainer")
    func deletingFocusedPerPathRuleFallsBackToNeighborInDetailContainer() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let originalSettings = AppState.shared.settings
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting

        let rule1 = AIPathPermissionRule(path: "/tmp/GotooDeleteFirst", permission: .allowCloud)
        let rule2 = AIPathPermissionRule(path: "/tmp/GotooDeleteSecond", permission: .localOnly)
        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.pathPermissionRules = [rule1, rule2]
        }

        prefs.showPage(.ai)
        let delBtn1 = try #require(findView(in: detail, identifier: "aipathrule:\(rule1.id.uuidString)") as? NSButton)
        #expect(win.makeFirstResponder(delBtn1))
        delBtn1.performClick(nil)

        #expect(AppState.shared.settings.ai.pathPermissionRules.count == 1)
        #expect(AppState.shared.settings.ai.pathPermissionRules.first?.id == rule2.id)

        let fallback = try #require(activeControlView(in: win))
        #expect(fallback.isDescendant(of: detail))
        #expect(fallback !== prefs.sidebarTableForTesting)
    }

    @MainActor
    @Test("Switching pages, typing in settings search, or jumping to a search hit does not steal focus into detailContainer")
    func pageSwitchAndSettingsSearchDoNotStealFocusIntoDetailContainer() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting
        let sidebar = prefs.sidebarTableForTesting

        prefs.showPage(.general)
        #expect(win.makeFirstResponder(sidebar))

        prefs.showPage(.themes)
        let afterSwitch = activeControlView(in: win)
        #expect(afterSwitch == nil || !afterSwitch!.isDescendant(of: detail))

        let searchTextField = prefs.settingsSearchFieldForTesting.textField
        #expect(win.makeFirstResponder(searchTextField))
        prefs.applySettingsSearchForTesting("AI")
        let afterSearch = activeControlView(in: win)
        #expect(afterSearch == nil || !afterSearch!.isDescendant(of: detail))

        if !prefs.searchResultPageIDsForTesting.isEmpty {
            prefs.selectSearchHitForTesting(at: 0)
            let afterJump = activeControlView(in: win)
            #expect(afterJump == nil || !afterJump!.isDescendant(of: detail))
        }
    }

    @MainActor
    private final class RecordedProfileSyncAnnouncement {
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
    private final class ProfileSyncAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedProfileSyncAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedProfileSyncAnnouncement(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class ProfileSyncManualScheduler: AccessibilityAnnouncementScheduling {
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

        var now = Date(timeIntervalSince1970: 1_700_000_000)
        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                now = next.fireAt
                next.action()
            }
            now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    @Test("Profile sync error status uses theme.danger across themes and increased contrast")
    func profileSyncErrorStatusUsesThemeDanger() throws {
        let originalSettings = AppState.shared.settings
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
        }

        let errorStatus = ProfileSyncStatus.error("Destination folder is read-only")
        for isDark in [false, true] {
            for increasedContrast in [false, true] {
                let theme = ResolvedTheme.resolve(
                    preset: .classic,
                    isDark: isDark,
                    increasedContrast: increasedContrast
                )
                let color = prefs.profileSyncStatusColor(for: errorStatus, theme: theme)
                #expect(color == theme.danger)
            }
        }

        prefs.profileSyncStatusOverrideForTesting = errorStatus
        prefs.showPage(.locations)
        let statusLabel = try #require(prefs.profileSyncStatusLabelForTesting)
        #expect(statusLabel.textColor == AppState.shared.resolvedTheme.danger)
        #expect(statusLabel.toolTip == errorStatus.localizedDescription)
    }

    @MainActor
    @Test("refreshProfileSyncStatusUI announces syncing, synced, and error once on folderSync channel")
    func profileSyncStatusTransitionsAnnounceOnceOnFolderSync() throws {
        let originalSettings = AppState.shared.settings
        let poster = ProfileSyncAnnouncementPoster()
        let scheduler = ProfileSyncManualScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { scheduler.now },
            isLowPriorityEnabled: { true }
        )

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
        }
        prefs.announcementService = service
        prefs.profileSyncStatusOverrideForTesting = .idle

        let win = try #require(prefs.window)
        prefs.showPage(.locations)

        // Window hidden: status update must not announce.
        prefs.profileSyncStatusOverrideForTesting = .syncing
        prefs.refreshProfileSyncStatusUIForTesting()
        scheduler.advance(by: 0.30)
        #expect(poster.posted.isEmpty)

        // Reset to idle and make window visible on .locations.
        prefs.profileSyncStatusOverrideForTesting = .idle
        prefs.showPage(.locations)
        win.orderFront(nil)
        #expect(win.isVisible)

        // 1. Transition to .syncing (.medium, debounced on .folderSync)
        prefs.profileSyncStatusOverrideForTesting = .syncing
        prefs.refreshProfileSyncStatusUIForTesting()
        prefs.refreshProfileSyncStatusUIForTesting()
        scheduler.advance(by: 0.30)
        #expect(poster.posted.count == 1)
        let syncingAnnouncement = try #require(poster.posted.last)
        #expect(syncingAnnouncement.message == ProfileSyncStatus.syncing.localizedDescription)
        #expect(syncingAnnouncement.priority == .medium)
        #expect((syncingAnnouncement.element as AnyObject?) === win)

        // 2. Transition to .synced (.medium, debounced on .folderSync)
        let syncedStatus = ProfileSyncStatus.synced(Date(timeIntervalSince1970: 1_700_000_120))
        prefs.profileSyncStatusOverrideForTesting = syncedStatus
        prefs.refreshProfileSyncStatusUIForTesting()
        prefs.refreshProfileSyncStatusUIForTesting()
        scheduler.advance(by: 0.30)
        #expect(poster.posted.count == 2)
        let syncedAnnouncement = try #require(poster.posted.last)
        #expect(syncedAnnouncement.message == syncedStatus.localizedDescription)
        #expect(syncedAnnouncement.priority == .medium)

        // 3. Transition to .error (.high, immediate bypass)
        let errorStatus = ProfileSyncStatus.error("Could not write bundle because the sync folder is unavailable")
        prefs.profileSyncStatusOverrideForTesting = errorStatus
        prefs.refreshProfileSyncStatusUIForTesting()
        prefs.refreshProfileSyncStatusUIForTesting()
        #expect(poster.posted.count == 3)
        let errorAnnouncement = try #require(poster.posted.last)
        #expect(errorAnnouncement.message == errorStatus.localizedDescription)
        #expect(errorAnnouncement.priority == .high)

        // 4. Switching away from .locations suppresses announcements.
        prefs.showPage(.general)
        prefs.profileSyncStatusOverrideForTesting = .error("Another error while on general page")
        prefs.refreshProfileSyncStatusUIForTesting()
        scheduler.advance(by: 0.30)
        #expect(poster.posted.count == 3)
    }

    @MainActor
    @Test("Long profile sync error wraps without clipping at 1.0x, 1.5x, and 2.0x while keeping focus on Sync Now")
    func profileSyncLongErrorWrapsWithoutClippingAndKeepsSyncNowFocus() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let originalSettings = AppState.shared.settings
        let prevScale = DesignTokens.activeTextScale
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer {
            prefs.close()
            AppState.shared.replaceSettings(originalSettings)
            AppState.shared.applyTextScale(prevScale)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
        }

        AppState.shared.updateSettings { s in
            s.profileSyncEnabled = true
        }

        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting
        let longError = ProfileSyncStatus.error(
            "Unable to save cross-Mac profile sync bundle to iCloud Drive because the destination directory is read-only or temporarily disconnected."
        )

        for scale in [1.0, 1.5, 2.0] {
            AppState.shared.applyTextScale(scale)
            prefs.applyTheme()
            prefs.profileSyncStatusOverrideForTesting = .idle
            prefs.showPage(.locations)

            let initialLabel = try #require(prefs.profileSyncStatusLabelForTesting)
            let initialHeight = initialLabel.frame.height
            let syncNowBtn = try #require(prefs.profileSyncNowButtonForTesting)
            let syncNowID = try #require(syncNowBtn.identifier)
            #expect(syncNowBtn.isEnabled)
            #expect(win.makeFirstResponder(syncNowBtn))

            prefs.profileSyncStatusOverrideForTesting = longError
            prefs.refreshProfileSyncStatusUIForTesting()

            let updatedLabel = try #require(prefs.profileSyncStatusLabelForTesting)
            let updatedRow = try #require(updatedLabel.superview)
            let updatedSyncNow = try #require(prefs.profileSyncNowButtonForTesting)

            #expect(updatedLabel.stringValue == longError.localizedDescription)
            #expect(updatedLabel.toolTip == longError.localizedDescription)
            #expect(updatedLabel.textColor == AppState.shared.resolvedTheme.danger)
            #expect(!updatedLabel.usesSingleLineMode)
            #expect(updatedLabel.frame.height > initialHeight)
            #expect(updatedLabel.frame.minY >= -1.0 && updatedLabel.frame.maxY <= updatedRow.bounds.height + 1.0)
            #expect(!updatedLabel.frame.intersects(updatedSyncNow.frame))

            let restoredFocus = try #require(activeControlView(in: win))
            #expect(restoredFocus.isDescendant(of: detail))
            #expect(restoredFocus.identifier == syncNowID)
        }
    }
}
