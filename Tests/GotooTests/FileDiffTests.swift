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
