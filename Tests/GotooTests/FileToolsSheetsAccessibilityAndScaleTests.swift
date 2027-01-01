import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("FileToolsSheets Accessibility & Text Scale", .serialized)
struct FileToolsSheetsScaleAccessibilityTests {

    @MainActor
    private func allDescendants(of root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for subview in root.subviews {
            result.append(contentsOf: allDescendants(of: subview))
        }
        return result
    }

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 512) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder as? NSView else {
            return ([], false)
        }
        var visited: [NSView] = []
        var seen: Set<ObjectIdentifier> = []
        var current: NSView? = start
        var steps = 0
        while let view = current, steps < limit {
            let id = ObjectIdentifier(view)
            if seen.contains(id) {
                return (visited, id == ObjectIdentifier(start))
            }
            seen.insert(id)
            visited.append(view)
            current = view.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @MainActor
    private func assertVisibleLabelsDoNotClipVertically(in root: NSView, context: String) {
        let fields = allDescendants(of: root).compactMap { $0 as? NSTextField }
        for field in fields {
            guard !field.isHiddenOrHasHiddenAncestor else { continue }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let font = field.font else { continue }
            let minSingleLineHeight = ceil(font.ascender - font.descender)
            #expect(
                field.frame.height + 0.5 >= minSingleLineHeight,
                "\(context): label '\(text)' height \(field.frame.height) < font line height \(minSingleLineHeight)"
            )
        }
    }

    // MARK: - 1. GotooScaledSheetLayout Helpers

    @MainActor
    @Test("GotooScaledSheetLayout enforces 24pt minimum pointer targets and clamps to screen bounds")
    func scaledSheetLayoutHelpers() {
        #expect(GotooScaledSheetLayout.controlHeight(18, textScale: 1.0) >= DesignTokens.minPointerTargetSize)
        #expect(GotooScaledSheetLayout.controlHeight(20, textScale: 1.0) >= DesignTokens.minPointerTargetSize)
        #expect(GotooScaledSheetLayout.controlHeight(24, textScale: 1.5) > GotooScaledSheetLayout.controlHeight(24, textScale: 1.0))
        #expect(GotooScaledSheetLayout.controlHeight(24, textScale: 2.0) > GotooScaledSheetLayout.controlHeight(24, textScale: 1.5))

        let spacing100 = GotooScaledSheetLayout.rowSpacing(8, textScale: 1.0)
        let spacing150 = GotooScaledSheetLayout.rowSpacing(8, textScale: 1.5)
        let spacing200 = GotooScaledSheetLayout.rowSpacing(8, textScale: 2.0)
        #expect(spacing150 > spacing100)
        #expect(spacing200 > spacing150)

        let shortLabel = NSTextField(labelWithString: "名称")
        shortLabel.font = DesignTokens.fontSmall(11.5)
        let width100 = GotooScaledSheetLayout.labelWidth(for: [shortLabel], minimum: 70, textScale: 1.0)
        let width200 = GotooScaledSheetLayout.labelWidth(for: [shortLabel], minimum: 70, textScale: 2.0)
        #expect(width100 >= 70)
        #expect(width200 > width100)

        let compactScreen = NSRect(x: 0, y: 0, width: 1280, height: 768)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: 1400, height: 960),
            minSize: NSSize(width: 500, height: 420),
            screenVisibleFrame: compactScreen,
            margin: 48
        )
        #expect(bounded.width <= 1280 - 48)
        #expect(bounded.height <= 768 - 48)
        #expect(bounded.width >= 500)
        #expect(bounded.height >= 420)
    }

    // MARK: - 2. TextScaleResponsive Conformance & 200% Scaling Without Clipping

    @MainActor
    @Test("All FileToolsSheets controllers conform to TextScaleResponsive and scale cleanly across 100%, 150%, and 200%")
    func allFileToolsSheetsScaleAcross100To200Percent() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sheets-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleFile = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: sampleFile)

        let hashWC = FileHashWindowController(url: sampleFile)
        let matchWC = MatchSelectWindowController()
        let syncWC = SyncSelectWindowController()
        let compressWC = CompressOptionsWindowController(defaultName: "Archive")
        let connectWC = ConnectServerWindowController()
        let sshQuickWC = SSHQuickConnectWindowController()
        let passwordWC = ArchivePasswordPromptSheetController(
            archiveName: "quarterly-financial-backup-2026.zip",
            isRetry: true,
            errorMessage: "Incorrect password. Please try again."
        )

        let allControllers: [(name: String, controller: NSWindowController)] = [
            ("FileHashWindowController", hashWC),
            ("MatchSelectWindowController", matchWC),
            ("SyncSelectWindowController", syncWC),
            ("CompressOptionsWindowController", compressWC),
            ("ConnectServerWindowController", connectWC),
            ("SSHQuickConnectWindowController", sshQuickWC),
            ("ArchivePasswordPromptSheetController", passwordWC),
        ]
        defer {
            for item in allControllers {
                item.controller.close()
                item.controller.window?.orderOut(nil)
            }
        }

        // Verify TextScaleResponsive conformance for every sheet controller
        for item in allControllers {
            #expect(
                (item.controller as AnyObject) is any TextScaleResponsive,
                "\(item.name) must conform to TextScaleResponsive"
            )
        }

        let sixSheets: [(name: String, controller: NSWindowController)] = Array(allControllers.dropFirst())
        var heightsAt100: [String: CGFloat] = [:]
        for item in sixSheets {
            let content = try #require(item.controller.window?.contentView, "\(item.name) should have contentView")
            content.layoutSubtreeIfNeeded()
            heightsAt100[item.name] = content.bounds.height
            assertVisibleLabelsDoNotClipVertically(in: content, context: "\(item.name) @100%")
        }

        // 150% text scale
        AppState.shared.applyTextScale(1.5)
        var heightsAt150: [String: CGFloat] = [:]
        for item in sixSheets {
            let content = try #require(item.controller.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let h150 = content.bounds.height
            heightsAt150[item.name] = h150
            let h100 = try #require(heightsAt100[item.name])
            #expect(h150 > h100, "\(item.name) height should grow at 150% (\(h150) vs \(h100))")
            assertVisibleLabelsDoNotClipVertically(in: content, context: "\(item.name) @150%")
        }

        // 200% text scale
        AppState.shared.applyTextScale(2.0)
        for item in sixSheets {
            let content = try #require(item.controller.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let h200 = content.bounds.height
            let h150 = try #require(heightsAt150[item.name])
            #expect(h200 >= h150, "\(item.name) height at 200% (\(h200)) should be >= 150% (\(h150))")
            assertVisibleLabelsDoNotClipVertically(in: content, context: "\(item.name) @200%")
        }

        // Opening a fresh controller while already at 200% initializes with scaled geometry immediately
        let freshPasswordWC = ArchivePasswordPromptSheetController(archiveName: "secret.7z")
        defer { freshPasswordWC.close() }
        let freshContent = try #require(freshPasswordWC.window?.contentView)
        freshContent.layoutSubtreeIfNeeded()
        let basePasswordHeight = try #require(heightsAt100["ArchivePasswordPromptSheetController"])
        #expect(freshContent.bounds.height > basePasswordHeight)
        assertVisibleLabelsDoNotClipVertically(in: freshContent, context: "Fresh ArchivePasswordPromptSheetController @200%")
    }

    // MARK: - 3. ConnectServerWindowController Compact Screen Scroll Clamping

    @MainActor
    @Test("ConnectServerWindowController clamps height on compact screens at 200% and reflows footer without overlap")
    func connectServerCompactScreenClampingAndScrollView() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let screenSizes: [(label: String, frame: NSRect)] = [
            ("1280x768", NSRect(x: 0, y: 0, width: 1280, height: 768)),
            ("1440x900", NSRect(x: 0, y: 0, width: 1440, height: 900)),
        ]

        for screenCase in screenSizes {
            AppState.shared.applyTextScale(1.0)
            let wc = ConnectServerWindowController()
            defer { wc.close() }
            let win = try #require(wc.window)
            let content = try #require(win.contentView)

            wc.visibleScreenFrameOverrideForTesting = screenCase.frame
            wc.selectProtocol(.ssh)
            wc.showStatusForTesting("Connection refused by remote host", isError: true)

            AppState.shared.applyTextScale(2.0)
            content.layoutSubtreeIfNeeded()

            #expect(content.bounds.height <= screenCase.frame.height - 48 + 0.5)
            #expect(content.bounds.width <= screenCase.frame.width - 48 + 0.5)

            let scrollView = wc.formScrollViewForTesting
            let documentView = try #require(scrollView.documentView)
            #expect(scrollView.frame.minY > 0, "\(screenCase.label): Scroll view must sit above the pinned footer")
            #expect(
                documentView.frame.height > scrollView.contentView.bounds.height,
                "\(screenCase.label): At 200% on a compact screen, the form document should scroll inside the scroll view"
            )

            // All 6 direct footer pill buttons must stay inside content bounds, below scrollView, and never overlap
            let footerButtons = content.subviews.compactMap { $0 as? GotooPillButton }
            #expect(footerButtons.count == 6, "\(screenCase.label): Expected 6 direct footer buttons")
            for btn in footerButtons {
                #expect(btn.frame.minX >= 0, "\(screenCase.label): \(btn.title) minX must be >= 0")
                #expect(btn.frame.minY >= 0, "\(screenCase.label): \(btn.title) minY must be >= 0")
                #expect(
                    btn.frame.maxY <= scrollView.frame.minY + 0.5,
                    "\(screenCase.label): \(btn.title) must sit below scrollView"
                )
                #expect(
                    btn.frame.maxX <= content.bounds.width + 0.5,
                    "\(screenCase.label): \(btn.title) must stay within content width"
                )
                #expect(btn.frame.width >= DesignTokens.minPointerTargetSize)
                #expect(btn.frame.height >= DesignTokens.minPointerTargetSize)
            }

            assertNoIntersectingFrames(
                footerButtons.enumerated().map { idx, btn in
                    (name: btn.title.isEmpty ? "footerButton[\(idx)]" : btn.title, view: btn)
                },
                context: "ConnectServerWindowController footer @200% (\(screenCase.label))"
            )

            if screenCase.label == "1280x768" {
                let rowYs = Set(footerButtons.map { Int(round($0.frame.minY)) })
                #expect(rowYs.count == 2, "1280x768 at 200% must reflow footer into 2 rows")
                #expect(abs(wc.testConnectionBtn.frame.minY - wc.importBookmarksBtn.frame.minY) <= 0.5)
                #expect(abs(wc.importBookmarksBtn.frame.minY - wc.saveDropletBtn.frame.minY) <= 0.5)
                #expect(abs(wc.saveServerBtn.frame.minY - wc.connectBtn.frame.minY) <= 0.5)
                #expect(wc.testConnectionBtn.frame.minY > wc.connectBtn.frame.maxY)
            }
        }
    }

    // MARK: - 4. Minimum 24pt Pointer Targets (WCAG 2.2 SC 2.5.8)

    @MainActor
    @Test("All seven upgraded interactive controls meet 24pt minimum pointer target at 100% and grow at 200%")
    func minimumPointerTargetSizesAcrossScales() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)

        let compressWC = CompressOptionsWindowController(defaultName: "Archive")
        let connectWC = ConnectServerWindowController()
        let sshQuickWC = SSHQuickConnectWindowController()
        defer {
            compressWC.close()
            connectWC.close()
            sshQuickWC.close()
        }

        let sshQuickContent = try #require(sshQuickWC.window?.contentView)
        let quickCheck = try #require(
            allDescendants(of: sshQuickContent).compactMap { $0 as? GotooCheckBox }.first,
            "SSHQuickConnectWindowController should contain tsSSHCheck"
        )

        let targets: [(name: String, view: NSView)] = [
            ("CompressOptions.ignoreMetaCheck", compressWC.ignoreMetaCheck),
            ("ConnectServer.tlsCheck", connectWC.tlsCheck),
            ("ConnectServer.tsSSHCheck", connectWC.tsSSHCheck),
            ("ConnectServer.allowInsecureTLSCheck", connectWC.allowInsecureTLSCheck),
            ("ConnectServer.sshFixPermBtn", connectWC.sshFixPermBtn),
            ("ConnectServer.viewTranscriptBtn", connectWC.viewTranscriptBtn),
            ("SSHQuickConnect.tsSSHCheck", quickCheck),
        ]

        var heights100: [String: CGFloat] = [:]
        for target in targets {
            let h = target.view.frame.height
            heights100[target.name] = h
            #expect(
                h >= DesignTokens.minPointerTargetSize,
                "\(target.name) height at 100% (\(h)) must be >= \(DesignTokens.minPointerTargetSize)"
            )
        }

        AppState.shared.applyTextScale(2.0)
        for target in targets {
            let h200 = target.view.frame.height
            let h100 = try #require(heights100[target.name])
            #expect(
                h200 > h100,
                "\(target.name) height at 200% (\(h200)) should exceed 100% (\(h100))"
            )
        }
    }

    // MARK: - 5. ConnectServerWindowController Initial Focus & Dynamic Key-View Loop

    @MainActor
    @Test("ConnectServerWindowController focuses hostField initially and updates key-view loop without stealing focus")
    func connectServerInitialFocusAndDynamicKeyViewLoop() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-ssh-perm-kvl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let looseKey = dir.appendingPathComponent("id_test")
        try Data("PRIVATE KEY".utf8).write(to: looseKey)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: looseKey.path)

        let wc = ConnectServerWindowController()
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }
        let win = try #require(wc.window)

        // 1. preferredInitialFirstResponder() returns hostField.textField
        #expect(wc.preferredInitialFirstResponder() === wc.hostTextFieldForTesting)

        // Focus hostField to verify subsequent rebuilds do not steal active firstResponder
        win.makeFirstResponder(wc.hostTextFieldForTesting)
        let hostWasFocused =
            (win.firstResponder === wc.hostTextFieldForTesting.currentEditor())
            || (win.firstResponder === wc.hostTextFieldForTesting)

        // 2. Switch to SSH and select a key with 0o644 permissions -> sshFixPermBtn enters loop
        wc.selectProtocol(.ssh)
        wc.setSSHKeyPathForTesting(looseKey.path)
        #expect(!wc.sshFixPermBtn.isHidden)
        let loopWithFix = walkKeyViewLoop(in: win)
        #expect(loopWithFix.closed)
        #expect(loopWithFix.visited.contains { $0 === wc.sshFixPermBtn })
        #expect(loopWithFix.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })

        if hostWasFocused {
            let stillFocused =
                (win.firstResponder === wc.hostTextFieldForTesting.currentEditor())
                || (win.firstResponder === wc.hostTextFieldForTesting)
            #expect(stillFocused, "Revealing sshFixPermBtn must not steal firstResponder from hostField")
        }

        // Tighten permissions to 0o600 -> sshFixPermBtn hides and leaves loop
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: looseKey.path)
        wc.setSSHKeyPathForTesting(looseKey.path)
        #expect(wc.sshFixPermBtn.isHidden)
        let loopWithoutFix = walkKeyViewLoop(in: win)
        #expect(loopWithoutFix.closed)
        #expect(!loopWithoutFix.visited.contains { $0 === wc.sshFixPermBtn })

        // 3. Error status reveals viewTranscriptBtn -> enters key-view loop without stealing focus
        wc.showStatusForTesting("SSH handshake failed", isError: true)
        #expect(!wc.viewTranscriptBtn.isHidden)
        let loopWithTranscript = walkKeyViewLoop(in: win)
        #expect(loopWithTranscript.closed)
        #expect(loopWithTranscript.visited.contains { $0 === wc.viewTranscriptBtn })

        if hostWasFocused {
            let stillFocused =
                (win.firstResponder === wc.hostTextFieldForTesting.currentEditor())
                || (win.firstResponder === wc.hostTextFieldForTesting)
            #expect(stillFocused, "Revealing viewTranscriptBtn must not steal firstResponder from hostField")
        }

        // Non-error status hides viewTranscriptBtn -> leaves key-view loop
        wc.showStatusForTesting("Connected", isError: false)
        #expect(wc.viewTranscriptBtn.isHidden)
        let loopWithoutTranscript = walkKeyViewLoop(in: win)
        #expect(loopWithoutTranscript.closed)
        #expect(!loopWithoutTranscript.visited.contains { $0 === wc.viewTranscriptBtn })
    }

    // MARK: - 6. Accessibility Label Associations Preserved After Scaling

    @MainActor
    @Test("Accessibility label associations remain intact at 200% text scale")
    func accessibilityLabelAssociationsPreservedAt200Percent() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(2.0)

        let matchWC = MatchSelectWindowController()
        let syncWC = SyncSelectWindowController()
        let compressWC = CompressOptionsWindowController(defaultName: "Archive")
        let connectWC = ConnectServerWindowController()
        let sshQuickWC = SSHQuickConnectWindowController()
        let passwordWC = ArchivePasswordPromptSheetController(archiveName: "vault.zip")
        defer {
            matchWC.close()
            syncWC.close()
            compressWC.close()
            connectWC.close()
            sshQuickWC.close()
            passwordWC.close()
        }

        let controllers: [(name: String, controller: NSWindowController)] = [
            ("MatchSelectWindowController", matchWC),
            ("SyncSelectWindowController", syncWC),
            ("CompressOptionsWindowController", compressWC),
            ("ConnectServerWindowController", connectWC),
            ("SSHQuickConnectWindowController", sshQuickWC),
            ("ArchivePasswordPromptSheetController", passwordWC),
        ]

        for item in controllers {
            let content = try #require(item.controller.window?.contentView)
            let associatedControls = allDescendants(of: content).filter { view in
                view.accessibilityTitleUIElement() != nil
            }
            #expect(
                !associatedControls.isEmpty,
                "\(item.name) should preserve GotooAccessibilityHelpers.associateLabel links at 200% scale"
            )
        }
    }

    // MARK: - 7. CompressOptionsWindowController Scrollable 200% Scale, Accessibility Labels & Focus Recovery

    @MainActor
    @Test("CompressOptionsWindowController clamps height at 200% scale with all rows visible and keeps custom split unclipped")
    func compressOptionsScrollableLayoutAt200Percent() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)
        let wc = CompressOptionsWindowController(
            defaultName: "Archive",
            sevenZZAvailabilityProvider: { false }
        )
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }
        let win = try #require(wc.window)
        let content = try #require(win.contentView)

        let compactScreen = NSRect(x: 0, y: 0, width: 1280, height: 768)
        wc.visibleScreenFrameOverrideForTesting = compactScreen

        // Show all dynamic rows simultaneously: 7Z, AES-256 (encryptFileNamesCheck), Custom split, 7zz hint, validation error
        wc.selectFormatForTesting(.sevenZ)
        wc.selectEncryptionForTesting(.aes256)
        wc.selectSplitPresetForTesting(.custom)
        wc.triggerConfirmForTesting()

        AppState.shared.applyTextScale(2.0)
        content.layoutSubtreeIfNeeded()

        #expect(!wc.sevenZZHintLabel.isHidden)
        #expect(!wc.validationErrorLabel.isHidden)
        #expect(content.bounds.height <= compactScreen.height - 48 + 0.5)
        #expect(content.bounds.width <= compactScreen.width - 48 + 0.5)

        let formCard = wc.formCardForTesting
        let scrollView = wc.formScrollViewForTesting
        let documentView = wc.formDocumentViewForTesting

        #expect(scrollView.frame.minX >= formCard.frame.minX - 0.5)
        #expect(scrollView.frame.minY >= formCard.frame.minY - 0.5)
        #expect(scrollView.frame.maxX <= formCard.frame.maxX + 0.5)
        #expect(scrollView.frame.maxY <= formCard.frame.maxY + 0.5)
        #expect(documentView.frame.height >= scrollView.contentView.bounds.height - 0.5)

        // Custom split unit label must never clip past document view right edge
        #expect(
            wc.customSplitUnitLabelForTesting.frame.maxX <= documentView.bounds.width + 0.5,
            "customSplitUnitLabel maxX (\(wc.customSplitUnitLabelForTesting.frame.maxX)) must fit within formDocumentView width (\(documentView.bounds.width))"
        )

        // Cancel and Compress buttons remain pinned in footer inside window bounds
        for btn in [wc.cancelBtnForTesting, wc.okBtn] {
            #expect(btn.frame.minY >= 0)
            #expect(btn.frame.maxY <= formCard.frame.minY + 0.5)
            #expect(btn.frame.maxX <= content.bounds.width + 0.5)
            #expect(btn.frame.height >= DesignTokens.minPointerTargetSize)
        }

        assertVisibleLabelsDoNotClipVertically(in: content, context: "CompressOptionsWindowController @200% full")
    }

    @MainActor
    @Test("CompressOptionsWindowController exposes distinct accessibility labels for splitPopUp and customSplitField")
    func compressOptionsDistinctCustomSplitAccessibilityLabels() {
        _ = NSApplication.shared
        let wc = CompressOptionsWindowController(
            defaultName: "Archive",
            sevenZZAvailabilityProvider: { true }
        )
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }

        let expectedLabel = GotooL10n.text(
            "fileTools.compress.splitCustomAccessibility",
            defaultValue: "Custom Split Volume Size (MB)"
        )
        let expectedHelp = GotooL10n.text(
            "fileTools.compress.splitCustomHelp",
            defaultValue: "Enter an integer between 1 and 1,048,576 MB"
        )

        #expect((wc.splitPopUp.accessibilityTitleUIElement() as AnyObject?) === wc.splitLabelForTesting)
        #expect(wc.customSplitField.accessibilityTitleUIElement() == nil)
        #expect(wc.customSplitField.textField.accessibilityTitleUIElement() == nil)
        #expect(wc.customSplitField.accessibilityLabel() == expectedLabel)
        #expect(wc.customSplitField.textField.accessibilityLabel() == expectedLabel)
        #expect(wc.customSplitField.accessibilityHelp() == expectedHelp)
        #expect(wc.customSplitField.textField.accessibilityHelp() == expectedHelp)
    }

    @MainActor
    @Test("CompressOptionsWindowController transfers keyboard focus cleanly when recheckSevenZZBtn is removed")
    func compressOptionsRecheckSevenZZFocusRecovery() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        final class AvailabilityBox: @unchecked Sendable {
            var available = false
        }
        let availability = AvailabilityBox()

        let wc = CompressOptionsWindowController(
            defaultName: "Archive",
            sevenZZAvailabilityProvider: { availability.available }
        )
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }
        let win = try #require(wc.window)

        wc.selectFormatForTesting(.sevenZ)
        #expect(wc.recheckSevenZZBtn.superview != nil)
        #expect(!wc.recheckSevenZZBtn.isHidden)

        let focused = win.makeFirstResponder(wc.recheckSevenZZBtn)
        #expect(focused)
        #expect(win.firstResponder === wc.recheckSevenZZBtn)

        availability.available = true
        wc.triggerRecheckSevenZZForTesting()

        #expect(wc.recheckSevenZZBtn.superview == nil)
        let loop = walkKeyViewLoop(in: win)
        #expect(loop.closed)
        #expect(!loop.visited.contains { $0 === wc.recheckSevenZZBtn })
        #expect(
            win.firstResponder === wc.ignoreMetaCheck || win.firstResponder === wc.okBtn,
            "Removing focused recheckSevenZZBtn must move focus to ignoreMetaCheck or okBtn"
        )
    }

    // MARK: - 8. FileHashWindowController Batch Mode Scaling, Wrapping & Compact Screen Clamping

    @MainActor
    private func assertNoIntersectingFrames(_ views: [(name: String, view: NSView)], context: String) {
        let visible = views.filter { !$0.view.isHiddenOrHasHiddenAncestor }
        for idx in 0..<visible.count {
            for nextIdx in (idx + 1)..<visible.count {
                let first = visible[idx]
                let second = visible[nextIdx]
                let intersects = first.view.frame.intersects(second.view.frame)
                #expect(
                    !intersects,
                    "\(context): \(first.name) (\(first.view.frame)) overlaps \(second.name) (\(second.view.frame))"
                )
            }
        }
    }

    @MainActor
    @Test("FileHashWindowController batch mode scales across 100%, 150%, and 200% without clipping or overlap")
    func batchHashWindowControllerScalingAndWrapping() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-batch-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("alpha".utf8).write(to: dir.appendingPathComponent("alpha.txt"))
        try Data("beta".utf8).write(to: dir.appendingPathComponent("beta.txt"))

        AppState.shared.applyTextScale(1.0)
        let wc = FileHashWindowController(urls: [dir])
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }
        #expect(wc.isBatchMode)

        let compactScreen = NSRect(x: 0, y: 0, width: 1280, height: 768)
        wc.visibleScreenFrameOverrideForTesting = compactScreen

        let win = try #require(wc.window)
        let content = try #require(win.contentView)
        let table = wc.batchTableViewForTesting
        let sizeCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("batchHash.size")))
        let statusCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("batchHash.status")))

        let sizeMaxAt100 = sizeCol.maxWidth
        let statusMaxAt100 = statusCol.maxWidth

        let toolbarControls: [(name: String, view: NSView)] = [
            ("algorithmLabel", wc.algorithmLabelForTesting),
            ("algorithmPopUp", wc.algorithmPopUpForTesting),
            ("mismatchesOnlyCheck", wc.mismatchesOnlyCheckForTesting),
            ("importManifestBtn", wc.importManifestBtnForTesting),
            ("exportManifestBtn", wc.exportManifestBtnForTesting),
        ]
        let footerControls: [(name: String, view: NSView)] = [
            ("operationBar", wc.operationBarForTesting),
            ("closeBtn", wc.closeBtnForTesting),
            ("copyAllBtn", wc.copyAllBtnForTesting),
        ]

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            AppState.shared.applyTextScale(scale)
            content.layoutSubtreeIfNeeded()
            let label = "BatchHash @\(Int(scale * 100))%"

            #expect(content.bounds.width <= compactScreen.width - 48 + 0.5)
            #expect(content.bounds.height <= compactScreen.height - 48 + 0.5)
            assertVisibleLabelsDoNotClipVertically(in: content, context: label)
            assertNoIntersectingFrames(toolbarControls, context: "\(label) toolbar")
            assertNoIntersectingFrames(footerControls, context: "\(label) footer")

            let scrollView = try #require(table.enclosingScrollView)
            #expect(scrollView.frame.height > 0, "\(label): table scroll view must remain visible")
            for btn in [wc.closeBtnForTesting, wc.copyAllBtnForTesting] {
                #expect(btn.frame.minY >= 0)
                #expect(btn.frame.maxX <= content.bounds.width + 0.5)
                #expect(btn.frame.height >= DesignTokens.minPointerTargetSize)
            }

            // Resize to minimum window size and verify no clipping or overlap
            win.setContentSize(win.minSize)
            wc.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: win))
            content.layoutSubtreeIfNeeded()
            assertVisibleLabelsDoNotClipVertically(in: content, context: "\(label) minSize")
            assertNoIntersectingFrames(toolbarControls, context: "\(label) minSize toolbar")
            assertNoIntersectingFrames(footerControls, context: "\(label) minSize footer")
        }

        // At 200% scale, column bounds scale up and key-view loop stays closed
        #expect(sizeCol.maxWidth > sizeMaxAt100)
        #expect(statusCol.maxWidth > statusMaxAt100)

        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }
        wc.rebuildKeyViewLoop()
        let loop = walkKeyViewLoop(in: win)
        #expect(loop.closed)
    }

    @MainActor
    @Test("FileHashWindowController batch table cells refresh fonts immediately when text scale changes")
    func batchTableCellsRefreshFontsOnTextScaleChange() async throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-batch-cells-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("hello world".utf8).write(to: dir.appendingPathComponent("sample.bin"))

        AppState.shared.applyTextScale(1.0)
        let wc = FileHashWindowController(urls: [dir])
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }

        for _ in 0..<50 {
            if !wc.hasActiveHashTaskForTesting { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!wc.displayedBatchRows.isEmpty)

        let table = wc.batchTableViewForTesting
        let pathCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("batchHash.path")))
        let sizeCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("batchHash.size")))
        let digestCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("batchHash.digest")))

        let pathCell100 = try #require(wc.tableView(table, viewFor: pathCol, row: 0) as? NSTableCellView)
        let sizeCell100 = try #require(wc.tableView(table, viewFor: sizeCol, row: 0) as? NSTableCellView)
        let digestCell100 = try #require(wc.tableView(table, viewFor: digestCol, row: 0) as? NSTableCellView)

        let pathSize100 = try #require(pathCell100.textField?.font?.pointSize)
        let sizeSize100 = try #require(sizeCell100.textField?.font?.pointSize)
        let digestSize100 = try #require(digestCell100.textField?.font?.pointSize)

        AppState.shared.applyTextScale(2.0)

        let pathCell200 = try #require(wc.tableView(table, viewFor: pathCol, row: 0) as? NSTableCellView)
        let sizeCell200 = try #require(wc.tableView(table, viewFor: sizeCol, row: 0) as? NSTableCellView)
        let digestCell200 = try #require(wc.tableView(table, viewFor: digestCol, row: 0) as? NSTableCellView)

        #expect((pathCell200.textField?.font?.pointSize ?? 0) > pathSize100)
        #expect((sizeCell200.textField?.font?.pointSize ?? 0) > sizeSize100)
        #expect((digestCell200.textField?.font?.pointSize ?? 0) > digestSize100)
    }
}
