import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("GotooCore Localization, Enum Compatibility & Layout")
struct LocalizationAndEnumCompatibilityTests {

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

    @Test("All 30 GotooCore persisted Codable enums decode legacy Chinese and canonical ASCII raw values")
    func allGotooCoreEnumsBackwardCompatible() throws {
        // DesignTokens (4)
        try verifyEnumCompatibility(AppearanceMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(ThemePreset.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(DensityMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(MotionSpeed.self, localizedTitle: \.localizedTitle)

        // Models (12)
        try verifyEnumCompatibility(ViewMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(SortKey.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(FolderPlacement.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(GroupByKey.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(PaneLayout.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(SearchScope.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(CloudProviderKind.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(VolumeSpaceDisplayMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(LocationIndicationMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(QuickLaunchKind.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(FileColorRuleTarget.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(FileNameMatchMode.self, localizedTitle: \.localizedTitle)

        // FolderSyncService (3)
        try verifyEnumCompatibility(FolderSyncMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(FolderSyncDiffStatus.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(FolderSyncAction.self, localizedTitle: \.localizedTitle)

        // RenamePresetStore (5)
        try verifyEnumCompatibility(BatchRenameRule.Mode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(BatchRenameRule.RangeAction.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(BatchRenameRule.AddPosition.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(BatchRenameRule.CaseStyle.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(BatchRenameRule.DateSource.self, localizedTitle: \.localizedTitle)

        // SettingsStore (4)
        try verifyEnumCompatibility(ConflictPolicyOption.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(StashClassifyScope.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(TailscaleConnectionMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(ReminderDeliveryStyle.self, localizedTitle: \.localizedTitle)

        // TerminalService (2)
        try verifyEnumCompatibility(TerminalLaunchMode.self, localizedTitle: \.localizedTitle)
        try verifyEnumCompatibility(RightPanelMode.self, localizedTitle: \.localizedTitle)
    }

    @Test("Legacy commit 3aad5ce settings.json decodes cleanly without throwing or resetting values")
    func legacySettingsJSONDecodesCleanly() throws {
        let legacyJSON = """
            {
                "themePreset": "深渊青碧",
                "appearanceMode": "深色",
                "density": "紧凑",
                "motionSpeed": "自然",
                "defaultSortKey": "修改日期",
                "defaultGroupBy": "种类",
                "folderPlacement": "文件夹置顶",
                "defaultConflictPolicy": "保留两者",
                "terminalLaunchMode": "自定义命令",
                "tailscaleConnectionMode": "系统 Tailscale 客户端",
                "defaultViewMode": "分栏",
                "volumeSpaceDisplay": "行内文字",
                "locationIndicationMode": "柔和微光",
                "stashSmartClassifyScope": "当前目录子文件夹",
                "notifications": {
                    "reminderDeliveryStyle": "仅角色气泡"
                },
                "ai": {
                    "privacyMode": "允许已授权云端 (BYOK)",
                    "providerPreference": "云端 BYOK (OpenAI 兼容)"
                }
            }
            """

        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.themePreset == .abyssal)
        #expect(decoded.appearanceMode == .dark)
        #expect(decoded.density == .compact)
        #expect(decoded.motionSpeed == .natural)
        #expect(decoded.defaultSortKey == .date)
        #expect(decoded.defaultGroupBy == .kind)
        #expect(decoded.folderPlacement == .top)
        #expect(decoded.defaultConflictPolicy == .keepBoth)
        #expect(decoded.terminalLaunchMode == .customCommand)
        #expect(decoded.tailscaleConnectionMode == .systemApp)
        #expect(decoded.defaultViewMode == .columns)
        #expect(decoded.volumeSpaceDisplay == .inline)
        #expect(decoded.locationIndicationMode == .softGlow)
        #expect(decoded.stashSmartClassifyScope == .activeFolder)
        #expect(decoded.notifications.reminderDeliveryStyle == .bubbleOnly)
        #expect(decoded.ai.privacyMode == .hybridOptIn)
        #expect(decoded.ai.providerPreference == .cloudBYOK)
    }

    @Test("Legacy rename-presets.json decodes cleanly without throwing")
    func legacyRenamePresetsJSONDecodesCleanly() throws {
        let legacyJSON = """
            [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "Legacy Range Preset",
                    "rule": {
                        "mode": "范围截取",
                        "rangeAction": "仅保留区间",
                        "addPosition": "后缀",
                        "caseStyle": "全大写",
                        "dateSource": "创建日期",
                        "rangeStart": 2,
                        "rangeLength": 4
                    }
                }
            ]
            """

        let presets = try JSONDecoder().decode([RenamePresetStore.Preset].self, from: Data(legacyJSON.utf8))
        let preset = try #require(presets.first)
        #expect(preset.rule.mode == .range)
        #expect(preset.rule.rangeAction == .keep)
        #expect(preset.rule.addPosition == .suffix)
        #expect(preset.rule.caseStyle == .upper)
        #expect(preset.rule.dateSource == .created)
    }

    @MainActor
    @Test("GotooPopUpButton typed case API binds by index regardless of localized titles")
    func popUpButtonTypedCaseBinding() {
        let popup = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 180, height: 28))
        popup.setCases(BatchRenameRule.Mode.allCases, selected: .template, title: \.localizedTitle)
        #expect(popup.selectedCase(from: BatchRenameRule.Mode.allCases) == .template)

        popup.selectCase(.aiSemantic, in: BatchRenameRule.Mode.allCases)
        #expect(popup.selectedCase(from: BatchRenameRule.Mode.allCases) == .aiSemantic)
        #expect(popup.titleOfSelectedItem == BatchRenameRule.Mode.aiSemantic.localizedTitle)
    }

    @MainActor
    @Test("Wave 1 localized sheets and BatchRenameWindow lay out without clipping controls")
    func localizedSheetsDoNotClip() throws {
        let matchWC = MatchSelectWindowController()
        matchWC.window?.contentView?.layoutSubtreeIfNeeded()
        if let content = matchWC.window?.contentView {
            let labels = findSubviews(of: NSTextField.self, in: content)
            let buttons = findSubviews(of: GotooPillButton.self, in: content)
            #expect(!labels.isEmpty)
            #expect(buttons.count == 2)
            for button in buttons {
                #expect(button.frame.width >= button.fittingSize.width - 1)
                #expect(button.frame.maxX <= content.bounds.maxX + 1)
            }
        }

        let syncWC = SyncSelectWindowController()
        syncWC.window?.contentView?.layoutSubtreeIfNeeded()
        if let content = syncWC.window?.contentView {
            let buttons = findSubviews(of: GotooPillButton.self, in: content)
            #expect(buttons.count == 2)
            for button in buttons {
                #expect(button.frame.width >= button.fittingSize.width - 1)
                #expect(button.frame.maxX <= content.bounds.maxX + 1)
            }
        }

        let compressWC = CompressOptionsWindowController(defaultName: "Archive")
        compressWC.window?.contentView?.layoutSubtreeIfNeeded()
        if let content = compressWC.window?.contentView {
            let buttons = findSubviews(of: GotooPillButton.self, in: content)
            #expect(buttons.count == 2)
            for button in buttons {
                #expect(button.frame.width >= button.fittingSize.width - 1)
                #expect(button.frame.maxX <= content.bounds.maxX + 1)
            }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-l10n-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let renameWC = BatchRenameWindowController(entries: [entry])
        renameWC.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(renameWC.currentRuleForTesting.mode == .addReplace)
        if let content = renameWC.window?.contentView {
            let buttons = findSubviews(of: GotooPillButton.self, in: content)
            for button in buttons where !button.isHidden {
                #expect(button.frame.width >= button.fittingSize.width - 1)
            }
        }
    }

    @Test("GotooL10n resolves English and Simplified Chinese String Catalog translations")
    func gotooL10nResolvesBothLocales() {
        #expect(GotooL10n.text("menu.file", localeIdentifier: "en") == "File")
        #expect(GotooL10n.text("menu.file", localeIdentifier: "zh-Hans") == "文件")
        #expect(GotooL10n.text("fileTools.matchSelect.title", localeIdentifier: "en") == "Match & Select")
        #expect(GotooL10n.text("fileTools.matchSelect.title", localeIdentifier: "zh-Hans") == "按条件选择")
        #expect(GotooL10n.text("enum.themePreset.nordic", localeIdentifier: "en") == "Nordic Slate")
        #expect(GotooL10n.text("enum.themePreset.nordic", localeIdentifier: "zh-Hans") == "北欧岩灰")
    }

    @Test("Wave 2 GotooCore surfaces resolve English and Simplified Chinese translations")
    func wave2GotooL10nResolvesBothLocales() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("errorMapper.fallback.operationIncomplete", "The operation could not be completed", "操作未能完成"),
            ("onboarding.fullDiskAccess.title", "Enable Full Disk Access", "开启完全磁盘访问权限"),
            ("shortcuts.category.file", "File", "文件"),
            ("prefs.page.serviceHub.title", "Service Hub", "服务中枢"),
            ("contextMenu.open", "Open", "打开"),
            ("sidebar.filter.tooltip", "Filter Sidebar", "筛选侧栏"),
            ("dirLoad.error.permissionDenied.title", "Unable to Access This Folder", "无法访问此文件夹"),
            ("prefs.shortcuts.resetAll", "Reset All", "全部恢复默认"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }
    }

    @Test("Wave 2 PreferenceSearchIndex populates localized entries and matches localized queries")
    func wave2PreferenceSearchIndexLocalizedQueries() {
        #expect(PreferencesPageID.allCases.count == 12)
        for page in PreferencesPageID.allCases {
            #expect(!page.title.isEmpty)
            #expect(!page.subtitle.isEmpty)
        }

        #expect(!PreferenceSearchIndex.entries.isEmpty)
        for entry in PreferenceSearchIndex.entries {
            #expect(!entry.itemTitle.isEmpty)
            #expect(!entry.sectionTitle.isEmpty)
            #expect(!entry.subtitle.isEmpty)
            #expect(!entry.keywords.isEmpty)
        }

        let generalQuery = GotooL10n.text("prefs.page.general.title", defaultValue: "General")
        let generalResults = PreferenceSearchIndex.search(generalQuery)
        #expect(generalResults.contains { $0.pageID == .general })

        let serviceHubQuery = GotooL10n.text("prefs.page.serviceHub.title", defaultValue: "Service Hub")
        let serviceHubResults = PreferenceSearchIndex.search(serviceHubQuery)
        #expect(serviceHubResults.contains { $0.pageID == .serviceHub })
    }

    @Test("Wave 2 ShortcutRegistry actions and categories expose non-empty localized titles")
    func wave2ShortcutRegistryLocalizedMetadata() {
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
        for descriptor in ShortcutRegistry.allDescriptors {
            #expect(!descriptor.title.isEmpty)
            #expect(!descriptor.category.isEmpty)
        }
    }

    @MainActor
    @Test("Wave 2 PermissionOnboardingSheet lays out without clipping controls")
    func wave2PermissionOnboardingSheetDoesNotClip() {
        let sheet = PermissionOnboardingSheetController()
        sheet.window?.contentView?.layoutSubtreeIfNeeded()
        if let content = sheet.window?.contentView {
            let buttons = findSubviews(of: GotooPillButton.self, in: content)
            #expect(buttons.count == 2)
            for button in buttons {
                #expect(button.frame.width >= button.fittingSize.width - 1)
                #expect(button.frame.maxX <= content.bounds.maxX + 1)
            }
        }
    }

    @Test("GotooL10n normalizes locale identifiers and resolves Wave 3 plugin & sheet strings in en and zh-Hans")
    func wave3PluginAndSheetLocalization() {
        #expect(GotooL10n.normalizeLocaleIdentifier("en-US") == "en")
        #expect(GotooL10n.normalizeLocaleIdentifier("zh-Hans-CN") == "zh-Hans")
        #expect(GotooL10n.normalizeLocaleIdentifier("zh_CN") == "zh-Hans")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["en-US", "zh-Hans-CN"]) == "en")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["zh-Hans-CN", "en-US"]) == "zh-Hans")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["fr-FR"]) == "en")

        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("common.ok", "OK", "确定"),
            ("common.cancel", "Cancel", "取消"),
            ("plugin.source.builtIn", "Built-in", "内置"),
            ("plugin.source.installed", "Installed", "已安装"),
            ("plugin.source.localDev", "Local Dev", "本地开发"),
            ("plugin.permission.themeRead", "Read app theme & colors", "读取应用主题配色"),
            ("plugin.permission.workspaceSaveFile", "Save files to chosen folder", "向选定目录保存文件"),
            ("plugin.scheme.error.invalidURL", "Invalid plugin resource URL", "无效的插件资源 URL"),
            ("plugin.bridge.error.invalidMessage", "Invalid bridge message payload", "无效的桥接消息体"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }
    }

    @MainActor
    private func findSubviews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        for subview in root.subviews {
            if let match = subview as? T {
                result.append(match)
            }
            result.append(contentsOf: findSubviews(of: type, in: subview))
        }
        return result
    }
}
