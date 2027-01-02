import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Conditional Conflict Rules & Per-Server Transfer Overrides")
struct ConditionalConflictServerOverrideTests {

    private func makeTempDir(_ prefix: String = "gotoo-cond-conflict") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeEntry(
        name: String,
        isDirectory: Bool = false,
        size: Int64? = nil,
        modifiedAt: Date? = nil,
        isRemote: Bool = false
    ) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: isDirectory,
            fileSize: size,
            modificationDate: modifiedAt,
            isRemote: isRemote
        )
    }

    // MARK: - 1. ConditionalConflictEvaluator Rules & Fallbacks

    @Test("ConditionalConflictEvaluator evaluates overwriteIfNewer, overwriteIfDifferentSize, and overwriteIfLarger")
    func conditionalEvaluatorRules() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)

        let newerSrc = makeEntry(name: "app.js", size: 200, modifiedAt: newer)
        let olderDst = makeEntry(name: "app.js", size: 100, modifiedAt: older, isRemote: true)
        let sameDateDst = makeEntry(name: "app.js", size: 200, modifiedAt: newer, isRemote: true)
        let largerDst = makeEntry(name: "app.js", size: 400, modifiedAt: newer, isRemote: true)

        // overwriteIfNewer
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfNewer, source: newerSrc, existing: olderDst) == .overwrite)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfNewer, source: olderDst, existing: newerSrc) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfNewer, source: newerSrc, existing: sameDateDst) == .skip)

        // overwriteIfDifferentSize
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfDifferentSize, source: newerSrc, existing: olderDst) == .overwrite)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfDifferentSize, source: newerSrc, existing: largerDst) == .overwrite)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfDifferentSize, source: newerSrc, existing: sameDateDst) == .skip)

        // overwriteIfLarger
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfLarger, source: newerSrc, existing: olderDst) == .overwrite)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfLarger, source: newerSrc, existing: sameDateDst) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfLarger, source: newerSrc, existing: largerDst) == .skip)

        // Unconditional policies pass through unchanged
        #expect(ConditionalConflictEvaluator.resolve(policy: .keepBoth, source: newerSrc, existing: olderDst) == .keepBoth)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwrite, source: olderDst, existing: newerSrc) == .overwrite)
        #expect(ConditionalConflictEvaluator.resolve(policy: .resume, source: olderDst, existing: newerSrc) == .resume)
        #expect(ConditionalConflictEvaluator.resolve(policy: .skip, source: newerSrc, existing: olderDst) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .merge, source: newerSrc, existing: olderDst) == .merge)
    }

    @Test("ConditionalConflictEvaluator skips deterministically when required metadata is missing or either item is a directory")
    func conditionalEvaluatorMissingMetadataAndDirectories() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let fullFile = makeEntry(name: "data.bin", size: 512, modifiedAt: timestamp)
        let nilDateFile = makeEntry(name: "data.bin", size: 128, modifiedAt: nil)
        let nilSizeFile = makeEntry(name: "data.bin", size: nil, modifiedAt: timestamp)
        let srcDir = makeEntry(name: "Folder", isDirectory: true, size: 1024, modifiedAt: timestamp.addingTimeInterval(60))
        let dstDir = makeEntry(name: "Folder", isDirectory: true, size: 256, modifiedAt: timestamp, isRemote: true)

        // Missing modificationDate -> overwriteIfNewer skips
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfNewer, source: nilDateFile, existing: fullFile) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfNewer, source: fullFile, existing: nilDateFile) == .skip)

        // Missing fileSize -> size-based rules skip
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfDifferentSize, source: nilSizeFile, existing: fullFile) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfDifferentSize, source: fullFile, existing: nilSizeFile) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfLarger, source: nilSizeFile, existing: fullFile) == .skip)
        #expect(ConditionalConflictEvaluator.resolve(policy: .overwriteIfLarger, source: fullFile, existing: nilSizeFile) == .skip)

        // Directory conflicts under conditional rules skip unless Merge is selected
        for rule: ConflictPolicy in [.overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger] {
            #expect(ConditionalConflictEvaluator.resolve(policy: rule, source: srcDir, existing: dstDir) == .skip)
            #expect(ConditionalConflictEvaluator.resolve(policy: rule, source: srcDir, existing: fullFile) == .skip)
            #expect(ConditionalConflictEvaluator.resolve(policy: rule, source: fullFile, existing: dstDir) == .skip)
        }
        #expect(ConditionalConflictEvaluator.resolve(policy: .merge, source: srcDir, existing: dstDir) == .merge)
    }

    // MARK: - 2. Local FileService Conditional Copy & resolveTarget

    @Test("FileService.copyURLs evaluates conditional rules per file against modification date and size")
    func localFileServiceConditionalCopy() throws {
        let root = try makeTempDir("gotoo-local-cond")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src")
        let dstDir = root.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_010_000)

        let srcNewer = srcDir.appendingPathComponent("newer.txt")
        let dstOlder = dstDir.appendingPathComponent("newer.txt")
        try Data("fresh-content".utf8).write(to: srcNewer)
        try Data("stale".utf8).write(to: dstOlder)
        try FileManager.default.setAttributes([.modificationDate: newerDate], ofItemAtPath: srcNewer.path)
        try FileManager.default.setAttributes([.modificationDate: olderDate], ofItemAtPath: dstOlder.path)

        let srcOlder = srcDir.appendingPathComponent("older.txt")
        let dstNewer = dstDir.appendingPathComponent("older.txt")
        try Data("old-src".utf8).write(to: srcOlder)
        try Data("new-dst".utf8).write(to: dstNewer)
        try FileManager.default.setAttributes([.modificationDate: olderDate], ofItemAtPath: srcOlder.path)
        try FileManager.default.setAttributes([.modificationDate: newerDate], ofItemAtPath: dstNewer.path)

        let copyRes = FileService.copyURLs([srcNewer, srcOlder], to: dstDir, conflict: .overwriteIfNewer)
        let copied = try copyRes.get()
        #expect(copied.count == 1)
        #expect(try String(contentsOf: dstOlder, encoding: .utf8) == "fresh-content")
        #expect(try String(contentsOf: dstNewer, encoding: .utf8) == "new-dst")

        // overwriteIfLarger: larger source overwrites, smaller source skips
        let srcSmall = srcDir.appendingPathComponent("sized.txt")
        let dstBig = dstDir.appendingPathComponent("sized.txt")
        try Data("ab".utf8).write(to: srcSmall)
        try Data("abcdef".utf8).write(to: dstBig)
        #expect(FileService.resolveTarget(destination: dstDir, name: "sized.txt", policy: .overwriteIfLarger, source: srcSmall) == nil)
        #expect(FileService.resolveTarget(destination: dstDir, name: "sized.txt", policy: .overwriteIfDifferentSize, source: srcSmall) == dstBig)
    }

    // MARK: - 3. RemoteTransferConflictPlanner Conditional & Resume Policies

    @MainActor
    @Test("RemoteTransferConflictPlanner evaluates conditional rules per item and caches conditional Apply to All")
    func remotePlannerConditionalRulesAndApplyToAll() async {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_005_000)

        let srcA = makeEntry(name: "a.txt", size: 500, modifiedAt: newer)
        let srcB = makeEntry(name: "b.txt", size: 100, modifiedAt: older)
        let srcDir = makeEntry(name: "Folder", isDirectory: true, size: 1024, modifiedAt: newer)

        let dstA = makeEntry(name: "a.txt", size: 200, modifiedAt: older, isRemote: true)
        let dstB = makeEntry(name: "b.txt", size: 300, modifiedAt: newer, isRemote: true)
        let dstDir = makeEntry(name: "Folder", isDirectory: true, size: 512, modifiedAt: older, isRemote: true)
        let existingMap = ["a.txt": dstA, "b.txt": dstB, "Folder": dstDir]

        // Fixed overwriteIfNewer: a.txt overwrites, b.txt skips, Folder skips
        let newerPlan = RemoteTransferConflictPlanner.resolve(
            items: [srcA, srcB, srcDir],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .overwriteIfNewer
        )
        #expect(newerPlan?.map(\.resolvedName) == ["a.txt"])
        #expect(newerPlan?.map(\.policy) == [.overwrite])

        // Ask + Apply to All with overwriteIfNewer prompts once and evaluates each remaining conflict individually
        var promptCalls = 0
        let askConditionalPlan = await RemoteTransferConflictPlanner.resolveAsync(
            items: [srcA, srcB, srcDir],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .ask,
            askHandler: { _, _, _, _ in
                promptCalls += 1
                return (decision: .overwriteIfNewer, applyToAll: true)
            }
        )
        #expect(promptCalls == 1)
        #expect(askConditionalPlan?.map(\.resolvedName) == ["a.txt"])
        #expect(askConditionalPlan?.map(\.policy) == [.overwrite])

        // Global/server .resume option resumes when allowResume is true and falls back to .overwrite otherwise
        let resumeSupported = RemoteTransferConflictPlanner.resolve(
            items: [srcA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .resume,
            allowResume: true
        )
        #expect(resumeSupported?.map(\.policy) == [.resume])

        let resumeFallback = RemoteTransferConflictPlanner.resolve(
            items: [srcA],
            nameForItem: \.name,
            entryForItem: { $0 },
            existingByName: existingMap,
            policyOption: .resume,
            allowResume: false
        )
        #expect(resumeFallback?.map(\.policy) == [.overwrite])
    }

    // MARK: - 4. PersistedConflictPolicy & ConflictPolicyOption Serialization

    @Test("PersistedConflictPolicy round-trips all cases including conditional rules")
    func persistedConflictPolicyRoundTrip() throws {
        let allPolicies: [ConflictPolicy] = [
            .keepBoth,
            .overwrite,
            .resume,
            .skip,
            .merge,
            .overwriteIfNewer,
            .overwriteIfDifferentSize,
            .overwriteIfLarger,
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for policy in allPolicies {
            let persisted = PersistedConflictPolicy(policy: policy)
            let data = try encoder.encode(persisted)
            let decoded = try decoder.decode(PersistedConflictPolicy.self, from: data)
            #expect(decoded == persisted)
            #expect(decoded.conflictPolicy == policy)
        }
    }

    @Test("ConflictPolicyOption exposes resume and conditional rules and preserves legacy Chinese decoding")
    func conflictPolicyOptionCompatibility() throws {
        #expect(ConflictPolicyOption.resume.directPolicy == .resume)
        #expect(ConflictPolicyOption.overwriteIfNewer.directPolicy == .overwriteIfNewer)
        #expect(ConflictPolicyOption.overwriteIfDifferentSize.directPolicy == .overwriteIfDifferentSize)
        #expect(ConflictPolicyOption.overwriteIfLarger.directPolicy == .overwriteIfLarger)

        let decoder = JSONDecoder()
        let legacyOverwrite = try decoder.decode(ConflictPolicyOption.self, from: Data("\"覆盖已有\"".utf8))
        #expect(legacyOverwrite == .overwrite)

        for option in [ConflictPolicyOption.resume, .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger] {
            let data = try JSONEncoder().encode(option)
            let decoded = try decoder.decode(ConflictPolicyOption.self, from: data)
            #expect(decoded == option)
            #expect(!option.localizedTitle.isEmpty)
        }
    }

    // MARK: - 5. ServerConnectionConfig Backward Compatibility & Override Resolution

    @Test("ServerConnectionConfig decodes absent conflictPolicyOverride as nil and round-trips explicit overrides")
    func serverConnectionConfigConflictPolicyOverride() throws {
        let legacyJSON = """
            {
              "id": "33333333-3333-3333-3333-333333333333",
              "name": "Legacy Staging",
              "kind": "SFTP",
              "host": "staging.example.com",
              "port": 22,
              "username": "deploy",
              "basePath": "/srv/www"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.conflictPolicyOverride == nil)
        #expect(decodedLegacy.effectiveConflictPolicy(globalDefault: .ask) == .ask)
        #expect(decodedLegacy.effectiveConflictPolicy(globalDefault: .resume) == .resume)

        let overridden = ServerConnectionConfig(
            name: "Staging",
            kind: .sftp,
            host: "staging.example.com",
            conflictPolicyOverride: .overwriteIfNewer
        )
        #expect(overridden.effectiveConflictPolicy(globalDefault: .ask) == .overwriteIfNewer)
        let data = try JSONEncoder().encode(overridden)
        let roundTripped = try JSONDecoder().decode(ServerConnectionConfig.self, from: data)
        #expect(roundTripped.conflictPolicyOverride == .overwriteIfNewer)
        #expect(roundTripped.effectiveConflictPolicy(globalDefault: .skip) == .overwriteIfNewer)
    }

    // MARK: - 6. ConflictResolutionWindowController Conditional Selector UI

    @MainActor
    @Test("ConflictResolutionWindowController conditional selector scales cleanly and applies chosen conditional decision")
    func conflictResolutionConditionalSelectorUI() throws {
        let dir = try makeTempDir("gotoo-conflict-sheet-ui")
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("src.txt")
        let dst = dir.appendingPathComponent("dst.txt")
        try Data("source".utf8).write(to: src)
        try Data("dest".utf8).write(to: dst)

        let wc = ConflictResolutionWindowController(source: src, existing: dst, remainingCount: 4, allowMerge: false, allowResume: true)
        defer { wc.window?.close() }

        #expect(wc.conditionalRulePopUpForTesting.items.count == 3)
        #expect(!wc.conditionalRulePopUpForTesting.frame.intersects(wc.applyAllCheckForTesting.frame))
        #expect(!wc.applyConditionalButtonForTesting.frame.intersects(wc.applyAllCheckForTesting.frame))
        for card in wc.conflictCardsForTesting {
            #expect(!wc.conditionalRulePopUpForTesting.frame.intersects(card.frame))
            #expect(!wc.applyConditionalButtonForTesting.frame.intersects(card.frame))
        }

        wc.conditionalRulePopUpForTesting.selectItem(at: 1)
        wc.triggerApplyConditionalForTesting()
        #expect(wc.selectedDecisionForTesting == .overwriteIfDifferentSize)
    }

    @Test("ConditionalConflictEvaluator.evaluate returns structured policy and reason matching resolve")
    func conditionalEvaluatorStructuredEvaluation() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)

        let newerLarger = makeEntry(name: "report.pdf", size: 400, modifiedAt: newer)
        let olderSmaller = makeEntry(name: "report.pdf", size: 100, modifiedAt: older, isRemote: true)
        let sameBoth = makeEntry(name: "report.pdf", size: 400, modifiedAt: newer, isRemote: true)
        let missingDate = makeEntry(name: "report.pdf", size: 400, modifiedAt: nil)
        let missingSize = makeEntry(name: "report.pdf", size: nil, modifiedAt: newer)
        let folder = makeEntry(name: "Docs", isDirectory: true, size: 1024, modifiedAt: newer)

        let cases: [(ConflictPolicy, FileEntry, FileEntry, ConflictPolicy, ConditionalConflictEvaluator.Reason)] = [
            (.overwriteIfNewer, newerLarger, olderSmaller, .overwrite, .sourceNewer),
            (.overwriteIfNewer, olderSmaller, newerLarger, .skip, .sourceOlder),
            (.overwriteIfNewer, newerLarger, sameBoth, .skip, .sameModificationDate),
            (.overwriteIfNewer, missingDate, olderSmaller, .skip, .missingModificationDate),
            (.overwriteIfDifferentSize, newerLarger, olderSmaller, .overwrite, .differentFileSize),
            (.overwriteIfDifferentSize, newerLarger, sameBoth, .skip, .sameFileSize),
            (.overwriteIfDifferentSize, missingSize, olderSmaller, .skip, .missingFileSize),
            (.overwriteIfLarger, newerLarger, olderSmaller, .overwrite, .sourceLarger),
            (.overwriteIfLarger, olderSmaller, newerLarger, .skip, .sourceSmaller),
            (.overwriteIfLarger, newerLarger, sameBoth, .skip, .sameFileSize),
            (.overwriteIfLarger, newerLarger, missingSize, .skip, .missingFileSize),
            (.overwriteIfNewer, folder, folder, .skip, .directoryConflict),
            (.overwriteIfLarger, folder, olderSmaller, .skip, .directoryConflict),
            (.overwriteIfDifferentSize, newerLarger, folder, .skip, .directoryConflict),
            (.merge, folder, folder, .merge, .unconditional),
        ]

        for (policy, src, dst, expectedPolicy, expectedReason) in cases {
            let evaluation = ConditionalConflictEvaluator.evaluate(policy: policy, source: src, existing: dst)
            #expect(evaluation.resolvedPolicy == expectedPolicy)
            #expect(evaluation.reason == expectedReason)
            #expect(ConditionalConflictEvaluator.resolve(policy: policy, source: src, existing: dst) == evaluation.resolvedPolicy)
        }
    }

    @MainActor
    @Test("ConflictResolutionWindowController hides conditional controls on folder conflicts and scales cleanly up to 200%")
    func conflictResolutionHidesConditionalControlsForDirectories() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)
        let srcFolder = makeEntry(name: "Assets", isDirectory: true, size: nil, modifiedAt: newer)
        let dstFolder = makeEntry(name: "Assets", isDirectory: true, size: nil, modifiedAt: older)
        let srcFile = makeEntry(name: "Assets", isDirectory: false, size: 200, modifiedAt: newer)
        let dstFile = makeEntry(name: "Assets", isDirectory: false, size: 100, modifiedAt: older)

        DesignTokens.configureTextScale(1.0)
        let folderWC = ConflictResolutionWindowController(
            sourceEntry: srcFolder,
            existingEntry: dstFolder,
            remainingCount: 2,
            allowMerge: true,
            allowResume: false
        )
        defer { folderWC.window?.close() }

        let fileWC = ConflictResolutionWindowController(
            sourceEntry: srcFile,
            existingEntry: dstFile,
            remainingCount: 2,
            allowMerge: false,
            allowResume: false
        )
        defer { fileWC.window?.close() }

        #expect(folderWC.conditionalRuleLabelForTesting.isHidden)
        #expect(folderWC.conditionalRulePopUpForTesting.isHidden)
        #expect(!folderWC.conditionalRulePopUpForTesting.isEnabled)
        #expect(folderWC.applyConditionalButtonForTesting.isHidden)
        #expect(!folderWC.applyConditionalButtonForTesting.isEnabled)
        #expect(folderWC.conditionalPreviewLabelForTesting.isHidden)

        // Vertical space is reclaimed on folder conflicts relative to file conflicts.
        let folderHeight = folderWC.window?.contentView?.bounds.height ?? 0
        let fileHeight = fileWC.window?.contentView?.bounds.height ?? 0
        #expect(folderHeight < fileHeight)

        // Hidden conditional controls are excluded from the keyboard focus loop.
        let loop = folderWC.rebuildKeyViewLoop()
        let containsHiddenPopUp = loop.contains { $0 === folderWC.conditionalRulePopUpForTesting }
        let containsHiddenApply = loop.contains { $0 === folderWC.applyConditionalButtonForTesting }
        #expect(!containsHiddenPopUp)
        #expect(!containsHiddenApply)

        // Triggering apply conditional on a directory conflict is a no-op.
        folderWC.triggerApplyConditionalForTesting()
        #expect(folderWC.selectedDecisionForTesting == .skip)

        // Mixed file/folder conflict also gates conditional rules.
        let mixedWC = ConflictResolutionWindowController(
            sourceEntry: srcFile,
            existingEntry: dstFolder,
            remainingCount: 0,
            allowMerge: false,
            allowResume: false
        )
        defer { mixedWC.window?.close() }
        #expect(mixedWC.conditionalRulePopUpForTesting.isHidden)
        #expect(mixedWC.applyConditionalButtonForTesting.isHidden)
        #expect(mixedWC.conditionalPreviewLabelForTesting.isHidden)

        // Folder conflict layout has zero overlap at 100%, 150%, and 200% text scale.
        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            folderWC.applyTextScale()
            let cards = folderWC.conflictCardsForTesting
            #expect(cards.count == 2)
            #expect(!cards[0].frame.intersects(cards[1].frame))
            for card in cards {
                #expect(!folderWC.applyAllCheckForTesting.frame.intersects(card.frame))
                for button in folderWC.actionButtonsForTesting {
                    #expect(!button.frame.intersects(card.frame))
                }
            }
            for button in folderWC.actionButtonsForTesting {
                #expect(!button.frame.intersects(folderWC.applyAllCheckForTesting.frame))
            }
        }
    }

    @MainActor
    @Test("ConflictResolutionWindowController uses three-state date comparison for card newer badges")
    func conflictResolutionThreeStateDateBadges() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)

        let sourceNewerWC = ConflictResolutionWindowController(
            sourceEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: newer),
            existingEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: older),
            remainingCount: 0
        )
        defer { sourceNewerWC.window?.close() }
        #expect(sourceNewerWC.conflictCardIsNewerFlagsForTesting == [true, false])

        let existingNewerWC = ConflictResolutionWindowController(
            sourceEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: older),
            existingEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: newer),
            remainingCount: 0
        )
        defer { existingNewerWC.window?.close() }
        #expect(existingNewerWC.conflictCardIsNewerFlagsForTesting == [false, true])

        let equalDateWC = ConflictResolutionWindowController(
            sourceEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: newer),
            existingEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: newer),
            remainingCount: 0
        )
        defer { equalDateWC.window?.close() }
        #expect(equalDateWC.conflictCardIsNewerFlagsForTesting == [false, false])
        #expect(
            equalDateWC.conflictCardBadgeTextsForTesting == [
                GotooL10n.text("conflict.card.source", defaultValue: "Source"),
                GotooL10n.text("conflict.card.existing", defaultValue: "Existing"),
            ]
        )

        let missingSrcDateWC = ConflictResolutionWindowController(
            sourceEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: nil),
            existingEntry: makeEntry(name: "a.txt", size: 10, modifiedAt: newer),
            remainingCount: 0
        )
        defer { missingSrcDateWC.window?.close() }
        #expect(missingSrcDateWC.conflictCardIsNewerFlagsForTesting == [false, false])

        let missingBothDatesWC = ConflictResolutionWindowController(
            sourceEntry: makeEntry(name: "Folder", isDirectory: true, size: nil, modifiedAt: nil),
            existingEntry: makeEntry(name: "Folder", isDirectory: true, size: nil, modifiedAt: nil),
            remainingCount: 0
        )
        defer { missingBothDatesWC.window?.close() }
        #expect(missingBothDatesWC.conflictCardIsNewerFlagsForTesting == [false, false])
    }

    @MainActor
    @Test("ConflictResolutionWindowController updates live outcome preview in parity with evaluator and apply-to-all state")
    func conflictResolutionLivePreviewParity() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)

        let rulePolicies: [ConflictPolicy] = [.overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger]
        let pairs: [(FileEntry, FileEntry)] = [
            (makeEntry(name: "f.bin", size: 400, modifiedAt: newer), makeEntry(name: "f.bin", size: 100, modifiedAt: older)),
            (makeEntry(name: "f.bin", size: 100, modifiedAt: older), makeEntry(name: "f.bin", size: 400, modifiedAt: newer)),
            (makeEntry(name: "f.bin", size: 200, modifiedAt: newer), makeEntry(name: "f.bin", size: 200, modifiedAt: newer)),
            (makeEntry(name: "f.bin", size: nil, modifiedAt: nil), makeEntry(name: "f.bin", size: 200, modifiedAt: newer)),
        ]

        for (src, dst) in pairs {
            let wc = ConflictResolutionWindowController(
                sourceEntry: src,
                existingEntry: dst,
                remainingCount: 3
            )
            defer { wc.window?.close() }

            #expect(!wc.conditionalPreviewLabelForTesting.isHidden)
            for (index, policy) in rulePolicies.enumerated() {
                wc.selectConditionalRuleForTesting(at: index)
                let evaluation = ConditionalConflictEvaluator.evaluate(policy: policy, source: src, existing: dst)
                let expectedBase = ConflictResolutionWindowController.localizedPreviewText(for: evaluation)
                #expect(wc.conditionalPreviewLabelForTesting.stringValue == expectedBase)

                wc.setApplyAllForTesting(true)
                let folderNote = GotooL10n.text(
                    "conflict.conditional.preview.applyAllFolderNote",
                    defaultValue: "Any remaining folder conflicts will be skipped."
                )
                #expect(wc.conditionalPreviewLabelForTesting.stringValue == "\(expectedBase) \(folderNote)")

                wc.setApplyAllForTesting(false)
                #expect(wc.conditionalPreviewLabelForTesting.stringValue == expectedBase)
            }
        }

        // Verify live preview + apply-to-all note has zero overlap from 100% to 200% text scale.
        let scaledWC = ConflictResolutionWindowController(
            sourceEntry: pairs[0].0,
            existingEntry: pairs[0].1,
            remainingCount: 4
        )
        defer { scaledWC.window?.close() }
        scaledWC.setApplyAllForTesting(true)
        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            scaledWC.applyTextScale()
            let previewFrame = scaledWC.conditionalPreviewLabelForTesting.frame
            #expect(!previewFrame.intersects(scaledWC.conditionalRulePopUpForTesting.frame))
            #expect(!previewFrame.intersects(scaledWC.applyConditionalButtonForTesting.frame))
            #expect(!previewFrame.intersects(scaledWC.applyAllCheckForTesting.frame))
            #expect(!previewFrame.intersects(scaledWC.replaceTrashHintLabelForTesting.frame))
            for card in scaledWC.conflictCardsForTesting {
                #expect(!previewFrame.intersects(card.frame))
            }
            for button in scaledWC.actionButtonsForTesting {
                #expect(!previewFrame.intersects(button.frame))
            }
        }
    }
}
