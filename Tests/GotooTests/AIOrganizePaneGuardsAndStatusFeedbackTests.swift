import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("AI Organize Pane Guards & Empty-Plan Status Feedback", .serialized)
struct AIOrganizePaneGuardsAndStatusTests {

    private enum UnsupportedPaneCase: CaseIterable {
        case searching
        case remoteServer
        case cloudDrive
        case nonLocalURL

        var expectedReasonSubstring: String {
            switch self {
            case .searching:
                return "search results"
            case .remoteServer:
                return "remote servers"
            case .cloudDrive:
                return "cloud drives"
            case .nonLocalURL:
                return "local folders"
            }
        }

        func configure(_ pane: inout PaneState) {
            pane.isSearching = false
            pane.activeServerID = nil
            pane.activeCloudAccountID = nil
            switch self {
            case .searching:
                pane.isSearching = true
            case .remoteServer:
                pane.activeServerID = UUID()
                pane.currentURL = URL(string: "gotoo-remote://server/path")!
            case .cloudDrive:
                pane.activeCloudAccountID = UUID()
                pane.currentURL = URL(string: "gotoo-cloud://drive/folder")!
            case .nonLocalURL:
                pane.currentURL = URL(string: "https://example.com/files")!
            }
        }
    }

    private func makeTempDir(prefix: String = "gotoo-ai-guard-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTempFile(in directory: URL, name: String) throws -> URL {
        let fileURL = directory.appendingPathComponent(name)
        try Data("sample".utf8).write(to: fileURL)
        return fileURL
    }

    @MainActor
    @Test("promptAIOrganizeActiveFolder blocks all four unsupported pane states with .info status and no side effects")
    func promptAIOrganizeBlocksAllUnsupportedPaneStates() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let previousAI = state.settings.ai
        let previousStatus = state.statusMessage
        defer {
            state.updateSettings { $0.ai = previousAI }
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer { controller.window?.close() }
        let tab = state.addTab(url: dir)
        defer { state.closeTab(id: tab.id, force: true) }

        for paneCase in UnsupportedPaneCase.allCases {
            state.updateSettings { $0.ai.promptHistory = [] }
            state.setStatus("", severity: .success, announce: false)
            let paneID = try #require(state.activePane?.id)
            state.updatePane(id: paneID) { pane in
                pane.currentURL = dir
                paneCase.configure(&pane)
            }

            controller.promptAIOrganizeActiveFolder()

            #expect(state.statusSeverity == .info)
            #expect(state.statusAction == nil)
            #expect(state.statusMessage.localizedCaseInsensitiveContains(paneCase.expectedReasonSubstring))
            #expect(state.settings.ai.promptHistory.isEmpty)
            #expect(controller.isAIIntentRunning == false)
            #expect(controller.isToolbarAIActivityActiveForTesting == false)
            #expect(controller.paletteForTesting.isVisible == false)
        }
    }

    @MainActor
    @Test("runAIIntent blocks all four unsupported pane states before recording history, starting spinner, or planning")
    func runAIIntentBlocksAllUnsupportedPaneStates() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let previousAI = state.settings.ai
        let previousStatus = state.statusMessage
        defer {
            state.updateSettings { $0.ai = previousAI }
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer { controller.window?.close() }
        let tab = state.addTab(url: dir)
        defer { state.closeTab(id: tab.id, force: true) }

        var plannerCalled = false
        controller.aiIntentPlannerOverrideForTesting = { intent, _, _ in
            plannerCalled = true
            return AIActionPlan(
                origin: .intentOmnibar,
                title: intent,
                summary: "Unexpected plan",
                providerName: "Test",
                operations: []
            )
        }

        for paneCase in UnsupportedPaneCase.allCases {
            plannerCalled = false
            state.updateSettings { $0.ai.promptHistory = [] }
            state.setStatus("", severity: .success, announce: false)
            let paneID = try #require(state.activePane?.id)
            state.updatePane(id: paneID) { pane in
                pane.currentURL = dir
                paneCase.configure(&pane)
            }

            controller.runAIIntent("Organize invoices by month")

            #expect(state.statusSeverity == .info)
            #expect(state.statusAction == nil)
            #expect(state.statusMessage.localizedCaseInsensitiveContains(paneCase.expectedReasonSubstring))
            #expect(state.settings.ai.promptHistory.isEmpty)
            #expect(controller.isAIIntentRunning == false)
            #expect(controller.isToolbarAIActivityActiveForTesting == false)
            #expect(plannerCalled == false)
        }
    }

    @MainActor
    @Test("presentGhostDiff prioritizes fallbackReason with .error severity and AI settings StatusAction")
    func presentGhostDiffEmptyPlanReportsFallbackReasonWithAISettingsAction() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer {
            controller.currentPreferencesWindow?.close()
            controller.window?.close()
        }

        let fallbackMessage = "Ollama is not running; unable to reach local model."
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Organize",
            summary: "Fallback summary should be lower priority",
            providerName: "Gotoo Local",
            operations: [],
            fallbackReason: fallbackMessage,
            privacySkippedCount: 2
        )

        controller.presentGhostDiff(for: plan)

        #expect(controller.activeGhostDiffWindowForTesting == nil)
        #expect(state.statusSeverity == .error)
        #expect(state.statusMessage == fallbackMessage)
        let action = try #require(state.statusAction)
        #expect(action.title == GotooL10n.text("welcome.ai.openPrefsButton", defaultValue: "Open AI Settings…"))

        action.handler()
        let prefsWindow = try #require(controller.currentPreferencesWindow)
        #expect(prefsWindow.selectedPageID == .ai)
    }

    @MainActor
    @Test("presentGhostDiff reports skipped sensitive item count at .info severity when privacySkippedCount > 0")
    func presentGhostDiffEmptyPlanReportsPrivacySkippedCount() {
        _ = NSApplication.shared
        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer { controller.window?.close() }
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Organize",
            summary: "Lower priority summary",
            providerName: "Gotoo Local",
            operations: [],
            fallbackReason: nil,
            privacySkippedCount: 3
        )

        controller.presentGhostDiff(for: plan)

        #expect(controller.activeGhostDiffWindowForTesting == nil)
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(state.statusMessage.contains("3"))
        #expect(state.statusMessage.localizedCaseInsensitiveContains("sensitive"))
    }

    @MainActor
    @Test("presentGhostDiff reports validated.summary at .info severity when no fallbackReason or privacy skips")
    func presentGhostDiffEmptyPlanReportsSummary() {
        _ = NSApplication.shared
        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer { controller.window?.close() }
        let summaryText = "All files are already grouped by project."
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Organize",
            summary: summaryText,
            providerName: "Gotoo Local",
            operations: [],
            fallbackReason: nil,
            privacySkippedCount: 0
        )

        controller.presentGhostDiff(for: plan)

        #expect(controller.activeGhostDiffWindowForTesting == nil)
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(state.statusMessage == summaryText)
    }

    @MainActor
    @Test("presentGhostDiff falls back to neutral no-changes message without mentioning sensitive paths")
    func presentGhostDiffEmptyPlanFallsBackToNeutralMessage() {
        _ = NSApplication.shared
        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer { controller.window?.close() }
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Organize",
            summary: "   ",
            providerName: "Gotoo Local",
            operations: [],
            fallbackReason: nil,
            privacySkippedCount: 0
        )

        controller.presentGhostDiff(for: plan)

        #expect(controller.activeGhostDiffWindowForTesting == nil)
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(!state.statusMessage.isEmpty)
        #expect(!state.statusMessage.localizedCaseInsensitiveContains("sensitive"))
        #expect(!state.statusMessage.localizedCaseInsensitiveContains("privacy"))
        #expect(!state.statusMessage.contains("敏感"))
    }

    @MainActor
    @Test("presentNextQueuedGhostDiff reports empty-plan attribution across all branches when no later queued plan opens")
    func presentNextQueuedGhostDiffReportsEmptyPlanAttribution() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-queued-ghost-diff")
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer {
            controller.currentPreferencesWindow?.close()
            controller.activeGhostDiffWindowForTesting?.close()
            controller.window?.close()
        }

        func runQueuedEmptyScenario(
            fallbackReason: String?,
            privacySkippedCount: Int,
            summary: String
        ) throws {
            let activeSrc = try makeTempFile(in: dir, name: "active-\(UUID().uuidString).txt")
            let activeDst = dir.appendingPathComponent("active-renamed-\(UUID().uuidString).txt")
            let queuedSrc = try makeTempFile(in: dir, name: "queued-\(UUID().uuidString).txt")
            let queuedDst = dir.appendingPathComponent("queued-renamed-\(UUID().uuidString).txt")

            let activePlan = AIActionPlan(
                origin: .intentOmnibar,
                title: "Active",
                summary: "Active plan",
                operations: [
                    AIFileOperation(
                        kind: .rename,
                        sourceURL: activeSrc,
                        destinationURL: activeDst,
                        rationale: "Rename active file"
                    )
                ]
            )
            let queuedPlan = AIActionPlan(
                origin: .intentOmnibar,
                title: "Queued",
                summary: summary,
                operations: [
                    AIFileOperation(
                        kind: .rename,
                        sourceURL: queuedSrc,
                        destinationURL: queuedDst,
                        rationale: "Rename queued file"
                    )
                ],
                fallbackReason: fallbackReason,
                privacySkippedCount: privacySkippedCount
            )

            controller.presentGhostDiff(for: activePlan)
            #expect(controller.activeGhostDiffWindowForTesting != nil)

            controller.presentGhostDiff(for: queuedPlan)

            // Remove queued source file so re-validation in presentNextQueuedGhostDiff() yields an empty plan.
            try FileManager.default.removeItem(at: queuedSrc)

            controller.activeGhostDiffWindowForTesting?.close()
            #expect(controller.activeGhostDiffWindowForTesting == nil)
        }

        // 1. fallbackReason -> .error + AI settings action
        let fallbackReason = "Cloud API key is missing."
        try runQueuedEmptyScenario(
            fallbackReason: fallbackReason,
            privacySkippedCount: 1,
            summary: "Ignored summary"
        )
        #expect(state.statusSeverity == .error)
        #expect(state.statusMessage == fallbackReason)
        let action = try #require(state.statusAction)
        action.handler()
        #expect(controller.currentPreferencesWindow?.selectedPageID == .ai)
        controller.currentPreferencesWindow?.close()

        // 2. privacySkippedCount > 0 -> .info reporting skipped count
        try runQueuedEmptyScenario(
            fallbackReason: nil,
            privacySkippedCount: 2,
            summary: "Ignored summary"
        )
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(state.statusMessage.contains("2"))
        #expect(state.statusMessage.localizedCaseInsensitiveContains("sensitive"))

        // 3. non-empty summary -> .info with summary
        let summaryText = "Nothing left to move in folder."
        try runQueuedEmptyScenario(
            fallbackReason: nil,
            privacySkippedCount: 0,
            summary: summaryText
        )
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(state.statusMessage == summaryText)

        // 4. empty summary -> neutral no-changes message without mentioning sensitive paths
        try runQueuedEmptyScenario(
            fallbackReason: nil,
            privacySkippedCount: 0,
            summary: ""
        )
        #expect(state.statusSeverity == .info)
        #expect(state.statusAction == nil)
        #expect(!state.statusMessage.isEmpty)
        #expect(!state.statusMessage.localizedCaseInsensitiveContains("sensitive"))
        #expect(!state.statusMessage.localizedCaseInsensitiveContains("privacy"))
        #expect(!state.statusMessage.contains("敏感"))
    }

    @MainActor
    @Test("presentNextQueuedGhostDiff skips an empty queued plan silently when a later queued plan opens")
    func presentNextQueuedGhostDiffOpensLaterValidPlanWithoutEmptyError() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-queued-ghost-diff-next")
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let previousStatus = state.statusMessage
        defer {
            state.setStatus(previousStatus, severity: .info, announce: false)
        }

        let controller = MainWindowController()
        controller.disableLiveQuickLookView = true
        defer {
            controller.activeGhostDiffWindowForTesting?.close()
            controller.window?.close()
        }

        let activeSrc = try makeTempFile(in: dir, name: "active.txt")
        let emptyQueuedSrc = try makeTempFile(in: dir, name: "empty-queued.txt")
        let validQueuedSrc = try makeTempFile(in: dir, name: "valid-queued.txt")

        let activePlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Active",
            summary: "Active",
            operations: [
                AIFileOperation(
                    kind: .rename,
                    sourceURL: activeSrc,
                    destinationURL: dir.appendingPathComponent("active-renamed.txt"),
                    rationale: "Rename active"
                )
            ]
        )
        let staleQueuedPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Stale",
            summary: "Stale summary",
            operations: [
                AIFileOperation(
                    kind: .rename,
                    sourceURL: emptyQueuedSrc,
                    destinationURL: dir.appendingPathComponent("empty-renamed.txt"),
                    rationale: "Rename stale"
                )
            ],
            fallbackReason: "Provider temporarily unavailable"
        )
        let validQueuedPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Valid Next",
            summary: "Valid next plan",
            operations: [
                AIFileOperation(
                    kind: .rename,
                    sourceURL: validQueuedSrc,
                    destinationURL: dir.appendingPathComponent("valid-renamed.txt"),
                    rationale: "Rename valid"
                )
            ]
        )

        controller.presentGhostDiff(for: activePlan)
        controller.presentGhostDiff(for: staleQueuedPlan)
        controller.presentGhostDiff(for: validQueuedPlan)

        try FileManager.default.removeItem(at: emptyQueuedSrc)
        state.setStatus("Baseline status", severity: .info, announce: false)

        controller.activeGhostDiffWindowForTesting?.close()

        #expect(controller.activeGhostDiffWindowForTesting != nil)
        #expect(state.statusSeverity == .info)
        #expect(state.statusMessage == "Baseline status")
        #expect(state.statusAction == nil)
    }
}
