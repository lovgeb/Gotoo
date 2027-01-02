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

    private func highlightSpans(in attributedString: NSAttributedString) -> [FileDiffService.IntraLineSpan] {
        let fullRange = NSRange(location: 0, length: attributedString.length)
        guard fullRange.length > 0 else { return [] }
        var spans: [FileDiffService.IntraLineSpan] = []
        attributedString.enumerateAttribute(.backgroundColor, in: fullRange, options: []) { value, range, _ in
            if value != nil {
                spans.append(FileDiffService.IntraLineSpan(location: range.location, length: range.length))
            }
        }
        return spans
    }

    @Test("Lazy intraline spans match eager computeTextDiff UTF-16 spans for Side-by-Side and Unified views")
    @MainActor
    func lazyVsEagerIntraLineSpanParity() throws {
        let leftURL = URL(fileURLWithPath: "/tmp/lazy-left.swift")
        let rightURL = URL(fileURLWithPath: "/tmp/lazy-right.swift")
        let leftMeta = FileDiffService.FileMetadata(url: leftURL, fileSizeBytes: 200)
        let rightMeta = FileDiffService.FileMetadata(url: rightURL, fileSizeBytes: 210)

        let leftText =
            [
                "header1",
                "header2",
                "let greeting = \"Hello 👋 world\"",
                "oldLine",
                "middle",
                "removeFirst = 1",
                "removeSecond = 2",
                "removeThird = 3",
                "footer1",
                "footer2",
            ].joined(separator: "\n") + "\n"

        let rightText =
            [
                "header1",
                "header2",
                "let greeting = \"Hello 🌍 world\"",
                "newLineA",
                "newLineB",
                "middle",
                "removeFirst = 9",
                "footer1",
                "footer2",
            ].joined(separator: "\n") + "\n"

        let eagerDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(includeIntraLineHighlights: true)
        )
        let lazyDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(includeIntraLineHighlights: false)
        )

        #expect(lazyDoc.hunks == eagerDoc.hunks)
        #expect(lazyDoc.stats == eagerDoc.stats)
        #expect(lazyDoc.sideBySideRows.count == eagerDoc.sideBySideRows.count)
        #expect(lazyDoc.unifiedRows.count == eagerDoc.unifiedRows.count)
        #expect(lazyDoc.sideBySideRows.allSatisfy { $0.leftHighlights.isEmpty && $0.rightHighlights.isEmpty })
        #expect(lazyDoc.unifiedRows.allSatisfy { $0.highlights.isEmpty })

        let controller = FileDiffWindowController(
            leftURL: leftURL,
            rightURL: rightURL,
            autoLoad: false
        )
        defer { controller.close() }

        controller.applyDiffResult(.text(lazyDoc))
        let table = controller.diffTableViewForTesting

        for rowIndex in 0..<lazyDoc.sideBySideRows.count {
            let cell = try #require(
                controller.tableView(table, viewFor: nil, row: rowIndex) as? SideBySideDiffRowCell
            )
            #expect(highlightSpans(in: cell.leftCodeAttributedStringForTesting) == eagerDoc.sideBySideRows[rowIndex].leftHighlights)
            #expect(highlightSpans(in: cell.rightCodeAttributedStringForTesting) == eagerDoc.sideBySideRows[rowIndex].rightHighlights)
        }
        #expect(controller.intraLineSpanCacheCountForTesting == eagerDoc.stats.modifiedRows)

        controller.setViewMode(.unified)
        let cachedBeforeUnified = controller.intraLineSpanCacheCountForTesting
        for rowIndex in 0..<lazyDoc.unifiedRows.count {
            let cell = try #require(
                controller.tableView(table, viewFor: nil, row: rowIndex) as? UnifiedDiffRowCell
            )
            #expect(highlightSpans(in: cell.codeAttributedStringForTesting) == eagerDoc.unifiedRows[rowIndex].highlights)
        }
        #expect(controller.intraLineSpanCacheCountForTesting == cachedBeforeUnified)

        // Direct applyDiffResult with precomputed highlights clears cache and preserves precomputed spans
        controller.setViewMode(.sideBySide)
        controller.applyDiffResult(.text(eagerDoc))
        #expect(controller.intraLineSpanCacheCountForTesting == 0)

        let emojiRowIndex = 2
        let precomputedCell = try #require(
            controller.tableView(table, viewFor: nil, row: emojiRowIndex) as? SideBySideDiffRowCell
        )
        #expect(highlightSpans(in: precomputedCell.leftCodeAttributedStringForTesting) == eagerDoc.sideBySideRows[emojiRowIndex].leftHighlights)
        #expect(highlightSpans(in: precomputedCell.rightCodeAttributedStringForTesting) == eagerDoc.sideBySideRows[emojiRowIndex].rightHighlights)
        #expect(controller.intraLineSpanCacheCountForTesting == 0)
    }

    @Test("FileDiffService throws CancellationError mid-diff on cooperative cancellation")
    func cooperativeCancellationThrowsMidDiff() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let lineCount = 1_500
        let leftLines = (0..<lineCount).map { "  let leftValue_\($0) = \"alpha_\($0)\"  " }
        let rightLines = (0..<lineCount).map { "let rightValue_\($0) = \"beta_\($0)\"" }

        let leftURL = dir.appendingPathComponent("cancel-left.txt")
        let rightURL = dir.appendingPathComponent("cancel-right.txt")
        try Data((leftLines.joined(separator: "\n") + "\n").utf8).write(to: leftURL)
        try Data((rightLines.joined(separator: "\n") + "\n").utf8).write(to: rightURL)

        var syncChecks = 0
        #expect(throws: CancellationError.self) {
            _ = try FileDiffService.computeDiffSync(
                leftURL: leftURL,
                rightURL: rightURL,
                options: FileDiffService.Options(ignoreWhitespace: true, includeIntraLineHighlights: true),
                isCancelled: {
                    syncChecks += 1
                    return syncChecks > 7
                }
            )
        }
        #expect(syncChecks >= 8)

        let leftMeta = FileDiffService.FileMetadata(url: leftURL, fileSizeBytes: 1)
        let rightMeta = FileDiffService.FileMetadata(url: rightURL, fileSizeBytes: 1)

        var wsChecks = 0
        #expect(throws: CancellationError.self) {
            _ = try FileDiffService.computeTextDiff(
                leftLines: leftLines,
                rightLines: rightLines,
                leftMetadata: leftMeta,
                rightMetadata: rightMeta,
                options: FileDiffService.Options(ignoreWhitespace: true, includeIntraLineHighlights: false),
                isCancelled: {
                    wsChecks += 1
                    return wsChecks > 2
                }
            )
        }

        var hunkChecks = 0
        #expect(throws: CancellationError.self) {
            _ = try FileDiffService.computeTextDiff(
                leftLines: leftLines,
                rightLines: rightLines,
                leftMetadata: leftMeta,
                rightMetadata: rightMeta,
                options: FileDiffService.Options(ignoreWhitespace: false, includeIntraLineHighlights: false),
                isCancelled: {
                    hunkChecks += 1
                    return hunkChecks > 30
                }
            )
        }

        var eagerChecks = 0
        #expect(throws: CancellationError.self) {
            _ = try FileDiffService.computeTextDiff(
                leftLines: leftLines,
                rightLines: rightLines,
                leftMetadata: leftMeta,
                rightMetadata: rightMeta,
                options: FileDiffService.Options(ignoreWhitespace: false, includeIntraLineHighlights: true),
                isCancelled: {
                    eagerChecks += 1
                    return eagerChecks > 45
                }
            )
        }
    }

    @Test("FileDiffService skips text SHA-256 by default while preserving opt-in text and binary SHA-256 digests")
    func textSHA256SkipAndBinaryPreservation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let leftTextURL = dir.appendingPathComponent("sha-left.txt")
        let rightTextURL = dir.appendingPathComponent("sha-right.txt")
        try Data("alpha\nbeta\n".utf8).write(to: leftTextURL)
        try Data("alpha\ngamma\n".utf8).write(to: rightTextURL)

        let defaultResult = try await FileDiffService.computeDiff(leftURL: leftTextURL, rightURL: rightTextURL)
        guard case .text(let defaultDoc) = defaultResult else {
            Issue.record("Expected text diff result")
            return
        }
        #expect(defaultDoc.left.sha256.isEmpty)
        #expect(defaultDoc.right.sha256.isEmpty)

        let hashedResult = try await FileDiffService.computeDiff(
            leftURL: leftTextURL,
            rightURL: rightTextURL,
            options: FileDiffService.Options(computeTextSHA256: true)
        )
        guard case .text(let hashedDoc) = hashedResult else {
            Issue.record("Expected text diff result with SHA-256")
            return
        }
        #expect(hashedDoc.left.sha256.count == 64)
        #expect(hashedDoc.right.sha256.count == 64)
        #expect(hashedDoc.left.sha256 != hashedDoc.right.sha256)

        let leftBinURL = dir.appendingPathComponent("sha-left.bin")
        let rightBinURL = dir.appendingPathComponent("sha-right.bin")
        try Data([0x00, 0x01, 0x02]).write(to: leftBinURL)
        try Data([0x00, 0x01, 0x03]).write(to: rightBinURL)

        let binaryResult = try await FileDiffService.computeDiff(leftURL: leftBinURL, rightURL: rightBinURL)
        guard case .binary(let binarySummary) = binaryResult else {
            Issue.record("Expected binary summary result")
            return
        }
        #expect(binarySummary.left.sha256.count == 64)
        #expect(binarySummary.right.sha256.count == 64)
        #expect(binarySummary.left.sha256 != binarySummary.right.sha256)
    }

    @Test("FileDiffService prefix and suffix trimming handles identical, insertion, deletion, and repeated lines")
    func prefixAndSuffixTrimmingEdgeCases() {
        let leftMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/trim-left.txt"), fileSizeBytes: 10)
        let rightMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/trim-right.txt"), fileSizeBytes: 10)

        let identicalDoc = FileDiffService.computeTextDiff(
            leftText: "a\nb\nc\nd\n",
            rightText: "a\nb\nc\nd\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
        #expect(identicalDoc.isIdentical)
        #expect(identicalDoc.hunks.isEmpty)
        #expect(identicalDoc.stats.unchangedLines == 4)

        let insertionDoc = FileDiffService.computeTextDiff(
            leftText: "a\nd\n",
            rightText: "a\nb\nc\nd\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
        #expect(insertionDoc.stats.unchangedLines == 2)
        #expect(insertionDoc.stats.addedLines == 2)
        #expect(insertionDoc.stats.removedLines == 0)
        #expect(insertionDoc.hunks.count == 1)

        let deletionDoc = FileDiffService.computeTextDiff(
            leftText: "a\nb\nc\nd\n",
            rightText: "a\nd\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
        #expect(deletionDoc.stats.unchangedLines == 2)
        #expect(deletionDoc.stats.addedLines == 0)
        #expect(deletionDoc.stats.removedLines == 2)
        #expect(deletionDoc.hunks.count == 1)

        let repeatedDoc = FileDiffService.computeTextDiff(
            leftText: "a\na\n",
            rightText: "a\na\na\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
        #expect(repeatedDoc.stats.unchangedLines == 2)
        #expect(repeatedDoc.stats.addedLines == 1)
        #expect(repeatedDoc.stats.removedLines == 0)
    }

    @Test("FileDiffWindowController loads text diffs lazily and computes highlights only for visible rows")
    @MainActor
    func windowControllerLazyVisibleRowComputation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var leftLines = ["prefix0", "prefix1"]
        var rightLines = ["prefix0", "prefix1"]
        for idx in 0..<200 {
            leftLines.append("let item_\(idx) = \"old_\(idx)\"")
            rightLines.append("let item_\(idx) = \"new_\(idx)\"")
        }
        leftLines.append(contentsOf: ["suffix0", "suffix1"])
        rightLines.append(contentsOf: ["suffix0", "suffix1"])

        let leftURL = dir.appendingPathComponent("visible-left.swift")
        let rightURL = dir.appendingPathComponent("visible-right.swift")
        try Data((leftLines.joined(separator: "\n") + "\n").utf8).write(to: leftURL)
        try Data((rightLines.joined(separator: "\n") + "\n").utf8).write(to: rightURL)

        let controller = FileDiffWindowController(
            leftURL: leftURL,
            rightURL: rightURL,
            autoLoad: false
        )
        defer { controller.close() }

        controller.reloadDiff()
        await controller.waitForDiffLoadForTesting()

        guard case .text(let doc) = controller.diffResult else {
            Issue.record("Expected loaded text diff document")
            return
        }
        #expect(doc.stats.modifiedRows == 200)
        #expect(doc.left.sha256.isEmpty)
        #expect(doc.right.sha256.isEmpty)
        #expect(doc.sideBySideRows.allSatisfy { $0.leftHighlights.isEmpty && $0.rightHighlights.isEmpty })
        #expect(doc.unifiedRows.allSatisfy { $0.highlights.isEmpty })

        let table = controller.diffTableViewForTesting
        for rowIndex in 0..<6 {
            _ = controller.tableView(table, viewFor: nil, row: rowIndex)
        }

        let firstModifiedCell = try #require(
            controller.tableView(table, viewFor: nil, row: 2) as? SideBySideDiffRowCell
        )
        #expect(!highlightSpans(in: firstModifiedCell.leftCodeAttributedStringForTesting).isEmpty)
        #expect(!highlightSpans(in: firstModifiedCell.rightCodeAttributedStringForTesting).isEmpty)

        let cachedAfterVisible = controller.intraLineSpanCacheCountForTesting
        #expect(cachedAfterVisible >= 4)
        #expect(cachedAfterVisible < doc.stats.modifiedRows)

        // Repeated redraw of already-rendered visible rows hits cache without computing new entries
        _ = controller.tableView(table, viewFor: nil, row: 2)
        #expect(controller.intraLineSpanCacheCountForTesting == cachedAfterVisible)
    }

    @Test("FileDiffService ignoreCase works independently and with ignoreWhitespace across line matching and intra-line spans")
    func ignoreCaseOptionAndIntraLineSpans() {
        let leftMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/case-a.sql"), fileSizeBytes: 60)
        let rightMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/case-b.sql"), fileSizeBytes: 62)

        let leftText = "SELECT id FROM users\n  WHERE active = TRUE\nORDER BY name\n"
        let rightText = "select id from users\nwhere   active = true\nORDER BY title\n"

        let strictDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(ignoreWhitespace: false, ignoreCase: false)
        )
        #expect(strictDoc.stats.unchangedLines == 0)
        #expect(strictDoc.hunks.count == 1)

        let ignoreCaseOnly = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(ignoreWhitespace: false, ignoreCase: true)
        )
        #expect(ignoreCaseOnly.ignoreCase)
        #expect(ignoreCaseOnly.stats.unchangedLines == 1)
        #expect(ignoreCaseOnly.hunks.count == 1)

        let combinedDoc = FileDiffService.computeTextDiff(
            leftText: leftText,
            rightText: rightText,
            leftMetadata: leftMeta,
            rightMetadata: rightMeta,
            options: FileDiffService.Options(ignoreWhitespace: true, ignoreCase: true)
        )
        #expect(combinedDoc.stats.unchangedLines == 2)
        #expect(combinedDoc.hunks.count == 1)
        #expect(combinedDoc.hunks[0].leftLineRange == 2..<3)
        #expect(combinedDoc.hunks[0].rightLineRange == 2..<3)

        // Intra-line highlights ignore case-only differences while highlighting real token changes
        let spans = FileDiffService.computeIntraLineSpans(
            left: "SELECT Name FROM Users",
            right: "select title from users",
            ignoreCase: true
        )
        #expect(!spans.left.isEmpty)
        #expect(!spans.right.isEmpty)
        let leftNS = "SELECT Name FROM Users" as NSString
        let rightNS = "select title from users" as NSString
        #expect(leftNS.substring(with: spans.left[0].nsRange) == "Name")
        #expect(rightNS.substring(with: spans.right[0].nsRange) == "title")

        let caseOnlySpans = FileDiffService.computeIntraLineSpans(
            left: "Hello World",
            right: "hello world",
            ignoreCase: true
        )
        #expect(caseOnlySpans.left.isEmpty)
        #expect(caseOnlySpans.right.isEmpty)
    }

    @Test("FileDiffService exposes exact 0-based DiffHunk line ranges and applies bidirectional hunk merges")
    func diffHunkRangesAndBidirectionalApply() {
        let leftMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/merge-l.txt"), fileSizeBytes: 40)
        let rightMeta = FileDiffService.FileMetadata(url: URL(fileURLWithPath: "/tmp/merge-r.txt"), fileSizeBytes: 40)

        let leftLines = ["header", "leftOnly1", "leftOnly2", "middle", "oldVal", "footer"]
        let rightLines = ["header", "middle", "newVal", "extraRight", "footer"]

        let doc = FileDiffService.computeTextDiff(
            leftText: leftLines.joined(separator: "\n") + "\n",
            rightText: rightLines.joined(separator: "\n") + "\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )

        #expect(doc.hunks.count == 2)
        // Hunk 0: pure deletion on right (left 1..<3, right 1..<1)
        #expect(doc.hunks[0].leftLineRange == 1..<3)
        #expect(doc.hunks[0].rightLineRange == 1..<1)
        // Hunk 1: modification + insertion (left 4..<5, right 2..<4)
        #expect(doc.hunks[1].leftLineRange == 4..<5)
        #expect(doc.hunks[1].rightLineRange == 2..<4)

        let mergedLR = FileDiffService.applyHunk(
            doc.hunks[0],
            direction: .leftToRight,
            leftLines: leftLines,
            rightLines: rightLines
        )
        #expect(mergedLR.leftLines == leftLines)
        #expect(mergedLR.rightLines == ["header", "leftOnly1", "leftOnly2", "middle", "newVal", "extraRight", "footer"])

        let mergedRL = FileDiffService.applyHunk(
            doc.hunks[1],
            direction: .rightToLeft,
            leftLines: leftLines,
            rightLines: rightLines
        )
        #expect(mergedRL.rightLines == rightLines)
        #expect(mergedRL.leftLines == ["header", "leftOnly1", "leftOnly2", "middle", "newVal", "extraRight", "footer"])
    }

    @Test("FileDiffService preserves LF, CRLF, CR, and trailing newline state during serialization")
    func lineEndingDetectionAndPreservation() {
        let crlfFormat = FileDiffService.detectTextFormat("a\r\nb\r\n")
        #expect(crlfFormat == FileDiffService.TextFileFormat(lineEnding: .crlf, hasTrailingNewline: true))
        #expect(FileDiffService.joinLines(["a", "b"], format: crlfFormat) == "a\r\nb\r\n")

        let crNoTrailing = FileDiffService.detectTextFormat("a\rb")
        #expect(crNoTrailing == FileDiffService.TextFileFormat(lineEnding: .cr, hasTrailingNewline: false))
        #expect(FileDiffService.joinLines(["a", "b"], format: crNoTrailing) == "a\rb")

        let lfNoTrailing = FileDiffService.detectTextFormat("single")
        #expect(lfNoTrailing == FileDiffService.TextFileFormat(lineEnding: .lf, hasTrailingNewline: false))
        #expect(FileDiffService.joinLines(["single"], format: lfNoTrailing) == "single")

        let emptyFormat = FileDiffService.detectTextFormat("")
        #expect(emptyFormat == FileDiffService.TextFileFormat(lineEnding: .lf, hasTrailingNewline: false))
        #expect(FileDiffService.joinLines([], format: crlfFormat) == "")
    }

    @Test("FileDiffWindowController supports hunk merge, multi-step undo/redo, independent dirty tracking, and inline editing")
    @MainActor
    func diffWindowMergeInlineEditAndUndoRedo() throws {
        let poster = FileDiffRecordingAnnouncementPoster()
        let scheduler = FileDiffQueuedAnnouncementScheduler()
        let announcementService = AccessibilityAnnouncementService(poster: poster, scheduler: scheduler)

        let left = URL(fileURLWithPath: "/tmp/merge-ui-left.txt")
        let right = URL(fileURLWithPath: "/tmp/merge-ui-right.txt")
        let controller = FileDiffWindowController(
            leftURL: left,
            rightURL: right,
            announcementService: announcementService,
            autoLoad: false
        )
        defer { controller.close() }

        let leftMeta = FileDiffService.FileMetadata(url: left, fileSizeBytes: 30)
        let rightMeta = FileDiffService.FileMetadata(url: right, fileSizeBytes: 30)
        let doc = FileDiffService.computeTextDiff(
            leftText: "line1\nleftA\nline3\nleftB\n",
            rightText: "line1\nrightA\nline3\nrightB\n",
            leftMetadata: leftMeta,
            rightMetadata: rightMeta
        )
        controller.applyDiffResult(.text(doc))

        #expect(!controller.isLeftDirty)
        #expect(!controller.isRightDirty)
        #expect(!controller.canUndo)
        #expect(!controller.canRedo)

        // Verify inline merge buttons appear on the first row of hunk 0
        let table = controller.diffTableViewForTesting
        let hunkCell = try #require(controller.tableView(table, viewFor: nil, row: 1) as? SideBySideDiffRowCell)
        #expect(!hunkCell.copyLeftToRightButtonForTesting.isHidden)
        #expect(!hunkCell.copyRightToLeftButtonForTesting.isHidden)
        let unchangedCell = try #require(controller.tableView(table, viewFor: nil, row: 0) as? SideBySideDiffRowCell)
        #expect(unchangedCell.copyLeftToRightButtonForTesting.isHidden)

        // Copy hunk 0 Left -> Right
        #expect(controller.copyHunk(at: 0, direction: .leftToRight))
        #expect(!controller.isLeftDirty)
        #expect(controller.isRightDirty)
        #expect(controller.rightBufferLinesForTesting[1] == "leftA")
        #expect(controller.canUndo)
        #expect(!controller.canRedo)
        #expect(controller.rightPathLabelForTesting.stringValue.hasPrefix("• "))
        #expect(!controller.leftPathLabelForTesting.stringValue.hasPrefix("• "))

        // Inline edit on right side line 4 (row 3)
        #expect(controller.beginInlineEdit(row: 3, side: .right))
        #expect(controller.isInlineEditing)
        let editorField = try #require(controller.inlineEditorFieldForTesting)
        #expect(editorField.cell is VerticallyCenteredTextFieldCell)
        #expect(!editorField.usesSingleLineMode)
        editorField.stringValue = "editedRightB"
        #expect(controller.commitInlineEdit())
        #expect(!controller.isInlineEditing)
        #expect(controller.rightBufferLinesForTesting[3] == "editedRightB")

        // Inline edit cancel preserves buffer
        #expect(controller.beginInlineEdit(row: 3, side: .right))
        controller.inlineEditorFieldForTesting?.stringValue = "discardedText"
        controller.cancelInlineEdit()
        #expect(!controller.isInlineEditing)
        #expect(controller.rightBufferLinesForTesting[3] == "editedRightB")

        // Multi-step Undo and Redo
        #expect(controller.undoEdit())
        #expect(controller.rightBufferLinesForTesting[3] == "rightB")
        #expect(controller.isRightDirty)
        #expect(controller.canRedo)

        #expect(controller.undoEdit())
        #expect(controller.rightBufferLinesForTesting[1] == "rightA")
        #expect(!controller.isRightDirty)
        #expect(!controller.canUndo)

        #expect(controller.redoEdit())
        #expect(controller.rightBufferLinesForTesting[1] == "leftA")
        #expect(controller.isRightDirty)

        // Toggle Ignore Case announces and preserves in-memory edits
        controller.toggleIgnoreCase()
        #expect(controller.ignoreCase)
        #expect(controller.isRightDirty)

        scheduler.flush()
        #expect(!poster.messages.isEmpty)
    }

    @Test("FileDiffWindowController saves atomically preserving permissions/line endings, guards read-only, and resolves external conflicts")
    @MainActor
    func atomicSavePermissionsReadOnlyAndConflicts() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let leftURL = dir.appendingPathComponent("save-left.sh")
        let rightURL = dir.appendingPathComponent("save-right.sh")
        try Data("echo OLD\r\necho TWO\r\n".utf8).write(to: leftURL)
        try Data("echo NEW\r\necho TWO\r\n".utf8).write(to: rightURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rightURL.path)

        let controller = FileDiffWindowController(
            leftURL: leftURL,
            rightURL: rightURL,
            autoLoad: false
        )
        defer { controller.close() }

        controller.reloadDiff(discardUnsavedChanges: true)
        await controller.waitForDiffLoadForTesting()

        #expect(controller.copyActiveHunk(direction: .leftToRight))
        #expect(controller.isRightDirty)

        let saved = await controller.saveChanges(side: .right)
        #expect(saved)
        #expect(!controller.isRightDirty)

        let savedData = try Data(contentsOf: rightURL)
        #expect(String(data: savedData, encoding: .utf8) == "echo OLD\r\necho TWO\r\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: rightURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
        #expect(perms == 0o755)

        // External conflict detection: modify file on disk with newer timestamp
        #expect(controller.beginInlineEdit(row: 0, side: .right))
        controller.inlineEditorFieldForTesting?.stringValue = "echo LOCAL"
        #expect(controller.commitInlineEdit())
        #expect(controller.isRightDirty)

        try Data("echo EXTERNAL\r\necho TWO\r\n".utf8).write(to: rightURL)
        let futureDate = Date().addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: rightURL.path)

        var conflictObserved = false
        controller.externalConflictDecisionForTesting = { side in
            conflictObserved = (side == .right)
            return .cancel
        }
        let cancelledSave = await controller.saveChanges(side: .right)
        #expect(conflictObserved)
        #expect(!cancelledSave)
        #expect(controller.isRightDirty)

        controller.externalConflictDecisionForTesting = { _ in .overwrite }
        let overwrittenSave = await controller.saveChanges(side: .right)
        #expect(overwrittenSave)
        #expect(!controller.isRightDirty)
        #expect(try String(contentsOf: rightURL, encoding: .utf8) == "echo LOCAL\r\necho TWO\r\n")

        // Unsaved close prompt: cancel keeps window open, discard allows close
        #expect(controller.beginInlineEdit(row: 0, side: .right))
        controller.inlineEditorFieldForTesting?.stringValue = "echo UNSAVED"
        #expect(controller.commitInlineEdit())
        let window = try #require(controller.window)

        controller.unsavedChangesDecisionForTesting = { .cancel }
        #expect(!controller.windowShouldClose(window))
        #expect(controller.isRightDirty)

        controller.unsavedChangesDecisionForTesting = { .discard }
        #expect(controller.windowShouldClose(window))
        #expect(!controller.isRightDirty)

        // Read-only guard disables merge-to-read-only and inline edit
        let roLeft = dir.appendingPathComponent("ro-left.txt")
        let roRight = dir.appendingPathComponent("ro-right.txt")
        try Data("alpha\n".utf8).write(to: roLeft)
        try Data("beta\n".utf8).write(to: roRight)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: roRight.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: roRight.path) }

        let roController = FileDiffWindowController(leftURL: roLeft, rightURL: roRight, autoLoad: false)
        defer { roController.close() }
        roController.reloadDiff(discardUnsavedChanges: true)
        await roController.waitForDiffLoadForTesting()

        #expect(roController.isRightReadOnly)
        #expect(!roController.copyLeftToRightButtonForTesting.isEnabled)
        #expect(!roController.copyActiveHunk(direction: .leftToRight))
        #expect(!roController.beginInlineEdit(row: 0, side: .right))
        #expect(roController.copyActiveHunk(direction: .rightToLeft))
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

        let caseBtn = controller.ignoreCaseButtonForTesting
        let caseAccessibleName = try #require(caseBtn.accessibilityLabel())
        #expect(!caseBtn.title.isEmpty)
        #expect(caseAccessibleName.contains(caseBtn.title))
        #expect(caseAccessibleName.hasPrefix(caseBtn.title))
        let caseHelp = try #require(caseBtn.accessibilityHelp())
        #expect(caseHelp.contains("⌥C"))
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
