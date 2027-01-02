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
        #expect(PreferencesPageID.allCases.count == 13)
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

    @Test("GotooL10n normalizes locale identifiers and resolves Wave 3 plugin & sheet strings in en and zh-Hans")
    func wave3PluginAndSheetLocalization() {
        #expect(GotooL10n.normalizeLocaleIdentifier("en-US") == "en")
        #expect(GotooL10n.normalizeLocaleIdentifier("zh-Hans-CN") == "zh-Hans")
        #expect(GotooL10n.normalizeLocaleIdentifier("zh_CN") == "zh-Hans")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["en-US", "zh-Hans-CN"]) == "en")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["zh-Hans-CN", "en-US"]) == "zh-Hans")
        #expect(GotooL10n.resolvedAppLocaleIdentifier(preferredLanguages: ["fr-FR"]) == "en")

        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("common.ok", "OK", "好"),
            ("common.cancel", "Cancel", "取消"),
            ("plugin.source.builtIn", "Built-in", "内置"),
            ("plugin.source.installed", "Installed", "已安装"),
            ("plugin.source.localDev", "Local Dev", "本地开发"),
            ("plugin.permission.themeRead", "Read theme appearance", "读取主题外观"),
            ("plugin.permission.workspaceSaveFile", "Save documents to selected folder", "保存文稿到选定目录"),
            ("plugin.scheme.error.missingRequestURL", "Missing plugin request URL", "缺少插件请求 URL"),
            ("plugin.bridge.error.emptyFileName", "File name cannot be empty", "文件名不能为空"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }
    }

    @Test("GotooL10n resolves Wave 4A primary chrome strings in en and zh-Hans")
    func wave4APrimaryChromeLocalization() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("dirErrorOverlay.openSettings", "System Settings", "系统设置"),
            ("dirErrorOverlay.retry", "Retry", "重试"),
            ("toolbar.backInitialTooltip", "Back (⌘[)", "后退 (⌘[)"),
            ("toolbar.view", "View", "视图"),
            ("toolbar.layout", "Pane Layout", "窗格布局"),
            ("statusBar.path.iconA11y", "Current Path", "当前路径"),
            ("statusBar.path.clickToEdit", "Click to edit path", "点击编辑路径"),
            ("statusBar.a11y.allTasksFinished", "All background tasks completed", "所有后台任务已完成"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        #expect(
            String(format: GotooL10n.text("toolbar.viewFormat", localeIdentifier: "en"), "List")
                == "View: List"
        )
        #expect(
            String(format: GotooL10n.text("toolbar.viewFormat", localeIdentifier: "zh-Hans"), "列表")
                == "视图：列表"
        )
        #expect(
            String(format: GotooL10n.text("statusBar.brief.recent7Days", localeIdentifier: "en"), 12, 4)
                == "12 items · 4 in last 7 days"
        )
        #expect(
            String(format: GotooL10n.text("statusBar.brief.recent7Days", localeIdentifier: "zh-Hans"), 12, 4)
                == "12 项 · 近 7 天 4 项"
        )
    }

    @Test("GotooL10n resolves Wave 4B AI workflows and Command Palette strings in en and zh-Hans")
    func wave4BAIAndCommandPaletteLocalization() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("bottomAIPanel.mode.inbox", "Smart Inbox", "智能收件箱"),
            ("bottomAIPanel.mode.dedupe", "Visual & Byte Dedupe", "视觉与字节去重"),
            ("autoInbox.tab.pending", "Pending", "待审"),
            ("autoInbox.tab.rules", "Rules", "规则"),
            ("ghostDiff.error.pathSecurityReason", "Path security check failed", "路径安全校验失败"),
            ("commandPalette.table.a11y", "Command Palette Results", "命令面板结果列表"),
            (
                "commandPalette.search.placeholder",
                "Search commands, files, semantic matches, or \"> organize request\"…",
                "输入命令、文件名、语义搜索，或「> 整理需求」…"
            ),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        #expect(
            String(format: GotooL10n.text("ghostDiff.retryPlan.summary", localeIdentifier: "en"), 3)
                == "Contains only the 3 failed file operations from the previous run for re-confirmation"
        )
        #expect(
            String(format: GotooL10n.text("ghostDiff.retryPlan.summary", localeIdentifier: "zh-Hans"), 3)
                == "仅包含上次执行失败的 3 个文件操作，供重新确认后执行"
        )
        #expect(
            String(format: GotooL10n.text("autoInbox.scanSummary", localeIdentifier: "en"), 1, 2, 0, 0)
                == "Scan complete: 1 pending · 2 auto-run · 0 skipped · 0 failed"
        )
        #expect(
            String(format: GotooL10n.text("autoInbox.scanSummary", localeIdentifier: "zh-Hans"), 1, 2, 0, 0)
                == "扫描完成：1 项待审 · 2 项自动执行 · 0 项跳过 · 0 项失败"
        )
    }

    @Test("GotooL10n resolves Wave 4C Folder Sync Studio strings in en and zh-Hans")
    func wave4CFolderSyncLocalization() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            ("folderSync.windowTitle", "Folder Sync Studio", "文件夹同步工作室"),
            ("folderSync.preset.save", "Save Preset", "保存预设"),
            ("folderSync.option.includeHidden", "Include Hidden Files", "包含隐藏文件"),
            ("folderSync.option.deleteExtraneous", "Delete Extraneous", "清理多余项"),
            ("folderSync.endpoint.chooseLocalFolder", "Choose Local Folder…", "选择本地文件夹…"),
            ("folderSync.action.execute", "Sync Now", "执行同步"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        #expect(
            String(format: GotooL10n.text("folderSync.status.completedWithFailuresFormat", localeIdentifier: "en"), 3, 2)
                == "Sync complete: 3 succeeded, 2 failed"
        )
        #expect(
            String(format: GotooL10n.text("folderSync.status.completedWithFailuresFormat", localeIdentifier: "zh-Hans"), 3, 2)
                == "同步完成：成功 3 项，失败 2 项"
        )
        #expect(
            String(format: GotooL10n.text("folderSync.status.cancelledSummaryFormat", localeIdentifier: "en"), 2)
                == "Sync cancelled (2 completed)"
        )
        #expect(
            String(format: GotooL10n.text("folderSync.status.cancelledSummaryFormat", localeIdentifier: "zh-Hans"), 2)
                == "同步已取消（已完成 2 项）"
        )
    }

    @MainActor
    @Test("FileContextMenu renders localized titles for image transforms, group-by, and folder placement while dispatching rawValue")
    func fileContextMenuLocalizedEnumTitlesAndDispatch() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-l10n-context-menu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let imageURL = dir.appendingPathComponent("photo.png")
        try Data("png".utf8).write(to: imageURL)
        let imageEntry = FileService.makeEntry(for: imageURL)

        let menuBuilder = FileContextMenu()
        var triggeredActions: [FileContextMenu.ContextAction] = []
        menuBuilder.onAction = { triggeredActions.append($0) }

        let fileMenu = menuBuilder.buildMenu(for: [imageEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let moreTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")
        let moreSub = try #require(fileMenu.items.first { $0.title == moreTitle }?.submenu)
        let imgTitle = GotooL10n.text("contextMenu.imageProcessing", defaultValue: "Image Processing")
        let imgSub = try #require(moreSub.items.first { $0.title == imgTitle }?.submenu)

        for transform in ImageTransform.allCases {
            let idx = try #require(imgSub.items.firstIndex { ($0.representedObject as? String) == transform.rawValue })
            let item = imgSub.items[idx]
            #expect(item.title == transform.localizedTitle)
            #expect(item.title != transform.rawValue)
            imgSub.performActionForItem(at: idx)
            #expect(
                triggeredActions.contains {
                    if case .imageTransform(let received) = $0 { return received == transform }
                    return false
                }
            )
        }

        let blankMenu = menuBuilder.buildMenu(for: [], directory: dir, hasClipboard: false, hasOtherPane: false)
        let sortTitle = GotooL10n.text("contextMenu.sortBy", defaultValue: "Sort By")
        let sortSub = try #require(blankMenu.items.first { $0.title == sortTitle }?.submenu)

        let groupTitle = GotooL10n.text("contextMenu.groupBy", defaultValue: "Group By")
        let groupSub = try #require(sortSub.items.first { $0.title == groupTitle }?.submenu)
        for group in GroupByKey.allCases {
            let idx = try #require(groupSub.items.firstIndex { ($0.representedObject as? String) == group.rawValue })
            let item = groupSub.items[idx]
            #expect(item.title == group.localizedTitle)
            #expect(item.title != group.rawValue)
            #expect(item.image?.accessibilityDescription == group.localizedTitle)
            groupSub.performActionForItem(at: idx)
            #expect(
                triggeredActions.contains {
                    if case .setGroupBy(let received) = $0 { return received == group }
                    return false
                }
            )
        }

        let placeTitle = GotooL10n.text("contextMenu.folderPlacement", defaultValue: "Folder Placement")
        let placeSub = try #require(sortSub.items.first { $0.title == placeTitle }?.submenu)
        for placement in FolderPlacement.allCases {
            let idx = try #require(placeSub.items.firstIndex { ($0.representedObject as? String) == placement.rawValue })
            let item = placeSub.items[idx]
            #expect(item.title == placement.localizedTitle)
            #expect(item.title != placement.rawValue)
            placeSub.performActionForItem(at: idx)
            #expect(
                triggeredActions.contains {
                    if case .setFolderPlacement(let received) = $0 { return received == placement }
                    return false
                }
            )
        }
    }

    @MainActor
    @Test("SearchFilterBarView tooltips interpolate localized SearchScope titles while keeping compact pill labels")
    func searchFilterBarViewLocalizedScopeTooltips() {
        _ = NSApplication.shared

        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 640, height: SearchFilterBarView.barHeight))
        let localExpected: [(scope: SearchScope, shortTitle: String)] = [
            (.currentFolder, GotooL10n.text("search.filterBar.scope.currentFolder", defaultValue: "Current Folder")),
            (.spotlight, GotooL10n.text("search.filterBar.scope.spotlight", defaultValue: "This Mac")),
            (.semantic, GotooL10n.text("search.filterBar.scope.semantic", defaultValue: "Semantic")),
        ]
        let localPills = findSubviews(of: GotooPillButton.self, in: bar).filter(\.isToggleable)
        #expect(localPills.count == localExpected.count)
        for (pill, expected) in zip(localPills, localExpected) {
            #expect(pill.title == expected.shortTitle)
            #expect(
                pill.toolTip
                    == GotooL10n.format(
                        "search.filterBar.scopeTooltipFormat",
                        defaultValue: "Search scope: %@",
                        expected.scope.localizedTitle
                    )
            )
            #expect(
                pill.toolTip
                    != GotooL10n.format(
                        "search.filterBar.scopeTooltipFormat",
                        defaultValue: "Search scope: %@",
                        expected.scope.rawValue
                    )
            )
            #expect(
                pill.accessibilityLabel()
                    == GotooL10n.format(
                        "search.filterBar.scopeA11yFormat",
                        defaultValue: "Search scope %@",
                        expected.shortTitle
                    )
            )
        }

        bar.update(queryText: "", scope: .remote, matchContent: false, isRemotePane: true)
        let remoteExpected: [(scope: SearchScope, shortTitle: String)] = [
            (.remote, GotooL10n.text("search.filterBar.scope.remote", defaultValue: "Remote"))
        ]
        let remotePills = findSubviews(of: GotooPillButton.self, in: bar).filter(\.isToggleable)
        #expect(remotePills.count == remoteExpected.count)
        for (pill, expected) in zip(remotePills, remoteExpected) {
            #expect(pill.title == expected.shortTitle)
            #expect(
                pill.toolTip
                    == GotooL10n.format(
                        "search.filterBar.scopeTooltipFormat",
                        defaultValue: "Search scope: %@",
                        expected.scope.localizedTitle
                    )
            )
            #expect(
                pill.toolTip
                    != GotooL10n.format(
                        "search.filterBar.scopeTooltipFormat",
                        defaultValue: "Search scope: %@",
                        expected.scope.rawValue
                    )
            )
            #expect(
                pill.accessibilityLabel()
                    == GotooL10n.format(
                        "search.filterBar.scopeA11yFormat",
                        defaultValue: "Search scope %@",
                        expected.shortTitle
                    )
            )
        }
    }

    @Test("GotooL10n resolves Wave 5A, 5B, and 5C strings in en and zh-Hans with format placeholder parity")
    func wave5WorkspaceViewsAndPanelsLocalization() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            // Wave 5A: primary workspace views
            ("list.column.name", "Name", "名称"),
            ("list.column.modified", "Modified", "修改日期"),
            ("list.column.sizeOnDisk", "On Disk", "磁盘占用"),
            ("preview.title.inspector", "Inspector", "预览"),
            ("preview.empty.noSelection", "No Selection", "未选择项目"),
            ("inspector.action.hash", "Hash", "哈希"),
            ("inspector.action.findSimilar", "Find Similar", "找相似"),
            ("tabBar.newTab", "New Tab", "新建标签页"),
            ("tabBar.closeTab", "Close Tab", "关闭标签页"),
            ("search.filterBar.saveSmartFolder", "Save as Smart Folder", "保存为智能文件夹"),
            ("search.compact.matchContent", "Contents", "含内容"),
            ("pathBar.homeTitle", "Home", "主目录"),
            ("browser.remote.reconnect", "Reconnect", "重新连接"),
            ("finderTag.popover.title", "Edit Tags", "编辑标签"),
            ("a11y.state.hidden", "Hidden", "隐藏"),
            // Wave 5B: models & routine controller prompts
            ("enum.searchScope.short.currentFolder", "Current", "当前"),
            ("enum.searchScope.short.spotlight", "All Disks", "全盘"),
            ("workspace.newFolder.defaultName", "Untitled Folder", "新建文件夹"),
            ("workspace.newFolder.title", "New Folder", "新建文件夹"),
            ("smartFolder.save.title", "Save as Smart Folder", "保存为智能文件夹"),
            // Wave 5C: secondary workspace panels
            ("terminal.title", "Embedded Terminal", "内置终端"),
            ("terminal.menu.clearScreen", "Clear Screen", "清屏"),
            ("workspace.switcher.defaultTitle", "Workspace", "工作区"),
            ("workspace.switcher.status.synced", "Synced", "已同步"),
            ("paneHeader.aiOrganize.title", "AI Organize", "AI 整理"),
            ("workspace.splitMenu.balanceAll", "Balance All Panes", "均分所有窗格"),
            ("stash.shelf.title", "Stash", "暂存架"),
            ("stash.menu.moveHere", "Move Here", "移动到此处"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        // Format placeholder parity across Wave 5 format keys
        let formatKeys: [(key: String, placeholders: [String])] = [
            ("preview.multiSelect.titleFormat", ["%lld"]),
            ("preview.multiSelect.subtitleFormat", ["%lld", "%lld"]),
            ("preview.size.folderWithCountFormat", ["%@", "%lld"]),
            ("browser.quickFilter.filteredCountFormat", ["%lld", "%lld"]),
            ("browser.quickFilter.noMatchFormat", ["%@"]),
            ("tabBar.contextMenu.combineEdgeTooltipFormat", ["%@", "%@"]),
            ("workspace.newFolderWithSelection.message", ["%lld"]),
            ("terminal.exited.withCodeMessage", ["%lld"]),
            ("stash.stack.a11yLabel", ["%@", "%lld"]),
            ("workspace.switcher.overwriteTooltip", ["%@"]),
        ]
        for item in formatKeys {
            let en = GotooL10n.text(item.key, localeIdentifier: "en")
            let zh = GotooL10n.text(item.key, localeIdentifier: "zh-Hans")
            for placeholder in item.placeholders {
                #expect(en.contains(placeholder), "Missing \(placeholder) in en for \(item.key)")
                #expect(zh.contains(placeholder), "Missing \(placeholder) in zh-Hans for \(item.key)")
            }
        }
    }

    @Test("GotooL10n.format interpolates String and Int arguments cleanly in en and zh-Hans")
    func gotooL10nFormatInterpolatesBilingualArguments() {
        #expect(
            GotooL10n.format("terminal.connector.hintNew", defaultValue: "New %@", "⌃⌥N")
                == String(format: GotooL10n.text("terminal.connector.hintNew", defaultValue: "New %@"), "⌃⌥N")
        )
        #expect(
            GotooL10n.format("terminal.connector.hintNew", localeIdentifier: "en", "⌃⌥N")
                == "New ⌃⌥N"
        )
        #expect(
            GotooL10n.format("terminal.connector.hintNew", localeIdentifier: "zh-Hans", "⌃⌥N")
                == "新建 ⌃⌥N"
        )

        #expect(
            GotooL10n.format("browser.quickFilter.filteredCountFormat", defaultValue: "Filtered %lld / %lld items", 3, 12)
                == String(
                    format: GotooL10n.text("browser.quickFilter.filteredCountFormat", defaultValue: "Filtered %lld / %lld items"),
                    Int64(3),
                    Int64(12)
                )
        )
        #expect(
            GotooL10n.format("browser.quickFilter.filteredCountFormat", localeIdentifier: "en", 3, 12)
                == "Filtered 3 / 12 items"
        )
        #expect(
            GotooL10n.format("browser.quickFilter.filteredCountFormat", localeIdentifier: "zh-Hans", 3, 12)
                == "已筛选 3 / 12 项"
        )

        #expect(
            GotooL10n.format("stash.stack.a11yLabel", defaultValue: "%@, %lld items total", "report.pdf", 4)
                == String(
                    format: GotooL10n.text("stash.stack.a11yLabel", defaultValue: "%@, %lld items total"),
                    "report.pdf",
                    Int64(4)
                )
        )
        #expect(
            GotooL10n.format("stash.stack.a11yLabel", localeIdentifier: "en", "report.pdf", 4)
                == "report.pdf, 4 items total"
        )
        #expect(
            GotooL10n.format("stash.stack.a11yLabel", localeIdentifier: "zh-Hans", "report.pdf", 4)
                == "report.pdf，共 4 项"
        )
    }

    @Test("SearchScope.shortLabel resolves localized compact labels while preserving ASCII rawValue persistence")
    func searchScopeShortLabelLocalized() throws {
        for scope in SearchScope.allCases {
            #expect(!scope.shortLabel.isEmpty)
            #expect(scope.shortLabel != scope.rawValue)
            #expect(scope.rawValue.unicodeScalars.allSatisfy { $0.isASCII })
        }
        try verifyEnumCompatibility(SearchScope.self, localizedTitle: \.shortLabel)
    }

    @MainActor
    @Test("PreviewPanelView preserves localized tooltips when narrow (< 246pt) switches action buttons to icon-only chrome")
    func previewPanelViewNarrowIconOnlyTooltips() {
        _ = NSApplication.shared

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
        preview.layoutSubtreeIfNeeded()

        let hashTooltip = preview.hashButtonForTesting.toolTip ?? ""
        let similarTooltip = preview.similarButtonForTesting.toolTip ?? ""
        #expect(!hashTooltip.isEmpty)
        #expect(!similarTooltip.isEmpty)
        #expect(similarTooltip == GotooL10n.text("inspector.action.findSimilarTooltip", defaultValue: "Find Similar Files"))
    }

    @Test("Wave 6A and 6B remaining views resolve en and zh-Hans strings with placeholder parity")
    func wave6ViewStringsBilingualCatalogCoverage() {
        let pairs: [(key: String, en: String, zhHans: String)] = [
            // Wave 6A: TerminalSessionTabBarView
            ("terminal.tabBar.newTab", "New Terminal Tab", "新建终端标签"),
            ("terminal.tabBar.closeTab", "Close Tab", "关闭标签"),
            // Wave 6A: TerminalCompletionPopupView
            ("terminal.completion.empty", "No matching command history", "暂无匹配的命令记忆"),
            ("terminal.completion.scope.allLocations", "All Locations", "全部位置"),
            // Wave 6A: StashPopovers
            ("stash.popover.clearAll", "Clear", "清空"),
            ("stash.popover.smartClassify.confirmMove", "Confirm Move ↵", "确认移动 ↵"),
            // Wave 6A: DedupeStudioWindow
            ("dedupeStudio.empty.title", "No Duplicate Files Found", "未发现重复文件"),
            ("dedupeStudio.badge.recommendedKeep", "Recommended", "推荐保留"),
            // Wave 6A: TransactionTimelineWindow
            ("timeline.rollback.button", "Rollback", "回滚"),
            ("timeline.splitLayout.tooltip", "Adjust split ratio", "调整左右分栏比例"),
            // Wave 6A: FileToolsSheets
            ("fileTools.hash.copyAllReport", "Copy Full Report", "复制全部报告"),
            ("connectServer.windowTitle", "Connect to Server", "连接服务器"),
            ("sshQuickConnect.windowTitle", "SSH Quick Connect", "SSH 快速连接"),
            // Wave 6B: ArchiveInspectorWindow
            ("archiveInspector.extractAll", "Extract All", "全部解压"),
            ("archiveInspector.status.queuedExtractAll", "Queued full archive extraction", "已将全量解压加入任务队列"),
            // Wave 6B: CloudDriveWindowController
            ("cloud.drive.location_color", "Location Color", "位置颜色"),
            ("cloud.drive.save_connect_btn", "Save & Connect", "保存并连接"),
            // Wave 6B: ExtraToolWindows (FileInfoWindowController)
            ("fileInfo.section.permissions", "Permissions", "读写权限"),
            ("fileInfo.action.calculate_hash", "Calculate Hash…", "计算哈希…"),
            // Wave 6B: FontPickerView
            ("fontPicker.mode.terminal", "Terminal Font", "终端字体"),
            ("fontPicker.search.placeholder", "Search installed fonts…", "搜索已安装字体…"),
            // Wave 6B: SpatialCanvasView
            ("spatial.mode.relationMap", "Relation Map", "关联图谱"),
            ("spatial.mode.smartClusters", "Smart Clusters", "智能聚簇"),
        ]

        for pair in pairs {
            #expect(GotooL10n.text(pair.key, localeIdentifier: "en") == pair.en)
            #expect(GotooL10n.text(pair.key, localeIdentifier: "zh-Hans") == pair.zhHans)
        }

        // Format placeholder parity across Wave 6A & 6B format keys
        let formatKeys: [(key: String, placeholders: [String])] = [
            ("terminal.tabBar.closeSessionFormat", ["%@"]),
            ("terminal.completion.a11y.matchCountFormat", ["%lld"]),
            ("stash.popover.itemsTitleFormat", ["%lld"]),
            ("dedupeStudio.threshold.labelFormat", ["%lld", "%%"]),
            ("timeline.summary.batchesFormat", ["%lld"]),
            ("fileTools.hash.completedSummaryFormat", ["%@"]),
            ("archiveInspector.status.extractedToFormat", ["%lld", "%@"]),
            ("cloud.drive.quota_usage", ["%@", "%@", "%@"]),
            ("fileInfo.size.multi_total", ["%@", "%lld", "%lld"]),
            ("fontPicker.count.matchedFormat", ["%lld", "%lld"]),
            ("spatial.canvas.relation_subtitle", ["%lld", "%%", "%@"]),
        ]
        for item in formatKeys {
            let en = GotooL10n.text(item.key, localeIdentifier: "en")
            let zh = GotooL10n.text(item.key, localeIdentifier: "zh-Hans")
            for placeholder in item.placeholders {
                #expect(en.contains(placeholder), "Missing \(placeholder) in en for \(item.key)")
                #expect(zh.contains(placeholder), "Missing \(placeholder) in zh-Hans for \(item.key)")
            }
        }

        // Verify positional format interpolation in both en and zh-Hans
        #expect(
            GotooL10n.format("fileInfo.status.tag_added_multi", localeIdentifier: "en", "Work", Int64(3))
                == "Added tag “Work” to 3 items"
        )
        #expect(
            GotooL10n.format("fileInfo.status.tag_added_multi", localeIdentifier: "zh-Hans", "Work", Int64(3))
                == "已为 3 项添加标签「Work」"
        )
        #expect(
            GotooL10n.format("spatial.canvas.relation_subtitle", localeIdentifier: "en", Int64(85), "Folder")
                == "Related 85% · Folder"
        )
        #expect(
            GotooL10n.format("spatial.canvas.relation_subtitle", localeIdentifier: "zh-Hans", Int64(85), "文件夹")
                == "关联 85% · 文件夹"
        )
    }

    @Test("Match & Select delta preview and regex error format strings resolve in English and Simplified Chinese")
    func matchSelectDeltaAndRegexErrorLocalizations() {
        #expect(
            GotooL10n.format("fileTools.matchSelect.liveCountAddFormat", localeIdentifier: "en", 2, 5)
                == "Will add 2 items (5 selected)"
        )
        #expect(
            GotooL10n.format("fileTools.matchSelect.liveCountAddFormat", localeIdentifier: "zh-Hans", 2, 5)
                == "将追加 2 项（共选中 5 项）"
        )
        #expect(
            GotooL10n.format("fileTools.matchSelect.liveCountDeselectFormat", localeIdentifier: "en", 0, 2)
                == "Will deselect 0 items (2 remaining)"
        )
        #expect(
            GotooL10n.format("fileTools.matchSelect.liveCountDeselectFormat", localeIdentifier: "zh-Hans", 0, 2)
                == "将取消选择 0 项（剩余 2 项）"
        )
        #expect(
            GotooL10n.format("fileTools.matchSelect.invalidRegexFormat", localeIdentifier: "en", "[unclosed", "syntax error")
                == "Invalid regular expression /[unclosed/: syntax error"
        )
        #expect(
            GotooL10n.format("fileTools.matchSelect.invalidRegexFormat", localeIdentifier: "zh-Hans", "[unclosed", "syntax error")
                == "无效的正则表达式 /[unclosed/：syntax error"
        )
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
