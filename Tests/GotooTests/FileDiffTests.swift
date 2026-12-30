import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Built-in File Diff Engine & Window")
struct FileDiffTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-file-diff-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("DiffToolService.resolveComparison falls back to built-in viewer in auto mode and honors explicit presets")
    func diffToolBuiltInResolution() throws {
        let left = URL(fileURLWithPath: "/tmp/left.txt")
        let right = URL(fileURLWithPath: "/tmp/right.txt")

        let autoFallbackEmpty = DiffToolService.resolveComparison(
            left: left,
            right: right,
            configuredTool: "",
            customCommand: "",
            isExecutable: { _ in false }
        )
        #expect(autoFallbackEmpty == .success(.builtIn(left: left, right: right)))

        let autoFallbackExplicit = DiffToolService.resolveComparison(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.auto.rawValue,
            customCommand: "",
            isExecutable: { _ in false }
        )
        #expect(autoFallbackExplicit == .success(.builtIn(left: left, right: right)))

        let builtInOverridesExternal = DiffToolService.resolveComparison(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.builtIn.rawValue,
            customCommand: "",
            isExecutable: { $0 == "/usr/local/bin/ksdiff" }
        )
        #expect(builtInOverridesExternal == .success(.builtIn(left: left, right: right)))

        let autoPrefersExternal = DiffToolService.resolveComparison(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.auto.rawValue,
            customCommand: "",
            isExecutable: { $0 == "/usr/local/bin/code" }
        )
        let expectedCode = DiffToolInvocation(
            executableURL: URL(fileURLWithPath: "/usr/local/bin/code"),
            arguments: ["--diff", left.path, right.path],
            toolName: "Visual Studio Code"
        )
        #expect(autoPrefersExternal == .success(.external(expectedCode)))

        let explicitMissingExternal = DiffToolService.resolveComparison(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.kaleidoscope.rawValue,
            customCommand: "",
            isExecutable: { _ in false }
        )
        #expect(explicitMissingExternal == .failure(.notConfiguredOrInstalled))

        let remoteURL = URL(string: "sftp://example.com/remote.txt")!
        let nonLocal = DiffToolService.resolveComparison(
            left: remoteURL,
            right: right,
            configuredTool: DiffToolPreset.builtIn.rawValue,
            customCommand: "",
            isExecutable: { _ in false }
        )
        #expect(nonLocal == .failure(.unsupportedNonLocalFile("remote.txt")))

        #expect(
            DiffToolService.firstAvailableExternalInvocation(
                left: left,
                right: right,
                isExecutable: { _ in false }
            ) == nil
        )
        #expect(
            DiffToolService.firstAvailableExternalInvocation(
                left: left,
                right: right,
                isExecutable: { $0 == "/usr/local/bin/code" }
            ) == expectedCode
        )
    }

    @Test("SettingsStore preserves builtIn diffToolPreset during import sanitization")
    func settingsStoreSanitizesBuiltInPreset() {
        var settings = UserSettings()
        settings.diffToolPreset = "  \(DiffToolPreset.builtIn.rawValue)  "
        let sanitized = SettingsStore.sanitizeImportedSettings(settings)
        #expect(sanitized.diffToolPreset == DiffToolPreset.builtIn.rawValue)
        #expect(SettingsStore.strippedImportDescriptions(for: settings).isEmpty)
        #expect(SettingsStore.sensitiveImportDescriptions(for: settings).isEmpty)
    }

    @Test("FileDiffService computes line diffs, hunks, and UTF-16 intra-line spans accurately")
    func textDiffAndIntraLineSpans() {
        let leftMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/a.swift"), fileSizeBytes: 50)
        let rightMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/b.swift"), fileSizeBytes: 60)

        let leftText = "alpha\nlet greeting = \"Hello 👋 world\"\noldLine\nomega\n"
        let rightText = "alpha\nlet greeting = \"Hello 🌍 world\"\nnewLineA\nnewLineB\nomega\n"

        let doc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )

        #expect(!doc.isIdentical)
        #expect(doc.hunks.count == 1)
        #expect(doc.stats.unchangedLines == 2)
        #expect(doc.stats.removedLines == 2)
        #expect(doc.stats.addedLines == 3)
        #expect(doc.stats.modifiedRows == 2)

        let modifiedRow = doc.sideBySideRows[1]
        #expect(modifiedRow.kind == .modified)
        #expect(modifiedRow.leftLineNumber == 2)
        #expect(modifiedRow.rightLineNumber == 2)
        #expect(!modifiedRow.leftHighlights.isEmpty)
        #expect(!modifiedRow.rightHighlights.isEmpty)

        // Verify UTF-16 highlight span covers the emoji (length 2 in UTF-16) without corrupting offsets
        let leftStr = (modifiedRow.leftText ?? "") as NSString
        let leftHighlighted = leftStr.substring(with: modifiedRow.leftHighlights[0].nsRange)
        let rightStr = (modifiedRow.rightText ?? "") as NSString
        let rightHighlighted = rightStr.substring(with: modifiedRow.rightHighlights[0].nsRange)
        #expect(leftHighlighted == "👋")
        #expect(rightHighlighted == "🌍")

        // Unified view has context, 2 removed, 3 added, context = 7 rows
        #expect(doc.unifiedRows.count == 7)
        #expect(doc.unifiedRows[1].kind == .removed)
        #expect(doc.unifiedRows[3].kind == .added)
    }

    @Test("FileDiffService ignoreWhitespace option collapses spacing-only differences")
    func ignoreWhitespaceOption() {
        let leftMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/a.txt"), fileSizeBytes: 20)
        let rightMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/b.txt"), fileSizeBytes: 24)

        let leftText = "  let   x = 1\r\nreturn x\r\n"
        let rightText = "let x = 1\n    return   x\n"

        let strictDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(ignoreWhitespace: false)
        )
        #expect(!strictDoc.isIdentical)

        let ignoredDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(ignoreWhitespace: true)
        )
        #expect(ignoredDoc.isIdentical)
        #expect(ignoredDoc.hunks.isEmpty)
        #expect(ignoredDoc.stats.unchangedLines == 2)
    }

    @Test("FileDiffService detects binary payloads, non-UTF-8 bytes, oversized files, and first differing byte offset")
    func binaryAndLimitFallbacks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Binary NUL payload with difference at byte 4
        let binLeft = dir.appendingPathComponent("left.bin")
        let binRight = dir.appendingPathComponent("right.bin")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: binLeft)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x02]).write(to: binRight)

        let binResult = try await FileDiffService.computeDiff(leftURL: binLeft, rightURL: binRight)
        guard case .binary(let binSummary) = binResult else {
            Issue.record("Expected binary fallback for NUL-byte payload")
            return
        }
        #expect(binSummary.reason == .binaryContent)
        #expect(!binSummary.areIdentical)
        #expect(binSummary.firstDifferingByteOffset == 5)
        #expect(binSummary.left.sha256.count == 64)
        #expect(binSummary.right.sha256.count == 64)
        #expect(binSummary.left.sha256 != binSummary.right.sha256)

        // 2. Non-UTF-8 payload without NUL bytes
        let invalidLeft = dir.appendingPathComponent("latin1-left.txt")
        let invalidRight = dir.appendingPathComponent("latin1-right.txt")
        try Data([0xFF, 0xFE, 0x61, 0x62]).write(to: invalidLeft)
        try Data([0xFF, 0xFE, 0x61, 0x62]).write(to: invalidRight)

        let invalidResult = try await FileDiffService.computeDiff(leftURL: invalidLeft, rightURL: invalidRight)
        guard case .binary(let invalidSummary) = invalidResult else {
            Issue.record("Expected binary fallback for non-UTF-8 payload")
            return
        }
        #expect(invalidSummary.reason == .nonUTF8Encoding)
        #expect(invalidSummary.areIdentical)
        #expect(invalidSummary.firstDifferingByteOffset == nil)
        #expect(invalidSummary.left.sha256 == invalidSummary.right.sha256)

        // 3. Oversized file threshold fallback (streaming SHA-256 + prefix offset)
        let largeLeft = dir.appendingPathComponent("large-left.log")
        let largeRight = dir.appendingPathComponent("large-right.log")
        try Data(repeating: 0x41, count: 128).write(to: largeLeft)
        try Data(repeating: 0x41, count: 140).write(to: largeRight)

        let largeResult = try await FileDiffService.computeDiff(
            leftURL: largeLeft,
            rightURL: largeRight,
            options: FileDiffService.Options(maxTextFileBytes: 64)
        )
        guard case .binary(let largeSummary) = largeResult else {
            Issue.record("Expected fileTooLarge fallback")
            return
        }
        #expect(largeSummary.reason == .fileTooLarge(limitBytes: 64))
        #expect(!largeSummary.areIdentical)
        #expect(largeSummary.firstDifferingByteOffset == 128)

        // 4. Too many lines fallback
        let manyLinesLeft = dir.appendingPathComponent("lines-left.txt")
        let manyLinesRight = dir.appendingPathComponent("lines-right.txt")
        try Data("a\nb\nc\nd\n".utf8).write(to: manyLinesLeft)
        try Data("a\nb\nc\ne\n".utf8).write(to: manyLinesRight)

        let linesResult = try await FileDiffService.computeDiff(
            leftURL: manyLinesLeft,
            rightURL: manyLinesRight,
            options: FileDiffService.Options(maxLineCount: 2)
        )
        guard case .binary(let linesSummary) = linesResult else {
            Issue.record("Expected tooManyLines fallback")
            return
        }
        #expect(linesSummary.reason == .tooManyLines(limitLines: 2))
        #expect(linesSummary.firstDifferingByteOffset == 6)
    }

    @Test("FileDiffWindowController supports mode switching, hunk navigation, binary view, and close cleanup")
    @MainActor
    func diffWindowControllerInteractions() throws {
        let left = URL(fileURLWithPath: "/tmp/left.swift")
        let right = URL(fileURLWithPath: "/tmp/right.swift")

        let controller = FileDiffWindowController(
            leftURL: left,
            rightURL: right,
            externalInvocation: nil,
            autoLoad: false
        )

        #expect(!controller.isExternalToolButtonVisibleForTesting)
        #expect(AccessibilityAnnouncementChannel.fileDiff.defaultDebounceInterval == 0.15)

        let leftMeta = FileDiffService.FileMetadata(url: left, fileSizeBytes: 30)
        let rightMeta = FileDiffService.FileMetadata(url: right, fileSizeBytes: 35)
        let textDoc = FileDiffService.computeTextDiff(
            leftText: "line1\noldA\nline3\noldB\n",
            rightText: "line1\nnewA\nline3\nnewB\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )

        controller.applyDiffResult(.text(textDoc))
        #expect(controller.isTextDiffVisibleForTesting)
        #expect(!controller.isBinarySummaryVisibleForTesting)
        #expect(controller.tableRowCountForTesting == 4)
        #expect(controller.hunkIndexTextForTesting == "1 / 2")

        controller.jumpToNextHunk()
        #expect(controller.currentHunkIndex == 1)
        #expect(controller.hunkIndexTextForTesting == "2 / 2")

        controller.jumpToNextHunk()
        #expect(controller.currentHunkIndex == 0)

        controller.jumpToPreviousHunk()
        #expect(controller.currentHunkIndex == 1)

        controller.setViewMode(.unified)
        #expect(controller.viewMode == .unified)
        #expect(controller.tableRowCountForTesting == 6)

        let binarySummary = FileDiffService.BinaryDiffSummary(
            left: leftMeta,
            right: rightMeta,
            reason: .binaryContent,
            areIdentical: false,
            firstDifferingByteOffset: 42
        )
        controller.applyDiffResult(.binary(binarySummary))
        #expect(controller.isBinarySummaryVisibleForTesting)
        #expect(!controller.isTextDiffVisibleForTesting)
        #expect(controller.binaryOffsetTextForTesting.contains("42"))

        var closeCount = 0
        controller.onWindowWillClose = { closeCount += 1 }
        controller.close()
        controller.close()
        #expect(closeCount == 1)
    }
}

@MainActor
private final class FileDiffRecordingAnnouncementPoster: AccessibilityAnnouncementPosting {
    var messages: [String] = []

    func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
        messages.append(message)
    }
}

@MainActor
private final class FileDiffQueuedAnnouncementScheduler: AccessibilityAnnouncementScheduling {
    private final class Token: AccessibilityScheduledWork {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    private var queued: [(token: Token, action: @MainActor @Sendable () -> Void)] = []

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AccessibilityScheduledWork {
        let token = Token()
        queued.append((token, action))
        return token
    }

    func flush() {
        let pending = queued
        queued.removeAll()
        for entry in pending where !entry.token.cancelled {
            entry.action()
        }
    }
}

@MainActor
private final class FileDiffKeyableTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("File Diff Accessibility & Scaling", .serialized)
struct FileDiffAccessibilityTests {

    @MainActor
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

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 128) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder else {
            return ([], false)
        }
        var visited: [NSView] = [start]
        var cursor: NSView? = start.nextKeyView
        var steps = 0
        while let view = cursor, steps < limit {
            if view === start {
                return (visited, true)
            }
            if visited.contains(where: { $0 === view }) {
                return (visited, false)
            }
            visited.append(view)
            cursor = view.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @MainActor
    private func makeSampleTextDoc(left: URL, right: URL) -> FileDiffService.TextDiffDocument {
        let leftMeta = FileDiffService.FileMetadata(url: left, fileSizeBytes: 64)
        let rightMeta = FileDiffService.FileMetadata(url: right, fileSizeBytes: 72)
        return FileDiffService.computeTextDiff(
            leftText: "line1\nlet oldValue = 1\nline3\nlet alpha = true\n",
            rightText: "line1\nlet newValue = 2\nline3\nlet beta = false\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
    }

    @Test("FileDiffWindowController rebuilds key-view loop across loading, text diff, binary summary, and error transitions")
    @MainActor
    func keyViewLoopRebuildsAcrossStateTransitions() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let left = URL(fileURLWithPath: "/tmp/left-kvl.swift")
        let right = URL(fileURLWithPath: "/tmp/right-kvl.swift")
        let controller = FileDiffWindowController(
            leftURL: left,
            rightURL: right,
            autoLoad: false
        )
        defer { controller.close() }
        let window = try #require(controller.window)

        // 1. Loading state
        controller.showLoadingState()
        let loadingLoop = walkKeyViewLoop(in: window)
        let loadingHasTable = loadingLoop.visited.contains(where: { $0 === controller.diffTableViewForTesting })
        let loadingHasPrev = loadingLoop.visited.contains(where: { $0 === controller.prevHunkButtonForTesting })
        let loadingHasNext = loadingLoop.visited.contains(where: { $0 === controller.nextHunkButtonForTesting })
        #expect(loadingLoop.closed)
        #expect(!loadingHasTable)
        #expect(!loadingHasPrev)
        #expect(!loadingHasNext)

        // 2. Text diff state (side-by-side)
        let doc = makeSampleTextDoc(left: left, right: right)
        controller.applyDiffResult(.text(doc))
        let textLoop = walkKeyViewLoop(in: window)
        let textHasTable = textLoop.visited.contains(where: { $0 === controller.diffTableViewForTesting })
        let textHasPrev = textLoop.visited.contains(where: { $0 === controller.prevHunkButtonForTesting })
        let textHasNext = textLoop.visited.contains(where: { $0 === controller.nextHunkButtonForTesting })
        let textHasRetry = textLoop.visited.contains(where: { $0 === controller.errorRetryButtonForTesting })
        #expect(textLoop.closed)
        #expect(textHasTable)
        #expect(textHasPrev)
        #expect(textHasNext)
        #expect(!textHasRetry)
        #expect(window.initialFirstResponder === controller.diffTableViewForTesting)

        // 3. View mode switch (unified)
        controller.setViewMode(.unified)
        let unifiedLoop = walkKeyViewLoop(in: window)
        let unifiedHasTable = unifiedLoop.visited.contains(where: { $0 === controller.diffTableViewForTesting })
        let unifiedHasPrev = unifiedLoop.visited.contains(where: { $0 === controller.prevHunkButtonForTesting })
        #expect(unifiedLoop.closed)
        #expect(unifiedHasTable)
        #expect(unifiedHasPrev)

        // 4. Binary summary state
        let binarySummary = FileDiffService.BinaryDiffSummary(
            left: FileDiffService.FileMetadata(url: left, fileSizeBytes: 128),
            right: FileDiffService.FileMetadata(url: right, fileSizeBytes: 128),
            reason: .binaryContent,
            areIdentical: false,
            firstDifferingByteOffset: 12
        )
        controller.applyDiffResult(.binary(binarySummary))
        let binaryLoop = walkKeyViewLoop(in: window)
        let binaryHasTable = binaryLoop.visited.contains(where: { $0 === controller.diffTableViewForTesting })
        let binaryHasPrev = binaryLoop.visited.contains(where: { $0 === controller.prevHunkButtonForTesting })
        #expect(!binaryHasTable)
        #expect(!binaryHasPrev)

        // 5. Error state
        controller.showErrorState("Permission denied")
        let errorLoop = walkKeyViewLoop(in: window)
        let errorHasRetry = errorLoop.visited.contains(where: { $0 === controller.errorRetryButtonForTesting })
        let errorHasTable = errorLoop.visited.contains(where: { $0 === controller.diffTableViewForTesting })
        #expect(errorLoop.closed)
        #expect(errorHasRetry)
        #expect(!errorHasTable)
        #expect(window.initialFirstResponder === controller.errorRetryButtonForTesting)
    }

    @Test("GotooAccessibleTableView and GotooAccessibleTableRowView show keyboard focus ring on keyboard navigation and suppress it on mouse clicks")
    @MainActor
    func accessibleTableViewAndRowViewFocusRings() throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let left = URL(fileURLWithPath: "/tmp/left-focus.swift")
        let right = URL(fileURLWithPath: "/tmp/right-focus.swift")
        let controller = FileDiffWindowController(
            leftURL: left,
            rightURL: right,
            autoLoad: false
        )
        defer { controller.close() }
        controller.applyDiffResult(.text(makeSampleTextDoc(left: left, right: right)))

        let contentView = try #require(controller.window?.contentView)
        let keyWin = FileDiffKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        keyWin.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        keyWin.contentView = contentView
        defer { keyWin.orderOut(nil) }
        contentView.layoutSubtreeIfNeeded()

        let table = controller.diffTableViewForTesting
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let rowView = try #require(table.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)

        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Keyboard focus activates focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(keyWin.makeFirstResponder(table))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        // Mouse click suppresses focus ring
        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 12, y: 12),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: keyWin.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(keyWin.makeFirstResponder(nil))
        #expect(keyWin.makeFirstResponder(table))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Keyboard navigation while first responder restores focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        table.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        // Resigning first responder clears focus ring
        #expect(keyWin.makeFirstResponder(nil))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)
    }

    @Test("SideBySideDiffRowCell, UnifiedDiffRowCell, and hunkIndexLabel expose complete VoiceOver semantics")
    @MainActor
    func diffRowCellsAndHunkIndexExposeVoiceOverSemantics() throws {
        let theme = ResolvedTheme.resolve(preset: .classic, isDark: false)

        let sbsCell = SideBySideDiffRowCell(frame: NSRect(x: 0, y: 0, width: 800, height: 22))
        let sbsRow = FileDiffService.SideBySideRow(
            id: 1,
            kind: .modified,
            leftLineNumber: 2,
            rightLineNumber: 3,
            leftText: "let oldVal = 1",
            rightText: "let newVal = 2",
            hunkIndex: 0
        )
        sbsCell.configure(row: sbsRow, isActiveHunk: true, theme: theme)
        #expect(sbsCell.isAccessibilityElement())
        let sbsLabel = try #require(sbsCell.accessibilityLabel())
        #expect(!sbsLabel.isEmpty)
        #expect(sbsLabel.contains("Modified"))
        #expect(sbsLabel.contains("Active change"))
        #expect(sbsLabel.contains("Left line 2"))
        #expect(sbsLabel.contains("Right line 3"))
        #expect(sbsLabel.contains("let oldVal = 1"))
        #expect(sbsLabel.contains("let newVal = 2"))
        let sbsSubviewsHidden = sbsCell.subviews.allSatisfy { !$0.isAccessibilityElement() }
        #expect(sbsSubviewsHidden)

        let unifiedCell = UnifiedDiffRowCell(frame: NSRect(x: 0, y: 0, width: 800, height: 22))
        let unifiedRow = FileDiffService.UnifiedDiffRow(
            id: 2,
            kind: .added,
            leftLineNumber: nil,
            rightLineNumber: 7,
            text: "return result",
            hunkIndex: 1
        )
        unifiedCell.configure(row: unifiedRow, isActiveHunk: true, theme: theme)
        #expect(unifiedCell.isAccessibilityElement())
        let unifiedLabel = try #require(unifiedCell.accessibilityLabel())
        #expect(!unifiedLabel.isEmpty)
        #expect(unifiedLabel.contains("Added"))
        #expect(unifiedLabel.contains("Active change"))
        #expect(unifiedLabel.contains("Right line 7"))
        #expect(unifiedLabel.contains("return result"))
        let unifiedSubviewsHidden = unifiedCell.subviews.allSatisfy { !$0.isAccessibilityElement() }
        #expect(unifiedSubviewsHidden)

        let left = URL(fileURLWithPath: "/tmp/left-a11y.swift")
        let right = URL(fileURLWithPath: "/tmp/right-a11y.swift")
        let controller = FileDiffWindowController(leftURL: left, rightURL: right, autoLoad: false)
        defer { controller.close() }
        controller.applyDiffResult(.text(makeSampleTextDoc(left: left, right: right)))
        let spokenHunk = try #require(controller.hunkIndexAccessibilityLabelForTesting)
        #expect(spokenHunk == "Change 1 of 2")
    }

    @Test("ignoreWhitespaceBtn accessible name contains its visible title verbatim")
    @MainActor
    func ignoreWhitespaceButtonLabelInName() throws {
        let controller = FileDiffWindowController(
            leftURL: URL(fileURLWithPath: "/tmp/left-ws.swift"),
            rightURL: URL(fileURLWithPath: "/tmp/right-ws.swift"),
            autoLoad: false
        )
        defer { controller.close() }

        let button = controller.ignoreWhitespaceButtonForTesting
        let accessibleName = try #require(button.accessibilityLabel())
        #expect(!button.title.isEmpty)
        #expect(accessibleName.contains(button.title))
        #expect(accessibleName.hasPrefix(button.title))

        let help = try #require(button.accessibilityHelp())
        #expect(help.contains("⌥W"))
    }

    @Test("Diff line numbers and markers meet 4.5:1 contrast across all themes and intra-line highlights include non-color cues")
    @MainActor
    func diffContrastTokensAndNonColorIntraLineCues() throws {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark)
                let diff = theme.diffColors
                let baseSurface = theme.surfaceBackground
                let addedSurface = diff.addedBackground.composited(over: baseSurface)
                let removedSurface = diff.removedBackground.composited(over: baseSurface)
                let addedHighlightSurface = diff.addedHighlight.composited(over: addedSurface)
                let removedHighlightSurface = diff.removedHighlight.composited(over: removedSurface)

                #expect(diff.lineNumber.wcagContrastRatio(over: baseSurface) >= 4.5)
                #expect(diff.lineNumberOnAdded.wcagContrastRatio(over: addedSurface) >= 4.5)
                #expect(diff.lineNumberOnRemoved.wcagContrastRatio(over: removedSurface) >= 4.5)
                #expect(diff.addedMarker.wcagContrastRatio(over: addedSurface) >= 4.5)
                #expect(diff.removedMarker.wcagContrastRatio(over: removedSurface) >= 4.5)
                #expect(theme.inkPrimary.wcagContrastRatio(over: addedHighlightSurface) >= 4.5)
                #expect(theme.inkPrimary.wcagContrastRatio(over: removedHighlightSurface) >= 4.5)
            }
        }

        let theme = ResolvedTheme.resolve(preset: .classic, isDark: false)
        let span = FileDiffService.IntraLineSpan(location: 4, length: 5)

        let defaultAttr = DiffAttributedTextBuilder.build(
            text: "let alpha = 1",
            highlights: [span],
            baseColor: theme.inkPrimary,
            highlightColor: theme.diffColors.addedHighlight,
            differentiateWithoutColor: false
        )
        let defaultUnderline = defaultAttr.attribute(.underlineStyle, at: 4, effectiveRange: nil) as? Int
        #expect(defaultUnderline == NSUnderlineStyle.single.rawValue)

        let dwcAttr = DiffAttributedTextBuilder.build(
            text: "let alpha = 1",
            highlights: [span],
            baseColor: theme.inkPrimary,
            highlightColor: theme.diffColors.addedHighlight,
            differentiateWithoutColor: true
        )
        let dwcUnderline = dwcAttr.attribute(.underlineStyle, at: 4, effectiveRange: nil) as? Int
        #expect(dwcUnderline == NSUnderlineStyle.thick.rawValue)
    }

    @Test("2.0 text scale scales gutters, enables horizontal scroll and scrollable cards, and shows external tool error banner")
    @MainActor
    func textScale200PercentAndExternalToolErrorBanner() throws {
        let originalScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(originalScale) }

        #expect(SideBySideDiffRowCell.scaledGutterWidth(textScale: 1.0) == 44)
        #expect(SideBySideDiffRowCell.scaledGutterWidth(textScale: 2.0) == 88)
        #expect(SideBySideDiffRowCell.scaledMarkerWidth(textScale: 1.0) == 18)
        #expect(SideBySideDiffRowCell.scaledMarkerWidth(textScale: 2.0) == 36)
        #expect(UnifiedDiffRowCell.scaledGutterWidth(textScale: 2.0) == 88)
        #expect(UnifiedDiffRowCell.scaledMarkerWidth(textScale: 2.0) == 40)

        DesignTokens.configureTextScale(2.0)

        let poster = FileDiffRecordingAnnouncementPoster()
        let scheduler = FileDiffQueuedAnnouncementScheduler()
        let announcementService = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler
        )

        let left = URL(fileURLWithPath: "/tmp/left-scale.swift")
        let right = URL(fileURLWithPath: "/tmp/right-scale.swift")
        let invocation = DiffToolInvocation(
            executableURL: URL(fileURLWithPath: "/nonexistent/diff-tool"),
            arguments: [left.path, right.path],
            toolName: "MissingTool"
        )

        let controller = FileDiffWindowController(
            leftURL: left,
            rightURL: right,
            externalInvocation: invocation,
            externalToolLauncher: { _ in .failure(.launchFailed("Executable not found")) },
            announcementService: announcementService,
            autoLoad: false
        )
        defer { controller.close() }
        controller.applyTextScale()

        #expect(controller.diffScrollForTesting.hasHorizontalScroller)
        let binaryHasScroll = controller.binarySummaryContainerForTesting.subviews.contains(where: { $0 is GotooScrollView })
        let errorHasScroll = controller.errorContainerForTesting.subviews.contains(where: { $0 is GotooScrollView })
        #expect(binaryHasScroll)
        #expect(errorHasScroll)

        #expect(!controller.isExternalToolErrorBannerVisibleForTesting)
        controller.openInExternalTool()
        #expect(controller.isExternalToolErrorBannerVisibleForTesting)
        #expect(controller.externalToolErrorTextForTesting.contains("Executable not found"))

        scheduler.flush()
        let announcedError = poster.messages.contains(where: { $0.contains("Executable not found") })
        #expect(announcedError)

        controller.hideExternalToolErrorBanner()
        #expect(!controller.isExternalToolErrorBannerVisibleForTesting)
    }
}
