import Foundation
import Testing
@testable import GotooAI

@Suite("GotooAI Localization & Enum Backward Compatibility")
struct GotooAIL10nEnumCompatibilityTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ai-l10n-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func verifyEnumCompatibility<E: LegacyRawValueDecodable & CaseIterable & Equatable>(
        _ type: E.Type,
        localizedTitle: (E) -> String
    ) throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for value in E.allCases {
            let isASCII = value.rawValue.unicodeScalars.allSatisfy(\.isASCII)
            #expect(isASCII)
            #expect(!localizedTitle(value).isEmpty)

            let encoded = try encoder.encode(value)
            let rawJSON = try #require(String(data: encoded, encoding: .utf8))
            #expect(rawJSON == "\"\(value.rawValue)\"")

            let decodedCanonical = try decoder.decode(E.self, from: encoded)
            #expect(decodedCanonical == value)
            #expect(E(persistedValue: value.rawValue) == value)
        }

        #expect(!E.legacyRawValues.isEmpty)
        for (legacy, expected) in E.legacyRawValues {
            let legacyJSON = Data("\"\(legacy)\"".utf8)
            let decodedLegacy = try decoder.decode(E.self, from: legacyJSON)
            #expect(decodedLegacy == expected)
            #expect(E(persistedValue: legacy) == expected)
        }

        let invalidJSON = Data("\"__invalid_enum_value__\"".utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(E.self, from: invalidJSON)
        }
    }

    @Test("All 4 GotooAI persisted Codable enums decode legacy Chinese and canonical ASCII raw values")
    func allGotooAIEnumsBackwardCompatible() throws {
        try verifyEnumCompatibility(AIPrivacyMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(AIProviderPreference.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(RuleExecutionMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(AIPathPermission.self, localizedTitle: \.localizedTitle)
    }

    @Test("AISettings decodes legacy Chinese privacyMode and providerPreference payloads")
    func aiSettingsDecodesLegacyJSON() throws {
        let legacyJSON = """
            {
                "privacyMode": "允许已授权云端 (BYOK)",
                "providerPreference": "本地 Ollama / MLX",
                "cloudEndpoint": "https://api.example.com/v1"
            }
            """
        let decoded = try JSONDecoder().decode(AISettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.privacyMode == .hybridOptIn)
        #expect(decoded.providerPreference == .localOpenAICompatible)
        #expect(decoded.pathPermissionRules.isEmpty)

        let reencoded = try JSONEncoder().encode(decoded)
        let reencodedString = try #require(String(data: reencoded, encoding: .utf8))
        #expect(reencodedString.contains("\"hybridOptIn\""))
        #expect(reencodedString.contains("\"localOpenAICompatible\""))

        let rulesJSON = """
            {
                "privacyMode": "strictLocal",
                "pathPermissionRules": [
                    {"id": "11111111-1111-1111-1111-111111111111", "path": "/tmp/local-work", "permission": "仅限本地 AI"},
                    {"id": "22222222-2222-2222-2222-222222222222", "path": "/tmp/cloud-work", "permission": "允许云端 AI"}
                ]
            }
            """
        let decodedRules = try JSONDecoder().decode(AISettings.self, from: Data(rulesJSON.utf8))
        #expect(decodedRules.pathPermissionRules.count == 2)
        #expect(decodedRules.pathPermissionRules[0].permission == .localOnly)
        #expect(decodedRules.pathPermissionRules[1].permission == .allowCloud)

        let reencodedRules = try JSONEncoder().encode(decodedRules)
        let reencodedRulesString = try #require(String(data: reencodedRules, encoding: .utf8))
        #expect(reencodedRulesString.contains("\"localOnly\""))
        #expect(reencodedRulesString.contains("\"allowCloud\""))
    }

    @Test("AutoInboxEngine reads legacy Chinese execution_mode rows from SQLite")
    func autoInboxEngineReadsLegacyExecutionMode() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let now = Date().timeIntervalSince1970

        try db.execute(
            """
            INSERT INTO watch_rules
            (rule_id, name, natural_prompt, watch_dir, compiled_ast, execution_mode, enabled, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(UUID().uuidString),
                .text("Legacy Auto Rule"),
                .text("Move PDFs"),
                .text(dir.path),
                .text("{}"),
                .text("自动执行并记录日志"),
                .int(1),
                .double(now),
            ]
        )
        try db.execute(
            """
            INSERT INTO watch_rules
            (rule_id, name, natural_prompt, watch_dir, compiled_ast, execution_mode, enabled, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(UUID().uuidString),
                .text("Legacy Review Rule"),
                .text("Review PNGs"),
                .text(dir.path),
                .text("{}"),
                .text("进入审批收件箱"),
                .int(1),
                .double(now - 10),
            ]
        )

        let rules = try engine.listRules()
        #expect(rules.count == 2)
        #expect(rules.first { $0.name == "Legacy Auto Rule" }?.executionMode == .autoWithJournal)
        #expect(rules.first { $0.name == "Legacy Review Rule" }?.executionMode == .reviewFirst)
    }

    @Test("GotooAIL10n resolves English and Simplified Chinese String Catalog translations")
    func gotooAIL10nResolvesBothLocales() {
        let enValue = GotooAIL10n.text("enum.aiPrivacyMode.strictLocal", localeIdentifier: "en")
        let zhValue = GotooAIL10n.text("enum.aiPrivacyMode.strictLocal", localeIdentifier: "zh-Hans")
        #expect(enValue == "Local Only (Strict Privacy)")
        #expect(zhValue == "仅本地（严格隐私）")

        #expect(GotooAIL10n.text("enum.aiPathPermission.allowCloud", localeIdentifier: "en") == "Allow Cloud AI")
        #expect(GotooAIL10n.text("enum.aiPathPermission.allowCloud", localeIdentifier: "zh-Hans") == "允许云端 AI")
        #expect(GotooAIL10n.text("enum.aiPathPermission.localOnly", localeIdentifier: "en") == "Local AI Only")
        #expect(GotooAIL10n.text("enum.aiPathPermission.localOnly", localeIdentifier: "zh-Hans") == "仅限本地 AI")

        for kind in [DuplicateGroup.GroupKind.exactByte, .visualSimilar] {
            #expect(!kind.localizedTitle.isEmpty)
        }
    }

    @Test("Wave 2 UserFacingErrorCore resolves English and Simplified Chinese translations")
    func wave2UserFacingErrorCoreResolvesBothLocales() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("error.url.offline.message", "Not connected to the internet", "当前未连接到互联网"),
            ("error.url.timedOut.message", "The network request timed out", "网络请求超时"),
            ("error.volumeReadOnly.message", "The destination volume is read-only and cannot be modified", "目标磁盘处于只读状态，无法写入更改"),
            ("error.format.inlineSummary", "%@. %@", "%@。%@"),
        ]

        for pair in pairs {
            #expect(GotooAIL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooAIL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        let mapped = UserFacingErrorCore.map(URLError(.notConnectedToInternet), action: "Sync")
        #expect(!mapped.message.isEmpty)
        #expect(mapped.recoverySuggestion?.isEmpty == false)
        #expect(!mapped.inlineSummary.contains("%@"))
        #expect(!mapped.alertInformativeText.contains("%@"))
    }
}
