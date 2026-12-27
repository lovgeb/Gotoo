import Foundation
import Testing
@testable import GotooAI

@Suite("Custom AI Commands & Prompt History Tests")
struct CustomAICommandAndHistoryTests {

    @Test("Legacy AISettings JSON decodes cleanly with empty customAICommands and promptHistory")
    func legacyAISettingsDecodingDefaults() throws {
        let legacyJSON = """
            {
              "privacyMode": "strictLocal",
              "providerPreference": "auto",
              "ollamaBaseURL": "http://127.0.0.1:11434/v1",
              "ollamaModel": "qwen2.5:7b",
              "cloudBaseURL": "https://api.openai.com/v1",
              "cloudModel": "gpt-4o-mini",
              "indexedRoots": [],
              "showFolderBrief": true,
              "enableLiquidGlass": true,
              "backgroundIndexingEnabled": true,
              "customIgnorePatterns": [],
              "pathPermissionRules": []
            }
            """
        let decoded = try JSONDecoder().decode(AISettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.customAICommands.isEmpty)
        #expect(decoded.promptHistory.isEmpty)
        #expect(decoded.privacyMode == .strictLocal)
    }

    @Test("recordPromptHistory deduplicates case-insensitively, preserves pins, and enforces maxCount bound")
    func promptHistoryDeduplicationPinningAndBounds() {
        var settings = AISettings()
        let folder = URL(fileURLWithPath: "/tmp/Invoices", isDirectory: true)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        settings.recordPromptHistory("  Group invoices by vendor  ", targetFolder: folder, maxCount: 3, now: baseDate)
        #expect(settings.promptHistory.count == 1)
        #expect(settings.promptHistory[0].prompt == "Group invoices by vendor")
        #expect(settings.promptHistory[0].targetFolderName == "Invoices")
        #expect(settings.promptHistory[0].useCount == 1)

        // Pin the first entry
        let firstID = settings.promptHistory[0].id
        settings.togglePinPromptHistory(id: firstID)
        #expect(settings.promptHistory[0].isPinned == true)

        // Deduplicate with different casing: should update existing entry and preserve isPinned
        settings.recordPromptHistory("group invoices by vendor", targetFolder: folder, maxCount: 3, now: baseDate.addingTimeInterval(10))
        #expect(settings.promptHistory.count == 1)
        #expect(settings.promptHistory[0].id == firstID)
        #expect(settings.promptHistory[0].useCount == 2)
        #expect(settings.promptHistory[0].isPinned == true)

        // Add more prompts past maxCount = 3: pinned entry must survive, oldest unpinned must be evicted
        settings.recordPromptHistory("Second prompt", targetFolder: folder, maxCount: 3, now: baseDate.addingTimeInterval(20))
        settings.recordPromptHistory("Third prompt", targetFolder: folder, maxCount: 3, now: baseDate.addingTimeInterval(30))
        settings.recordPromptHistory("Fourth prompt", targetFolder: folder, maxCount: 3, now: baseDate.addingTimeInterval(40))

        #expect(settings.promptHistory.count == 3)
        let ordered = settings.orderedPromptHistory
        #expect(ordered[0].id == firstID)
        #expect(ordered[0].isPinned == true)
        #expect(ordered.map(\.prompt) == ["group invoices by vendor", "Fourth prompt", "Third prompt"])

        // Default bound is 50
        var bounded = AISettings()
        for idx in 0..<65 {
            bounded.recordPromptHistory("Prompt \(idx)", targetFolder: folder, now: baseDate.addingTimeInterval(TimeInterval(idx)))
        }
        #expect(bounded.promptHistory.count == AISettings.defaultMaxPromptHistoryCount)
        #expect(bounded.orderedPromptHistory.first?.prompt == "Prompt 64")
    }

    @Test("CustomAICommand CRUD helpers upsert, duplicate, and remove cleanly")
    func customAICommandCRUDHelpers() {
        var settings = AISettings()
        var cmd = CustomAICommand(
            title: "Group Invoices",
            promptTemplate: "Group invoices in $folder by vendor",
            iconName: "doc.text",
            preferredProvider: .localOpenAICompatible,
            preferredModel: "qwen2.5:14b"
        )
        settings.upsertCustomAICommand(cmd)
        #expect(settings.customAICommands.count == 1)

        cmd.title = "Group Invoices Updated"
        settings.upsertCustomAICommand(cmd)
        #expect(settings.customAICommands.count == 1)
        #expect(settings.customAICommands[0].title == "Group Invoices Updated")

        let copy = settings.duplicateCustomAICommand(id: cmd.id, titleSuffix: " Copy")
        #expect(copy != nil)
        #expect(settings.customAICommands.count == 2)
        #expect(settings.customAICommands[1].title == "Group Invoices Updated Copy")
        #expect(settings.customAICommands[1].id != cmd.id)

        settings.removeCustomAICommand(id: cmd.id)
        #expect(settings.customAICommands.count == 1)
        #expect(settings.customAICommands[0].id == copy?.id)
    }

    @Test("CustomAICommand.effectiveAISettings blocks cloud override under strictLocal and applies when allowed")
    func customAICommandPrivacySafeOverrides() {
        let folder = URL(fileURLWithPath: "/tmp/GotooPrivacyTest", isDirectory: true)
        let cloudCmd = CustomAICommand(
            title: "Cloud Sort",
            promptTemplate: "Organize $folder",
            preferredProvider: .cloudBYOK,
            preferredModel: "gpt-4.1-mini"
        )

        // 1. Under strictLocal with no allowCloud rule, cloud override must be ignored
        var strictSettings = AISettings()
        strictSettings.privacyMode = .strictLocal
        strictSettings.providerPreference = .auto
        strictSettings.cloudModel = "gpt-4o-mini"
        strictSettings.ollamaModel = "qwen2.5:7b"

        let resolvedStrict = cloudCmd.effectiveAISettings(base: strictSettings, targetURLs: [folder])
        #expect(resolvedStrict.providerPreference != .cloudBYOK)
        #expect(resolvedStrict.cloudModel == "gpt-4o-mini")

        // 2. Under hybridOptIn (cloud allowed for non-sensitive folder), cloud override applies
        var hybridSettings = AISettings()
        hybridSettings.privacyMode = .hybridOptIn
        hybridSettings.providerPreference = .auto
        hybridSettings.cloudModel = "gpt-4o-mini"

        let resolvedHybrid = cloudCmd.effectiveAISettings(base: hybridSettings, targetURLs: [folder])
        #expect(resolvedHybrid.providerPreference == .cloudBYOK)
        #expect(resolvedHybrid.cloudModel == "gpt-4.1-mini")

        // 3. Even under hybridOptIn, an explicit localOnly path rule must block cloud override
        hybridSettings.setPathPermission(.localOnly, forPath: folder.path)
        let resolvedLockedFolder = cloudCmd.effectiveAISettings(base: hybridSettings, targetURLs: [folder])
        #expect(resolvedLockedFolder.providerPreference != .cloudBYOK)
        #expect(resolvedLockedFolder.cloudModel == "gpt-4o-mini")
    }
}
