import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("BatchRename Validation, AI Lifecycle & Preset Persistence")
struct BatchRenameValidationAndLifecycleTests {

    private struct RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority))
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-batch-rename-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeEntries(in dir: URL, names: [String] = ["IMG_001.JPG", "IMG_002.JPG"]) throws -> [FileEntry] {
        try names.map { name in
            let url = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return FileService.makeEntry(for: url)
        }
    }

    // MARK: - Regex Validation Helper

    @Test("RenamePresetStore.validateRegex returns compilation error for malformed patterns and nil for valid patterns")
    func validateRegexReturnsErrorForMalformedPatterns() {
        #expect(RenamePresetStore.validateRegex(pattern: "") == nil)
        #expect(RenamePresetStore.validateRegex(pattern: #"^IMG_(\d+)$"#) == nil)
        #expect(RenamePresetStore.validateRegex(pattern: #"[A-Z]+_[0-9]{3}"#) == nil)

        let unclosedGroupError = RenamePresetStore.validateRegex(pattern: "(")
        #expect(unclosedGroupError != nil)
        #expect(unclosedGroupError?.isEmpty == false)

        let unclosedClassError = RenamePresetStore.validateRegex(pattern: "[a-z")
        #expect(unclosedClassError != nil)
        #expect(unclosedClassError?.isEmpty == false)

        let danglingQuantifierError = RenamePresetStore.validateRegex(pattern: "*invalid")
        #expect(danglingQuantifierError != nil)
        #expect(danglingQuantifierError?.isEmpty == false)
    }

    // MARK: - Inline Regex & Numeric Validation in BatchRenameWindowController

    @MainActor
    @Test("Malformed regex shows danger status, announces high priority, disables Apply, and recovers when fixed or step disabled")
    func malformedRegexValidationAndRecovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let wc = BatchRenameWindowController(entries: entries)
        wc.announcementService = service
        defer { wc.close() }

        // Literal "(" without regex enabled is valid and does not trigger regex error.
        wc.findFieldForTesting.stringValue = "("
        wc.regexCheckForTesting.isChecked = false
        wc.applyRuleFromControlsForTesting()
        #expect(wc.summaryLabelForTesting.textColor != AppState.shared.resolvedTheme.danger)

        // Enabling regex triggers inline danger error, high-priority announcement, and disables Apply.
        poster.posted.removeAll()
        wc.regexCheckForTesting.isChecked = true
        wc.applyRuleFromControlsForTesting()

        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)
        #expect(wc.summaryLabelForTesting.stringValue.contains("Invalid regular expression"))
        #expect(poster.posted.contains { $0.priority == .high && $0.message.contains("Invalid regular expression") })

        // Unfocused text fields must preserve hairline border in default contrast mode.
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(wc.findFieldForTesting.layer?.borderWidth != DesignTokens.strokeRegular)
        }

        // Disabling the invalid step clears the blocking validation error.
        wc.toggleStepForTesting(at: 0)
        #expect(wc.summaryLabelForTesting.textColor != AppState.shared.resolvedTheme.danger)

        // Re-enabling restores the error; fixing the regex clears it and enables Apply.
        wc.toggleStepForTesting(at: 0)
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.findFieldForTesting.stringValue = #"^IMG_"#
        wc.applyRuleFromControlsForTesting()
        #expect(wc.summaryLabelForTesting.textColor != AppState.shared.resolvedTheme.danger)
        #expect(wc.applyButtonForTesting.isEnabled)
    }

    @MainActor
    @Test("Numeric fields reject non-numeric and out-of-bounds input with danger status and disabled Apply button")
    func numericFieldValidationRejectsInvalidAndOutOfBoundsValues() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let wc = BatchRenameWindowController(entries: entries)
        wc.announcementService = service
        defer { wc.close() }

        // Range mode: non-numeric and negative values in rangeStartField and rangeLengthField.
        wc.selectModeForTesting(.range)
        #expect(wc.applyButtonForTesting.isEnabled)

        poster.posted.removeAll()
        wc.rangeStartFieldForTesting.stringValue = "abc"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)
        #expect(poster.posted.contains { $0.priority == .high })

        wc.rangeStartFieldForTesting.stringValue = "-1"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.rangeStartFieldForTesting.stringValue = "0"
        wc.rangeLengthFieldForTesting.stringValue = "abc"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.rangeLengthFieldForTesting.stringValue = "-2"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.rangeLengthFieldForTesting.stringValue = "3"
        wc.applyRuleFromControlsForTesting()
        #expect(wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor != AppState.shared.resolvedTheme.danger)

        // Sequence mode: startField, stepField, and digitsField validation.
        wc.selectModeForTesting(.sequence)
        #expect(wc.applyButtonForTesting.isEnabled)

        wc.startFieldForTesting.stringValue = "abc"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.startFieldForTesting.stringValue = "1"
        wc.stepFieldForTesting.stringValue = "0"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.stepFieldForTesting.stringValue = "abc"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.stepFieldForTesting.stringValue = "1"
        wc.digitsFieldForTesting.stringValue = "0"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.digitsFieldForTesting.stringValue = "99"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.digitsFieldForTesting.stringValue = "abc"
        wc.applyRuleFromControlsForTesting()
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor == AppState.shared.resolvedTheme.danger)

        wc.digitsFieldForTesting.stringValue = "3"
        wc.applyRuleFromControlsForTesting()
        #expect(wc.applyButtonForTesting.isEnabled)
        #expect(wc.summaryLabelForTesting.textColor != AppState.shared.resolvedTheme.danger)
    }

    // MARK: - AI Semantic Analysis Lifecycle & Stale-Result Guard

    @MainActor
    private final class AIAnalysisTestBridge {
        private var started = false
        private var startedWaiter: CheckedContinuation<Void, Never>?
        private var resultContinuation: CheckedContinuation<AIRenameResult, Never>?

        func handleAnalysis(_ urls: [URL], _ pattern: String) async -> AIRenameResult {
            started = true
            startedWaiter?.resume()
            startedWaiter = nil
            return await withCheckedContinuation { continuation in
                resultContinuation = continuation
            }
        }

        func waitUntilStarted() async {
            if started { return }
            await withCheckedContinuation { continuation in
                startedWaiter = continuation
            }
        }

        func resume(with result: AIRenameResult) {
            resultContinuation?.resume(returning: result)
            resultContinuation = nil
        }
    }

    @MainActor
    @Test("AI analysis tracks task, animates spinner, disables Apply, and applies suggestions on clean completion")
    func aiAnalysisTracksTaskSpinnerAndAppliesResult() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir, names: ["receipt.pdf"])

        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }
        wc.selectModeForTesting(.aiSemantic)

        let bridge = AIAnalysisTestBridge()
        wc.aiSemanticAnalysisHandlerForTesting = { urls, pattern in
            await bridge.handleAnalysis(urls, pattern)
        }

        let initialGeneration = wc.aiAnalysisGenerationForTesting
        wc.triggerAIAnalysisForTesting()

        #expect(wc.isAnalyzingAIForTesting)
        #expect(wc.hasActiveAIAnalysisTaskForTesting)
        #expect(wc.aiAnalysisGenerationForTesting == initialGeneration &+ 1)
        #expect(!wc.progressSpinnerForTesting.isHidden)
        #expect(!wc.applyButtonForTesting.isEnabled)
        #expect(!wc.aiAnalyzeButtonForTesting.isEnabled)

        await bridge.waitUntilStarted()

        let expectedSuggestion = AIRenameSuggestion(
            sourceURL: entries[0].url,
            suggestedName: "2026-01-01_invoice_receipt.pdf",
            rationale: "Semantic match"
        )
        bridge.resume(with: AIRenameResult(suggestions: [expectedSuggestion]))

        await wc.waitForAIAnalysisForTesting()

        #expect(!wc.isAnalyzingAIForTesting)
        #expect(!wc.hasActiveAIAnalysisTaskForTesting)
        #expect(wc.progressSpinnerForTesting.isHidden)
        #expect(wc.aiAnalyzeButtonForTesting.isEnabled)
        #expect(wc.applyButtonForTesting.isEnabled)
        #expect(wc.aiSuggestedByPathForTesting[entries[0].url.standardizedFileURL.path] == "2026-01-01_invoice_receipt.pdf")
    }

    @MainActor
    @Test("Editing templateField, loading preset, or closing cancels in-flight AI analysis and ignores stale suggestions")
    func aiAnalysisCancelsAndIgnoresStaleSuggestionsOnTemplateEditPresetLoadAndClose() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir, names: ["scan.pdf"])

        // 1. Cancel on templateField edit.
        do {
            let wc = BatchRenameWindowController(entries: entries)
            defer { wc.close() }
            wc.selectModeForTesting(.aiSemantic)

            let bridge = AIAnalysisTestBridge()
            wc.aiSemanticAnalysisHandlerForTesting = { urls, pattern in
                await bridge.handleAnalysis(urls, pattern)
            }

            wc.triggerAIAnalysisForTesting()
            let runningGeneration = wc.aiAnalysisGenerationForTesting
            await bridge.waitUntilStarted()

            wc.templateFieldForTesting.stringValue = "{YYYY}_{topic}"
            wc.applyRuleFromControlsForTesting()

            #expect(!wc.isAnalyzingAIForTesting)
            #expect(!wc.hasActiveAIAnalysisTaskForTesting)
            #expect(wc.progressSpinnerForTesting.isHidden)
            #expect(wc.aiAnalysisGenerationForTesting > runningGeneration)

            let staleSuggestion = AIRenameSuggestion(
                sourceURL: entries[0].url,
                suggestedName: "stale_from_cancelled_task.pdf",
                rationale: "Stale"
            )
            bridge.resume(with: AIRenameResult(suggestions: [staleSuggestion]))
            await Task.yield()
            await Task.yield()

            #expect(wc.aiSuggestedByPathForTesting.isEmpty)
        }

        // 2. Cancel on preset load.
        do {
            let presetURL = dir.appendingPathComponent("ai-cancel-presets.json")
            var presetRule = BatchRenameRule()
            presetRule.mode = .caseChange
            presetRule.caseStyle = .upper
            #expect(RenamePresetStore.save(name: "Upper", steps: [BatchRenameStep(isEnabled: true, rule: presetRule)], to: presetURL))

            let wc = BatchRenameWindowController(entries: entries)
            defer { wc.close() }
            wc.setPresetStoreURLForTesting(presetURL)
            wc.selectModeForTesting(.aiSemantic)

            let bridge = AIAnalysisTestBridge()
            wc.aiSemanticAnalysisHandlerForTesting = { urls, pattern in
                await bridge.handleAnalysis(urls, pattern)
            }

            wc.triggerAIAnalysisForTesting()
            let runningGeneration = wc.aiAnalysisGenerationForTesting
            await bridge.waitUntilStarted()

            wc.triggerLoadPresetForTesting(at: 0)
            #expect(!wc.isAnalyzingAIForTesting)
            #expect(wc.progressSpinnerForTesting.isHidden)
            #expect(wc.aiAnalysisGenerationForTesting > runningGeneration)

            bridge.resume(
                with: AIRenameResult(suggestions: [
                    AIRenameSuggestion(sourceURL: entries[0].url, suggestedName: "stale_after_preset.pdf", rationale: "Stale")
                ])
            )
            await Task.yield()
            await Task.yield()

            #expect(wc.aiSuggestedByPathForTesting.isEmpty)
        }

        // 3. Cancel on windowWillClose / cancel.
        do {
            let wc = BatchRenameWindowController(entries: entries)
            wc.selectModeForTesting(.aiSemantic)

            let bridge = AIAnalysisTestBridge()
            wc.aiSemanticAnalysisHandlerForTesting = { urls, pattern in
                await bridge.handleAnalysis(urls, pattern)
            }

            wc.triggerAIAnalysisForTesting()
            let runningGeneration = wc.aiAnalysisGenerationForTesting
            await bridge.waitUntilStarted()

            wc.triggerCancelForTesting()
            #expect(!wc.isAnalyzingAIForTesting)
            #expect(!wc.hasActiveAIAnalysisTaskForTesting)
            #expect(wc.progressSpinnerForTesting.isHidden)
            #expect(wc.aiAnalysisGenerationForTesting > runningGeneration)

            bridge.resume(
                with: AIRenameResult(suggestions: [
                    AIRenameSuggestion(sourceURL: entries[0].url, suggestedName: "stale_after_close.pdf", rationale: "Stale")
                ])
            )
            await Task.yield()
            await Task.yield()

            #expect(wc.aiSuggestedByPathForTesting.isEmpty)
        }
    }

    // MARK: - Preset Step Persistence & Backward Compatibility

    @MainActor
    @Test("Presets persist BatchRenameStep.isEnabled states on save/reload and decode legacy JSON with all steps enabled")
    func presetRoundTripPreservesStepEnabledStatesAndLegacyJSON() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Legacy preset JSON without `steps` decodes cleanly with all steps enabled by default.
        let legacyMultiRuleJSON = """
            [
                {
                    "name": "Legacy Multi",
                    "rule": { "mode": "addReplace", "findText": "A", "replaceText": "B" },
                    "rules": [
                        { "mode": "addReplace", "findText": "A", "replaceText": "B" },
                        { "mode": "caseChange", "caseStyle": "lower" }
                    ]
                }
            ]
            """
        let decodedLegacy = try JSONDecoder().decode([RenamePresetStore.Preset].self, from: Data(legacyMultiRuleJSON.utf8))
        let legacy = try #require(decodedLegacy.first)
        #expect(legacy.steps == nil)
        #expect(legacy.resolvedSteps.count == 2)
        #expect(legacy.resolvedSteps.allSatisfy { $0.isEnabled })

        // Save via BatchRenameWindowController with a disabled step and reload to verify exact isEnabled preservation.
        let entries = try makeEntries(in: dir)
        let presetURL = dir.appendingPathComponent("step-presets.json")
        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }
        wc.setPresetStoreURLForTesting(presetURL)

        var step2 = BatchRenameRule()
        step2.mode = .caseChange
        step2.caseStyle = .upper
        wc.addStepForTesting(step2)

        var step3 = BatchRenameRule()
        step3.mode = .sequence
        step3.sequenceDigits = 3
        wc.addStepForTesting(step3)

        // Disable middle step (index 1).
        wc.toggleStepForTesting(at: 1)
        #expect(wc.currentStepsForTesting.map(\.isEnabled) == [true, false, true])

        WindowSheetCoordinator.promptTextHandlerForTesting = { _, _, _, _, _, _ in
            "Pipeline With Disabled Step"
        }
        defer { WindowSheetCoordinator.promptTextHandlerForTesting = nil }

        await wc.triggerSavePresetForTesting()

        let reloadedFromDisk = RenamePresetStore.loadAll(from: presetURL)
        let saved = try #require(reloadedFromDisk.first(where: { $0.name == "Pipeline With Disabled Step" }))
        #expect(saved.steps?.map(\.isEnabled) == [true, false, true])
        #expect(saved.rules.count == 3)

        // Mutate current steps in controller, then load the saved preset and verify isEnabled is restored.
        wc.toggleStepForTesting(at: 1)
        #expect(wc.currentStepsForTesting.map(\.isEnabled) == [true, true, true])

        let presetIdx = try #require(wc.presetsForTesting.firstIndex(where: { $0.name == "Pipeline With Disabled Step" }))
        wc.triggerLoadPresetForTesting(at: presetIdx)
        #expect(wc.currentStepsForTesting.count == 3)
        #expect(wc.currentStepsForTesting.map(\.isEnabled) == [true, false, true])
    }

    // MARK: - Destructive Confirmation Guard on deletePreset()

    @MainActor
    @Test("deletePreset requires destructive confirmation, keeps preset on cancel, and deletes with status announcement on confirm")
    func deletePresetConfirmationGuard() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)
        let presetURL = dir.appendingPathComponent("delete-confirm-presets.json")

        #expect(RenamePresetStore.save(name: "Temp Preset", steps: [BatchRenameStep()], to: presetURL))

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let wc = BatchRenameWindowController(entries: entries)
        wc.announcementService = service
        defer { wc.close() }
        wc.setPresetStoreURLForTesting(presetURL)
        #expect(wc.presetsForTesting.count == 1)

        // 1. Cancel confirmation -> preset is preserved.
        var capturedIsDestructive: Bool?
        var capturedMessage: String?
        WindowSheetCoordinator.confirmHandlerForTesting = { _, message, _, _, _, isDestructive in
            capturedIsDestructive = isDestructive
            capturedMessage = message
            return false
        }
        defer { WindowSheetCoordinator.confirmHandlerForTesting = nil }

        await wc.triggerDeletePresetForTesting()
        #expect(capturedIsDestructive == true)
        #expect(capturedMessage?.contains("Temp Preset") == true)
        #expect(wc.presetsForTesting.count == 1)
        #expect(RenamePresetStore.loadAll(from: presetURL).count == 1)

        // 2. Confirm deletion -> preset is deleted and announced in summaryLabel.
        poster.posted.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, isDestructive in
            capturedIsDestructive = isDestructive
            return true
        }

        await wc.triggerDeletePresetForTesting()
        #expect(capturedIsDestructive == true)
        #expect(wc.presetsForTesting.isEmpty)
        #expect(RenamePresetStore.loadAll(from: presetURL).isEmpty)
        #expect(wc.summaryLabelForTesting.stringValue.contains("Temp Preset"))
        #expect(poster.posted.contains { $0.priority == .medium && $0.message.contains("Temp Preset") })
    }
}
