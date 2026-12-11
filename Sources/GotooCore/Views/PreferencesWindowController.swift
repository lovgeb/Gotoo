import AppKit
import GotooAI
import UniformTypeIdentifiers

// MARK: - Gotoo 偏好设置窗口 (⌘,)

@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate {

    public var onOpenCloudDriveManager: (() -> Void)?
    public var onOpenConnectServer: (() -> Void)?
    public var onRebuildSemanticIndex: (() -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var defaultFileManagerService: DefaultFileManagerService = .shared
    public var currentDefaultFileManagerSummaryText: String? { defaultFileManagerStatusLabel?.stringValue }
    public var currentBodyScrollY: CGFloat { bodyScroll.contentView.bounds.origin.y }
    public var currentEditorChoiceNamesForTesting: [String] { editorChoices.map(\.name) }

    public var renderedTextsInBodyForTesting: [String] {
        var result: [String] = []
        func walk(_ view: NSView) {
            if let tf = view as? NSTextField, !tf.stringValue.isEmpty {
                result.append(tf.stringValue)
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(bodyDoc)
        return result
    }

    public func scrollBodyToForTesting(y: CGFloat) {
        bodyScroll.layoutSubtreeIfNeeded()
        let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
        let targetY = max(0, min(y, maxScrollY))
        bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        updateBodyBottomFade()
    }

    private let sidebarTitleLabel = NSTextField(labelWithString: "偏好设置")
    private let sidebarTable = NSTableView(frame: .zero)
    private let sideScroll = GotooScrollView(frame: .zero)
    private let detailCard = GotooCardView(frame: .zero)
    private let detailContainer = NSView(frame: .zero)

    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(labelWithString: "")
    private let headerHairline = HairlineView(frame: .zero)
    private let bodyScroll = GotooScrollView(frame: .zero)
    private let bodyBottomFade = BottomFadeScrimView(frame: .zero)
    private let bodyDoc = FlippedSettingsDocView(frame: .zero)

    private let categories = ["外观与主题", "浏览与密度", "文件行为", "位置与工作区", "AI 与隐私", "快捷键"]
    private let categorySubtitles = [
        "定制界面配色预设、明暗材质、界面与终端字体及侧栏显示",
        "设置默认浏览模式、列表行高密度与动效节奏",
        "配置默认文件管理应用、删除确认、拖拽规则与终端集成",
        "管理云端存储、远程服务器、工作区、最近记录与备份",
        "控制隐私边界、端侧/本地/BYOK 推理路由与本地语义索引",
        "搜索命令、点击右侧键帽录制自定义快捷键",
    ]
    private let categorySymbols = [
        "paintbrush",
        "square.grid.2x2",
        "doc.badge.gearshape",
        "square.stack.3d.up",
        "sparkles",
        "keyboard",
    ]
    private static let lastCategoryDefaultsKey = "Gotoo.Preferences.LastSelectedCategory"
    private var selectedCategory = 0
    public var selectedCategoryIndex: Int { selectedCategory }
    private var bodyDocContentHeight: CGFloat = 0

    // 非快捷键页签动态引用的输入/状态控件（切页签即重建）
    private var cloudDriveFallbackWindow: CloudDriveWindowController?
    private var hiddenPatternsField: GotooCapsuleTextField?
    private var hiddenPatternsDebounce: DispatchWorkItem?
    private var terminalChoices: [(name: String, path: String)] = []
    private var shellChoices: [(name: String, path: String)] = []
    private var editorChoices: [(name: String, path: String)] = []
    private var customTerminalCommandField: GotooCapsuleTextField?
    private var customTerminalCommandDebounce: DispatchWorkItem?
    private var newColorRuleExtField: GotooCapsuleTextField?
    private var newTemplatePatternField: GotooCapsuleTextField?
    private var newQuickLaunchNameField: GotooCapsuleTextField?
    private var newQuickLaunchTargetField: GotooCapsuleTextField?
    private var newQuickLaunchKind: QuickLaunchKind = .shellCommand

    private var ollamaURLField: GotooCapsuleTextField?
    private var ollamaModelField: GotooCapsuleTextField?
    private var cloudURLField: GotooCapsuleTextField?
    private var cloudModelField: GotooCapsuleTextField?
    private var cloudKeyField: GotooCapsuleTextField?
    private var customIgnoreField: GotooCapsuleTextField?
    private var aiIgnoreDebounce: DispatchWorkItem?
    private var engineStatusLabel: NSTextField?
    private var indexStatusLabel: NSTextField?
    private var mcpStatusLabel: NSTextField?
    private var defaultFileManagerStatusLabel: NSTextField?
    private var setDefaultFileManagerBtn: GotooPillButton?
    private var restoreFinderDefaultBtn: GotooPillButton?
    private var lastRenderedDefaultFileManagerStatus: DefaultFileManagerStatus?
    private var isUpdatingDefaultFileManager = false
    private var automationObserverID: UUID?
    private var fontPickerButtons: [GotooFontPickerButton] = []

    // 快捷键页签持久控件
    private let shortcutSearchField = GotooCapsuleSearchField(frame: .zero)
    private let shortcutsContainer = BackgroundView(frame: .zero)
    private let shortcutsScroll = GotooScrollView(frame: .zero)
    private let shortcutsBottomFade = BottomFadeScrimView(frame: .zero)
    private let shortcutsTable = NSTableView(frame: .zero)
    private let resetShortcutsBtn = GotooPillButton(title: "全部恢复默认", style: .neutral)
    private let conflictBanner = BackgroundView(frame: .zero)
    private let conflictLabel = NSTextField(labelWithString: "")
    private let conflictOverrideBtn = GotooPillButton(title: "强制替换", style: .accent)
    private let conflictCancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private var filteredShortcuts: [ShortcutDescriptor] = ShortcutRegistry.allDescriptors
    private var recordingAction: ShortcutActionID?
    private var pendingConflict: (target: ShortcutActionID, conflict: ShortcutActionID, binding: KeyBinding)?
    private var shortcutMonitor: Any?

    public convenience init() {
        self.init(restoreLastCategory: true)
    }

    public init(restoreLastCategory: Bool) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "偏好设置"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        var initialCategory = 0
        if restoreLastCategory && !isRunningTests,
           UserDefaults.standard.object(forKey: Self.lastCategoryDefaultsKey) != nil {
            initialCategory = UserDefaults.standard.integer(forKey: Self.lastCategoryDefaultsKey)
        }
        showCategory(initialCategory)
        automationObserverID = AppState.shared.observe(.automationSettings) { [weak self] in
            guard let self, self.selectedCategory == 2, self.window?.isVisible == true else { return }
            self.showCategory(2, preserveScroll: true)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let sideW: CGFloat = 184
        let H = content.bounds.height
        let W = content.bounds.width

        sidebarTitleLabel.font = DesignTokens.fontSmall(11.5)
        sidebarTitleLabel.textColor = theme.inkTertiary
        sidebarTitleLabel.frame = NSRect(x: 20, y: H - 56, width: sideW - 32, height: 15)
        sidebarTitleLabel.autoresizingMask = [.minYMargin]
        content.addSubview(sidebarTitleLabel)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
        col.width = sideW - 12
        sidebarTable.addTableColumn(col)
        sidebarTable.headerView = nil
        sidebarTable.style = .plain
        sidebarTable.backgroundColor = .clear
        sidebarTable.rowHeight = 32
        sidebarTable.intercellSpacing = NSSize(width: 0, height: 2)
        sidebarTable.dataSource = self
        sidebarTable.delegate = self

        sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: H - 78)
        sideScroll.documentView = sidebarTable
        sideScroll.drawsBackground = false
        sideScroll.borderType = .noBorder
        sideScroll.autoresizingMask = [.height]
        content.addSubview(sideScroll)

        detailCard.useSheetCanvasSurface = true
        detailCard.frame = NSRect(x: sideW, y: 12, width: W - sideW - 12, height: H - 24)
        detailCard.autoresizingMask = [.width, .height]
        detailCard.layoutSubtreeIfNeeded()
        content.addSubview(detailCard)

        detailContainer.frame = detailCard.contentContainer.bounds
        detailContainer.autoresizingMask = [.width, .height]
        detailCard.contentContainer.addSubview(detailContainer)

        bodyScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBodyScrollChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: bodyScroll.contentView
        )
        shortcutsScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutsScrollChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: shortcutsScroll.contentView
        )

        sidebarTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        sidebarTitleLabel.font = DesignTokens.fontSmall(11.5)
        sidebarTitleLabel.textColor = theme.inkTertiary
        detailCard.applyTheme()
        DesignTokens.refreshFonts(in: shortcutSearchField)
        sideScroll.applyThemeToScrollers()
        bodyScroll.applyThemeToScrollers()
        shortcutsScroll.applyThemeToScrollers()
        sidebarTable.reloadData()
        showCategory(selectedCategory)
    }

    public func selectCategory(_ index: Int) {
        showCategory(index)
    }

    public func showCategory(_ index: Int, preserveScroll: Bool? = nil) {
        stopShortcutRecording()
        let clamped = max(0, min(categories.count - 1, index))
        let shouldPreserveScroll = preserveScroll ?? (clamped == selectedCategory && clamped != 5 && !bodyDoc.subviews.isEmpty)
        let savedScrollOrigin = shouldPreserveScroll ? bodyScroll.contentView.bounds.origin : .zero
        selectedCategory = clamped
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            UserDefaults.standard.set(clamped, forKey: Self.lastCategoryDefaultsKey)
        }
        if let catName = categories[safe: clamped] {
            window?.title = "\(catName) — Gotoo 设置"
        }
        if sidebarTable.selectedRow != clamped {
            sidebarTable.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        }
        for r in 0..<categories.count {
            if let cell = sidebarTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? PrefsSidebarCell {
                cell.configure(title: categories[r], symbol: categorySymbols[r], selected: r == clamped)
            }
        }

        clearTransientRefs()
        detailContainer.subviews.forEach { $0.removeFromSuperview() }
        bodyDoc.subviews.forEach { $0.removeFromSuperview() }

        let theme = AppState.shared.resolvedTheme
        let settings = AppState.shared.settings
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }

        let W = detailContainer.bounds.width
        let H = detailContainer.bounds.height

        // 固定顶部页头
        let headerH: CGFloat = 68
        headerTitleLabel.stringValue = categories[safe: clamped] ?? ""
        headerTitleLabel.font = DesignTokens.fontTitle(16.5)
        headerTitleLabel.textColor = theme.inkPrimary
        headerTitleLabel.frame = NSRect(x: 24, y: H - 36, width: W - 48, height: 22)
        headerTitleLabel.autoresizingMask = [.width, .minYMargin]

        headerSubtitleLabel.stringValue = categorySubtitles[safe: clamped] ?? ""
        headerSubtitleLabel.font = DesignTokens.fontSmall(11.5)
        headerSubtitleLabel.textColor = theme.inkSecondary
        headerSubtitleLabel.lineBreakMode = .byTruncatingTail
        headerSubtitleLabel.frame = NSRect(x: 24, y: H - 56, width: W - 48, height: 16)
        headerSubtitleLabel.autoresizingMask = [.width, .minYMargin]

        headerHairline.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        headerHairline.frame = NSRect(x: 24, y: H - headerH, width: W - 48, height: 0.5)
        headerHairline.autoresizingMask = [.width, .minYMargin]

        detailContainer.addSubview(headerTitleLabel)
        detailContainer.addSubview(headerSubtitleLabel)
        detailContainer.addSubview(headerHairline)

        if clamped == 5 {
            buildShortcutsPage(in: detailContainer, width: W, topY: H - headerH - 12, theme: theme)
            return
        }

        bodyScroll.frame = NSRect(x: 0, y: 10, width: W, height: max(80, H - headerH - 12))
        bodyScroll.autoresizingMask = [.width, .height]
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.hasVerticalScroller = true
        if bodyScroll.documentView !== bodyDoc {
            bodyScroll.documentView = bodyDoc
        }
        detailContainer.addSubview(bodyScroll)

        bodyBottomFade.baseColor = theme.surfaceBackground
        bodyBottomFade.frame = NSRect(x: 1, y: 10, width: max(0, W - 2), height: 14)
        bodyBottomFade.autoresizingMask = [.width, .maxYMargin]
        detailContainer.addSubview(bodyBottomFade)

        let docW = W
        let contentTop: CGFloat = 14
        let nextY: CGFloat
        switch clamped {
        case 0:
            nextY = buildAppearancePage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case 1:
            nextY = buildBrowsingPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case 2:
            nextY = buildBehaviorPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case 3:
            nextY = buildLocationsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        default:
            nextY = buildAIPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        }

        bodyDocContentHeight = nextY + 24
        bodyDoc.frame = NSRect(x: 0, y: 0, width: docW, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
        bodyScroll.layoutSubtreeIfNeeded()
        if shouldPreserveScroll {
            let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
            let targetY = max(0, min(savedScrollOrigin.y, maxScrollY))
            bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        } else {
            bodyScroll.contentView.scroll(to: .zero)
        }
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        updateBodyBottomFade()
    }

    private func clearTransientRefs() {
        fontPickerButtons.forEach { $0.closePopover() }
        fontPickerButtons.removeAll()
        hiddenPatternsDebounce?.cancel()
        hiddenPatternsDebounce = nil
        customTerminalCommandDebounce?.cancel()
        customTerminalCommandDebounce = nil
        aiIgnoreDebounce?.cancel()
        aiIgnoreDebounce = nil
        hiddenPatternsField = nil
        customTerminalCommandField = nil
        ollamaURLField = nil
        ollamaModelField = nil
        cloudURLField = nil
        cloudModelField = nil
        cloudKeyField = nil
        customIgnoreField = nil
        engineStatusLabel = nil
        indexStatusLabel = nil
        mcpStatusLabel = nil
        defaultFileManagerStatusLabel = nil
        setDefaultFileManagerBtn = nil
        restoreFinderDefaultBtn = nil
        lastRenderedDefaultFileManagerStatus = nil
    }

    // MARK: - 页签 0：外观与主题

    private func buildAppearancePage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("主题预设", to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 5 主题微缩色卡组
        let groupBox = makeGroupBox(x: cardX, y: y, width: cardW, theme: theme)
        let pad: CGFloat = 12
        let gap: CGFloat = 10
        let presets = ThemePreset.allCases
        let swatchW = floor((cardW - pad * 2 - gap * CGFloat(presets.count - 1)) / CGFloat(presets.count))
        let swatchH: CGFloat = 68

        for (idx, preset) in presets.enumerated() {
            let sx = pad + CGFloat(idx) * (swatchW + gap)
            let isSelected = (preset == settings.themePreset)
            let swatch = ThemeSwatchButton(
                preset: preset,
                appearanceMode: settings.appearanceMode,
                isSelected: isSelected
            ) { [weak self] picked in
                AppState.shared.applyTheme(preset: picked)
                self?.applyTheme()
            }
            swatch.frame = NSRect(x: sx, y: pad, width: swatchW, height: swatchH)
            groupBox.addSubview(swatch)
        }

        let subtitleLbl = NSTextField(labelWithString: "\(settings.themePreset.rawValue)：\(settings.themePreset.subtitle)")
        subtitleLbl.font = DesignTokens.fontSmall(11)
        subtitleLbl.textColor = theme.inkSecondary
        subtitleLbl.lineBreakMode = .byTruncatingTail
        subtitleLbl.frame = NSRect(x: pad, y: pad + swatchH + 10, width: cardW - pad * 2, height: 15)
        groupBox.addSubview(subtitleLbl)

        let boxH = pad * 2 + swatchH + 28
        groupBox.frame.size.height = boxH
        doc.addSubview(groupBox)
        y += boxH + 16

        y = addSectionHeading("外观与材质", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .segmented(
                title: "外观模式",
                subtitle: "浅色、深色或自动跟随 macOS 系统外观",
                titles: AppearanceMode.allCases.map(\.rawValue),
                selectedIndex: AppearanceMode.allCases.firstIndex(of: settings.appearanceMode) ?? 0
            ) { [weak self] idx in
                guard let a = AppearanceMode.allCases[safe: idx] else { return }
                AppState.shared.applyTheme(appearance: a)
                self?.applyTheme()
            },
            .toggle(
                title: "浮层毛玻璃质感",
                subtitle: "命令面板与审批浮层使用自适应半透明材质（macOS 26+ 启用 Liquid Glass，低透明度自动降级）",
                isOn: settings.ai.enableLiquidGlass
            ) { _ in
                AppState.shared.updateSettings { $0.ai.enableLiquidGlass.toggle() }
                AppState.shared.applyTheme(preset: AppState.shared.settings.themePreset)
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("字体自定义", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let uiFontMissing = !settings.uiFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.uiFontFamily)
        let termFontMissing = !settings.terminalFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.terminalFontFamily)
        let uiFontSubtitle = uiFontMissing
            ? "所选字体「\(settings.uiFontFamily)」未安装，已自动回退系统默认字体"
            : "应用于列表、侧栏、标签栏、弹窗与提示的界面显示字体"
        let termFontSubtitle = termFontMissing
            ? "所选字体「\(settings.terminalFontFamily)」未安装，已自动回退系统默认等宽字体"
            : "应用于内置终端与代码预览；默认筛选等宽字体，支持切换全部系统字体"

        y = addSettingGroup([
            makeFontPickerRow(
                mode: .ui,
                selectedFamily: settings.uiFontFamily,
                title: "界面字体",
                subtitle: uiFontSubtitle,
                subtitleHighlightedWarning: uiFontMissing
            ) { [weak self] picked in
                AppState.shared.applyUIFontFamily(picked)
                self?.applyTheme()
            },
            makeFontPreviewRow(
                mode: .ui,
                familyName: settings.uiFontFamily,
                fontSize: 12.5
            ),
            makeFontPickerRow(
                mode: .terminal,
                selectedFamily: settings.terminalFontFamily,
                title: "终端字体",
                subtitle: termFontSubtitle,
                subtitleHighlightedWarning: termFontMissing
            ) { [weak self] picked in
                AppState.shared.applyTerminalFontFamily(picked)
                self?.showCategory(0, preserveScroll: true)
            },
            makeFontPreviewRow(
                mode: .terminal,
                familyName: settings.terminalFontFamily,
                fontSize: CGFloat(settings.embeddedTerminalFontSize)
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("位置高亮与侧栏分组", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .segmented(
                title: "外接与云端窗格高亮",
                subtitle: "为已着色外接卷、云盘或远程服务器窗格显示位置指示边界",
                titles: LocationIndicationMode.allCases.map(\.rawValue),
                selectedIndex: LocationIndicationMode.allCases.firstIndex(of: settings.locationIndicationMode) ?? 1
            ) { idx in
                guard let m = LocationIndicationMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.locationIndicationMode = m }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .segmented(
                title: "磁盘与云盘空间展示",
                subtitle: "控制侧栏磁盘卷与云盘账号旁边的容量可视化样式",
                titles: VolumeSpaceDisplayMode.allCases.map(\.rawValue),
                selectedIndex: VolumeSpaceDisplayMode.allCases.firstIndex(of: settings.volumeSpaceDisplay) ?? 0
            ) { idx in
                guard let m = VolumeSpaceDisplayMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.volumeSpaceDisplay = m }
                AppState.shared.rebuildSidebarNodes()
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(title: "在侧栏显示「云端存储」分组", subtitle: nil, isOn: settings.showCloudLocations) { _ in
                AppState.shared.updateSettings { $0.showCloudLocations.toggle() }
                AppState.shared.rebuildSidebarNodes()
            },
            .toggle(title: "在侧栏显示「磁盘卷」分组", subtitle: nil, isOn: settings.showVolumesSection) { _ in
                AppState.shared.updateSettings { $0.showVolumesSection.toggle() }
                AppState.shared.rebuildSidebarNodes()
            },
            .toggle(title: "在侧栏显示「远程服务器」分组", subtitle: nil, isOn: settings.showRemoteLocations) { _ in
                AppState.shared.updateSettings { $0.showRemoteLocations.toggle() }
                AppState.shared.rebuildSidebarNodes()
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件规则着色（仅列表视图）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var colorRows: [SettingRow] = [
            .toggle(
                title: "按规则为文件和文件夹着色",
                subtitle: "依据扩展名、大小或近期修改自动施加文本与背景色调",
                isOn: settings.fileColoringEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringEnabled.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(
                title: "选中项目时忽略自定义着色",
                subtitle: "高亮选中行时恢复标准高对比文字，避免背景混色干扰",
                isOn: settings.fileColoringIgnoreSelected
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringIgnoreSelected.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
        ]
        for rule in settings.fileColorRules {
            let descParts: [String] = [
                rule.extensions.isEmpty ? nil : "扩展名: " + rule.extensions.joined(separator: ", "),
                rule.namePattern.isEmpty ? nil : "名称: \(rule.namePattern)",
                rule.minSizeBytes.map { "≥ \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))" },
                rule.maxModifiedAgeHours.map { "近 \(Int($0)) 小时内修改" },
            ].compactMap { $0 }
            let ruleSub = descParts.isEmpty ? rule.target.rawValue : "\(rule.target.rawValue) · \(descParts.joined(separator: " · "))"
            let ruleID = rule.id
            colorRows.append(.customView(height: 46) { [weak self] rowView, rowW, t in
                self?.populateManageRow(
                    in: rowView,
                    width: rowW,
                    height: 46,
                    title: rule.name,
                    subtitle: ruleSub,
                    swatchHex: rule.textColorHex ?? rule.backgroundColorHex,
                    deleteKey: "color:\(ruleID.uuidString)",
                    isOn: rule.isEnabled,
                    onToggle: { on in
                        AppState.shared.updateSettings { s in
                            if let idx = s.fileColorRules.firstIndex(where: { $0.id == ruleID }) {
                                s.fileColorRules[idx].isEnabled = on
                            }
                        }
                        AppState.shared.applyDensity(AppState.shared.settings.density)
                    },
                    theme: t
                )
            })
        }

        let extAddField = GotooCapsuleTextField()
        extAddField.font = DesignTokens.fontMonoDigits(11.5)
        extAddField.placeholderString = "快速新增扩展名规则，例如: log, md, csv"
        self.newColorRuleExtField = extAddField

        let addColorRuleBtn = GotooPillButton(title: "添加规则", style: .accent)
        addColorRuleBtn.controlSize = .small
        addColorRuleBtn.target = self
        addColorRuleBtn.action = #selector(addColorRuleClicked)

        let resetColorRulesBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetColorRulesBtn.controlSize = .small
        resetColorRulesBtn.target = self
        resetColorRulesBtn.action = #selector(resetColorRulesClicked)

        colorRows.append(.customView(height: 44) { rowView, rowW, _ in
            resetColorRulesBtn.frame = NSRect(x: rowW - 14 - 72, y: 9, width: 72, height: 26)
            addColorRuleBtn.frame = NSRect(x: rowW - 14 - 72 - 8 - 72, y: 9, width: 72, height: 26)
            extAddField.frame = NSRect(x: 14, y: 8, width: max(120, rowW - 14 - 72 - 8 - 72 - 10 - 14), height: 28)
            rowView.addSubview(extAddField)
            rowView.addSubview(addColorRuleBtn)
            rowView.addSubview(resetColorRulesBtn)
        })
        y = addSettingGroup(colorRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签 1：浏览与密度

    private func buildBrowsingPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("默认视图与节奏", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .segmented(
                title: "新建标签/窗格默认视图",
                subtitle: "控制打开新标签页或分屏新增窗格时的初始展示形态",
                titles: ViewMode.allCases.map(\.rawValue),
                selectedIndex: ViewMode.allCases.firstIndex(of: settings.defaultViewMode) ?? 0
            ) { idx in
                guard let mode = ViewMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.defaultViewMode = mode }
            },
            .segmented(
                title: "列表与侧栏密度",
                subtitle: "紧凑适合信息密集浏览，宽松提供更大点击热区",
                titles: DensityMode.allCases.map(\.rawValue),
                selectedIndex: DensityMode.allCases.firstIndex(of: settings.density) ?? 1
            ) { idx in
                guard let d = DensityMode.allCases[safe: idx] else { return }
                AppState.shared.applyDensity(d)
            },
            .segmented(
                title: "界面动效档位",
                subtitle: "影响侧栏折叠与呼吸指示灯；若开启系统减弱动态效果则自动停用",
                titles: MotionSpeed.allCases.map(\.rawValue),
                selectedIndex: MotionSpeed.allCases.firstIndex(of: settings.motionSpeed) ?? 0
            ) { idx in
                guard let m = MotionSpeed.allCases[safe: idx] else { return }
                AppState.shared.applyMotionSpeed(m)
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("排序与分组", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearSavedSortBtn = GotooPillButton(title: "清除全部目录记忆", style: .neutral)
        clearSavedSortBtn.controlSize = .small
        clearSavedSortBtn.isEnabled = !settings.folderSortPreferences.isEmpty
        clearSavedSortBtn.target = self
        clearSavedSortBtn.action = #selector(clearFolderSortPreferencesClicked)

        y = addSettingGroup([
            .popup(
                title: "全局默认排序方式",
                subtitle: "未单独设置过排序的目录将默认按此维度排列",
                items: SortKey.allCases.map(\.rawValue),
                selectedIndex: SortKey.allCases.firstIndex(of: settings.defaultSortKey) ?? 0
            ) { [weak self] idx, _ in
                guard let key = SortKey.allCases[safe: idx] else { return }
                AppState.shared.updateSettings {
                    $0.defaultSortKey = key
                    $0.defaultSortAscending = key.defaultAscending
                }
                AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                self?.showCategory(1)
            },
            .segmented(
                title: "默认排序方向",
                subtitle: "设置全局默认排序的升序或降序",
                titles: [settings.defaultSortKey.ascendingLabel, settings.defaultSortKey.descendingLabel],
                selectedIndex: settings.defaultSortAscending ? 0 : 1
            ) { idx in
                AppState.shared.updateSettings { $0.defaultSortAscending = (idx == 0) }
                AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
            },
            .popup(
                title: "全局默认分组",
                subtitle: "列表、图标与分栏视图的默认分段方式",
                items: GroupByKey.allCases.map(\.rawValue),
                selectedIndex: GroupByKey.allCases.firstIndex(of: settings.defaultGroupBy) ?? 0
            ) { idx, _ in
                guard let grp = GroupByKey.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.defaultGroupBy = grp }
                AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
            },
            .segmented(
                title: "文件夹排序位置",
                subtitle: "控制文件夹与普通文件的相对排位（不含 .app 等包文件）",
                titles: FolderPlacement.allCases.map(\.rawValue),
                selectedIndex: FolderPlacement.allCases.firstIndex(of: settings.folderPlacement) ?? 0
            ) { idx in
                guard let fp = FolderPlacement.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.folderPlacement = fp }
                AppState.shared.notifySortSettingsChanged()
            },
            .toggle(
                title: "按文件夹记住独立排序",
                subtitle: "为不同目录（如「下载」）分别保存排序字段、方向与分组",
                isOn: settings.rememberFolderSort
            ) { _ in
                AppState.shared.updateSettings { $0.rememberFolderSort.toggle() }
            },
            .action(
                title: "已记住的目录排序",
                subtitle: settings.folderSortPreferences.isEmpty
                    ? "当前尚未保存任何目录的独立排序偏好"
                    : "已记住 \(settings.folderSortPreferences.count) 个目录的独立排序设置",
                buttons: [clearSavedSortBtn]
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件列表与窗格栏", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .toggle(title: "始终显示隐藏文件 (⇧⌘.)", subtitle: "显示以点号开头及自定义隐藏模式匹配的文件", isOn: settings.showHiddenFiles) { _ in
                AppState.shared.toggleShowHiddenFiles()
            },
            .toggle(title: "显示文件扩展名", subtitle: "在列表中完整呈现 .swift、.pdf、.png 等后缀", isOn: settings.showFileExtensions) { _ in
                AppState.shared.updateSettings { $0.showFileExtensions.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(title: "窄窗格自动隐藏次要信息列", subtitle: "四分屏或窄窗口时保留名称与大小，防止列头互相挤压", isOn: settings.autoCloseListColumns) { _ in
                AppState.shared.updateSettings { $0.autoCloseListColumns.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(title: "单窗格模式下也显示窗格顶栏", subtitle: "始终显示当前窗格导航与快捷互传控制按钮", isOn: settings.alwaysShowPaneHeaders) { _ in
                AppState.shared.updateSettings { $0.alwaysShowPaneHeaders.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签 2：文件行为

    private func buildBehaviorPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading("系统集成与默认文件管理", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let fmStatus = defaultFileManagerService.currentStatus()
        self.lastRenderedDefaultFileManagerStatus = fmStatus
        let fmStatusLbl = NSTextField(labelWithString: fmStatus.summaryText)
        fmStatusLbl.font = DesignTokens.fontSmall(11)
        fmStatusLbl.textColor = fmStatus.isGotooDefault ? theme.accent : theme.inkTertiary
        fmStatusLbl.lineBreakMode = .byTruncatingTail
        self.defaultFileManagerStatusLabel = fmStatusLbl

        let setDefaultBtn = GotooPillButton(
            title: fmStatus.isPartiallyGotoo ? "重新设为默认" : "设为默认",
            symbol: "checkmark.seal",
            style: .accent
        )
        setDefaultBtn.controlSize = .small
        setDefaultBtn.toolTip = "将 Gotoo 设为全局 NSFileViewer 与文件夹 (public.folder) 默认打开方式"
        setDefaultBtn.target = self
        setDefaultBtn.action = #selector(setAsDefaultFileManagerClicked)
        setDefaultBtn.isEnabled = !isUpdatingDefaultFileManager
        self.setDefaultFileManagerBtn = setDefaultBtn

        let restoreFinderBtn = GotooPillButton(
            title: "恢复访达",
            symbol: "arrow.uturn.backward",
            style: .neutral
        )
        restoreFinderBtn.controlSize = .small
        restoreFinderBtn.toolTip = "清除全局 NSFileViewer 并将文件夹 (public.folder) 默认打开方式恢复为访达"
        restoreFinderBtn.target = self
        restoreFinderBtn.action = #selector(restoreFinderDefaultClicked)
        restoreFinderBtn.isEnabled = !isUpdatingDefaultFileManager
        self.restoreFinderDefaultBtn = restoreFinderBtn

        let fmButtons: [GotooPillButton]
        if fmStatus.isGotooDefault {
            fmButtons = [restoreFinderBtn]
        } else if fmStatus.isPartiallyGotoo || !fmStatus.isFinderDefault {
            fmButtons = [setDefaultBtn, restoreFinderBtn]
        } else {
            fmButtons = [setDefaultBtn]
        }

        y = addSettingGroup([
            .statusAction(title: "设为默认文件管理 App", statusLabel: fmStatusLbl, buttons: fmButtons),
            .info(
                title: "生效范围与提示",
                subtitle: "同步配置全局 NSFileViewer 与文件夹 (public.folder) 默认打开方式；部分已运行应用重启后生效",
                valueText: fmStatus.badgeText
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("操作与冲突策略", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .toggle(title: "删除到废纸篓前弹窗确认", subtitle: "防止误触快捷键直接移除文件", isOn: settings.confirmDelete) { _ in
                AppState.shared.updateSettings { $0.confirmDelete.toggle() }
            },
            .toggle(title: "同磁盘拖拽移动，跨磁盘拖拽复制", subtitle: "拖拽期间按住 ⌥ 可临时强制执行复制", isOn: settings.sameVolumeMove) { _ in
                AppState.shared.updateSettings { $0.sameVolumeMove.toggle() }
            },
            .segmented(
                title: "同名文件冲突处理",
                subtitle: "复制或移动遇到同名目标时的默认响应策略",
                titles: ConflictPolicyOption.allCases.map(\.rawValue),
                selectedIndex: ConflictPolicyOption.allCases.firstIndex(of: settings.defaultConflictPolicy) ?? 0
            ) { idx in
                guard let c = ConflictPolicyOption.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.defaultConflictPolicy = c }
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("安装包自动安装（DMG / ZIP / App）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .toggle(
                title: "自动打开安装包并复制到「应用程序」",
                subtitle: "监控目录收到新 .dmg 安装包时自动挂载并将 .app 复制到 /Applications（右键手动安装始终可用）",
                isOn: settings.autoInstallAppPackages
            ) { _ in
                AppState.shared.updateSettings { $0.autoInstallAppPackages.toggle() }
            },
            .toggle(
                title: "安装完成后自动推出临时挂载磁盘",
                subtitle: "从 .dmg 复制应用到「应用程序」后自动安全卸载对应的磁盘镜像",
                isOn: settings.autoEjectAfterAppInstall
            ) { _ in
                AppState.shared.updateSettings { $0.autoEjectAfterAppInstall.toggle() }
            },
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("暂存架自动化", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let defaultDownloadsStdPath = AutoStashService.defaultWatchDirectory.standardizedFileURL.path
        let addAutoStashDirBtn = GotooPillButton(title: "新增目录…", symbol: "plus", style: .neutral)
        addAutoStashDirBtn.font = DesignTokens.fontSmall(11.5)
        addAutoStashDirBtn.cornerRadius = 7
        addAutoStashDirBtn.horizontalPadding = 10
        addAutoStashDirBtn.verticalPadding = 3
        addAutoStashDirBtn.toolTip = "在默认下载目录基础上新增其他监控目录"
        addAutoStashDirBtn.target = self
        addAutoStashDirBtn.action = #selector(addAutoStashDirectoryClicked)

        var autoStashDirButtons: [GotooPillButton] = [addAutoStashDirBtn]
        if !settings.autoStashDirectories.isEmpty {
            let resetAutoStashBtn = GotooPillButton(title: "恢复默认", style: .neutral)
            resetAutoStashBtn.font = DesignTokens.fontSmall(11.5)
            resetAutoStashBtn.cornerRadius = 7
            resetAutoStashBtn.horizontalPadding = 10
            resetAutoStashBtn.verticalPadding = 3
            resetAutoStashBtn.toolTip = "恢复为默认监控下载目录 (~/Downloads)"
            resetAutoStashBtn.target = self
            resetAutoStashBtn.action = #selector(resetAutoStashDirectoriesClicked)
            autoStashDirButtons.append(resetAutoStashBtn)
        }

        let hideSecondsOptions = [3, 5, 10, 0]
        let hideSecondsTitles = ["3 秒", "5 秒", "10 秒", "不自动隐藏"]
        let selectedHideIdx = hideSecondsOptions.firstIndex(of: settings.stashAutoHideSeconds) ?? 1

        let expireMinuteOptions = [15, 30, 60, 0]
        let expireMinuteTitles = ["15 分钟", "30 分钟", "60 分钟", "不自动移出"]
        let selectedExpireIdx = expireMinuteOptions.firstIndex(of: settings.stashAutoExpireMinutes) ?? 1

        var autoStashRows: [SettingRow] = [
            .toggle(
                title: "下载目录新内容自动进入暂存架",
                subtitle: "默认监控下载目录，自动过滤下载中临时文件，就绪后自动弹出暂存架",
                isOn: settings.autoStashNewItems
            ) { _ in
                AppState.shared.updateSettings { $0.autoStashNewItems.toggle() }
            },
            .segmented(
                title: "自动弹出后隐藏倒计时",
                subtitle: "鼠标停留在暂存架时暂停计数，任意操作后固定显示",
                titles: hideSecondsTitles,
                selectedIndex: selectedHideIdx
            ) { idx in
                let sec = hideSecondsOptions[safe: idx] ?? 5
                AppState.shared.updateSettings { $0.stashAutoHideSeconds = sec }
            },
            .segmented(
                title: "无操作自动移出时长",
                subtitle: "超时未处理的项目将自动移出暂存架（仅清理暂存列表，不删除原文件）",
                titles: expireMinuteTitles,
                selectedIndex: selectedExpireIdx
            ) { idx in
                let mins = expireMinuteOptions[safe: idx] ?? 30
                AppState.shared.updateSettings { $0.stashAutoExpireMinutes = mins }
            },
            .segmented(
                title: "智能归类目标策略",
                subtitle: "「智能归类」优先建议的系统标准目录或当前目录子文件夹",
                titles: StashClassifyScope.allCases.map(\.rawValue),
                selectedIndex: StashClassifyScope.allCases.firstIndex(of: settings.stashSmartClassifyScope) ?? 0
            ) { idx in
                guard let scope = StashClassifyScope.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.stashSmartClassifyScope = scope }
            },
            .action(
                title: "监控目录",
                subtitle: settings.autoStashDirectories.isEmpty
                    ? "~/Downloads（默认）"
                    : "已监控 \(settings.autoStashDirectories.count) 个目录",
                buttons: autoStashDirButtons
            ),
        ]

        if !settings.autoStashDirectories.isEmpty {
            for dirPath in settings.autoStashDirectories {
                let expanded = (dirPath as NSString).expandingTildeInPath
                let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
                let isDefaultDownloads = (stdPath == defaultDownloadsStdPath)
                let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
                let displayTitle = isDefaultDownloads ? "\(shortPath)（默认）" : shortPath
                autoStashRows.append(.customView(height: 36) { [weak self] rowView, rowW, t in
                    let removeBtn = GotooPillButton(title: "移除", style: .destructive)
                    removeBtn.controlSize = .small
                    removeBtn.frame = NSRect(x: rowW - 14 - 52, y: floor((36 - 22) / 2), width: 52, height: 22)
                    removeBtn.identifier = NSUserInterfaceItemIdentifier("autostash:\(stdPath)")
                    removeBtn.target = self
                    removeBtn.action = #selector(self?.deleteManageItemClicked(_:))
                    rowView.addSubview(removeBtn)

                    let textW = max(100, removeBtn.frame.minX - 24)
                    self?.addRowLabelsFlipped(
                        title: displayTitle,
                        subtitle: nil,
                        in: rowView,
                        x: 14,
                        rowH: 36,
                        textW: textW,
                        theme: t
                    )
                })
            }
        }

        y = addSettingGroup(autoStashRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("任务队列与编辑器集成", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        editorChoices = QuickLaunchService.detectInstalledEditors(including: settings.customEditorApp)
        let resolvedEditorPath = settings.customEditorApp.isEmpty
            ? QuickLaunchService.defaultEditorPath()
            : (settings.customEditorApp as NSString).expandingTildeInPath
        let stdResolvedEditorPath = URL(fileURLWithPath: resolvedEditorPath).standardizedFileURL.path
        let selectedEditorIdx = editorChoices.firstIndex(where: {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdResolvedEditorPath
        }) ?? 0

        let browseEditorBtn = GotooPillButton(title: "选择应用…", symbol: "folder", style: .neutral)
        browseEditorBtn.font = DesignTokens.fontSmall(11.5)
        browseEditorBtn.cornerRadius = 7
        browseEditorBtn.horizontalPadding = 10
        browseEditorBtn.verticalPadding = 3
        browseEditorBtn.toolTip = "浏览并选择任意 .app 作为默认文本/代码编辑器"
        browseEditorBtn.target = self
        browseEditorBtn.action = #selector(browseCustomEditorClicked)

        y = addSettingGroup([
            .segmented(
                title: "传输与归档并发上限",
                subtitle: "同时运行的复制、云端传输与压缩任务数（1–6）",
                titles: (1...6).map { "\($0)" },
                selectedIndex: max(0, min(5, settings.maxConcurrentTasks - 1))
            ) { idx in
                let n = max(1, min(6, idx + 1))
                AppState.shared.updateSettings { $0.maxConcurrentTasks = n }
                TaskQueue.shared.maxConcurrent = n
            },
            .popup(
                title: "「在编辑器中打开」默认应用",
                subtitle: "右键文件或目录时快速拉起的代码/文本编辑器",
                items: editorChoices.map(\.name) + ["选择其他应用…"],
                selectedIndex: selectedEditorIdx
            ) { [weak self] idx, _ in
                guard let self else { return }
                if idx == self.editorChoices.count {
                    self.browseCustomEditorClicked()
                    return
                }
                guard let choice = self.editorChoices[safe: idx] else { return }
                AppState.shared.updateSettings { $0.customEditorApp = choice.path }
                self.showCategory(2, preserveScroll: true)
            },
            .action(
                title: "自定义编辑器应用 (.app)",
                subtitle: resolvedEditorPath,
                buttons: [browseEditorBtn]
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("终端集成与自定义", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        terminalChoices = TerminalService.installedTerminalApps(including: settings.customTerminalApp)
        let selectedTermIdx = terminalChoices.firstIndex(where: { $0.path == settings.customTerminalApp }) ?? 0
        shellChoices = TerminalService.availableShells()
        let selectedShellIdx = shellChoices.firstIndex(where: { $0.path == settings.embeddedTerminalShell }) ?? 0

        let browseTerminalBtn = GotooPillButton(title: "选择应用…", symbol: "folder", style: .neutral)
        browseTerminalBtn.font = DesignTokens.fontSmall(11.5)
        browseTerminalBtn.cornerRadius = 7
        browseTerminalBtn.horizontalPadding = 10
        browseTerminalBtn.verticalPadding = 3
        browseTerminalBtn.target = self
        browseTerminalBtn.action = #selector(browseCustomTerminalClicked)

        var termRows: [SettingRow] = [
            .segmented(
                title: "终端默认呈现方式",
                subtitle: "点击工具栏终端图标、右键或按 ⌃` 时启动的终端方式",
                titles: TerminalLaunchMode.allCases.map(\.rawValue),
                selectedIndex: TerminalLaunchMode.allCases.firstIndex(of: settings.terminalLaunchMode) ?? 0
            ) { [weak self] idx in
                guard let mode = TerminalLaunchMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.terminalLaunchMode = mode }
                AppState.shared.notifyTerminalSettingsChanged()
                self?.showCategory(2)
            },
        ]

        switch settings.terminalLaunchMode {
        case .embedded:
            let fontSizes = [11, 12, 13, 14]
            let roundedFont = Int(round(settings.embeddedTerminalFontSize))
            let selectedFontIdx = fontSizes.firstIndex(of: roundedFont) ?? 1
            termRows.append(contentsOf: [
                .popup(
                    title: "内置终端默认 Shell",
                    subtitle: "启动右栏内置终端会话时使用的登录 Shell",
                    items: shellChoices.map(\.name),
                    selectedIndex: selectedShellIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.shellChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.embeddedTerminalShell = choice.path }
                },
                .toggle(
                    title: "切换文件夹时自动跟随目录",
                    subtitle: "浏览本地文件夹且终端空闲时自动执行 cd 切换目录",
                    isOn: settings.embeddedTerminalFollowFolder
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalFollowFolder.toggle() }
                },
                makeFontPickerRow(
                    mode: .terminal,
                    selectedFamily: settings.terminalFontFamily,
                    title: "内置终端字体",
                    subtitle: "从系统已安装字体中选择，默认优先筛选等宽字体",
                    subtitleHighlightedWarning: !settings.terminalFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.terminalFontFamily)
                ) { [weak self] picked in
                    AppState.shared.applyTerminalFontFamily(picked)
                    self?.showCategory(2, preserveScroll: true)
                },
                .segmented(
                    title: "内置终端字体大小",
                    subtitle: "支持在终端内按 ⌘+ / ⌘- 实时缩放",
                    titles: fontSizes.map { "\($0) pt" },
                    selectedIndex: selectedFontIdx
                ) { idx in
                    let pt = fontSizes[safe: idx] ?? 12
                    AppState.shared.updateSettings { $0.embeddedTerminalFontSize = Double(pt) }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .popup(
                    title: "外部终端备选应用",
                    subtitle: "右键选择「在外部终端中打开」时使用的目标应用",
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: "自定义外部终端路径",
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .externalApp:
            termRows.append(contentsOf: [
                .popup(
                    title: "「在终端中打开」默认应用",
                    subtitle: "支持 Terminal / iTerm2 / Warp / Ghostty / WezTerm / Alacritty / Kitty 等",
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: "浏览其他终端应用 (.app)",
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .customCommand:
            let cmdField = GotooCapsuleTextField()
            cmdField.font = DesignTokens.fontMonoDigits(11.5)
            cmdField.placeholderString = "例如: open -na Ghostty --args --working-directory=$folder"
            cmdField.stringValue = settings.customTerminalCommand
            cmdField.onTextChanged = { [weak self] _ in
                self?.scheduleCommitCustomTerminalCommand()
            }
            cmdField.onEndEditing = { [weak self] _ in
                self?.customTerminalCommandDebounce?.cancel()
                self?.commitCustomTerminalCommand()
            }
            self.customTerminalCommandField = cmdField
            termRows.append(
                .textField(
                    title: "自定义终端命令",
                    subtitle: "支持 $folder（当前目录路径）与 $name（目录名），将在当前目录上下文执行",
                    field: cmdField
                )
            )
        }

        y = addSettingGroup(termRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("文件列表隐藏规则", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let patternsField = GotooCapsuleTextField()
        patternsField.font = DesignTokens.fontMonoDigits(11.5)
        patternsField.placeholderString = "例如: *.tmp, node_modules, .DS_Store"
        patternsField.stringValue = settings.customHiddenPatterns.joined(separator: ", ")
        patternsField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitHiddenPatterns()
        }
        patternsField.onEndEditing = { [weak self] _ in
            self?.hiddenPatternsDebounce?.cancel()
            self?.commitHiddenPatterns()
        }
        self.hiddenPatternsField = patternsField

        y = addSettingGroup([
            .textField(
                title: "自定义隐藏通配符",
                subtitle: "支持 * 与 ? 通配符，英文逗号分隔；开启「显示隐藏文件 (⇧⌘.)」时将临时全部展示",
                field: patternsField
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("新建文件模板（支持 $date(yyyy-MM-dd) 变量）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var tplRows: [SettingRow] = []
        for tpl in settings.newFileTemplates {
            let tplID = tpl.id
            let sub = tpl.makeExecutable ? "\(tpl.fileNamePattern) · 自动赋予 +x 权限" : tpl.fileNamePattern
            tplRows.append(.customView(height: 44) { [weak self] rowView, rowW, t in
                self?.populateManageRow(
                    in: rowView,
                    width: rowW,
                    height: 44,
                    title: tpl.name,
                    subtitle: sub,
                    swatchHex: nil,
                    deleteKey: "tpl:\(tplID.uuidString)",
                    isOn: tpl.isEnabled,
                    onToggle: { on in
                        AppState.shared.updateSettings { s in
                            if let idx = s.newFileTemplates.firstIndex(where: { $0.id == tplID }) {
                                s.newFileTemplates[idx].isEnabled = on
                            }
                        }
                    },
                    theme: t
                )
            })
        }
        let tplField = GotooCapsuleTextField()
        tplField.font = DesignTokens.fontMonoDigits(11.5)
        tplField.placeholderString = "例如: 周报_$date(yyyy-MM-dd).md"
        self.newTemplatePatternField = tplField
        let addTplBtn = GotooPillButton(title: "添加模板", style: .accent)
        addTplBtn.controlSize = .small
        addTplBtn.target = self
        addTplBtn.action = #selector(addTemplateClicked)
        let resetTplBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetTplBtn.controlSize = .small
        resetTplBtn.target = self
        resetTplBtn.action = #selector(resetTemplatesClicked)
        tplRows.append(.customView(height: 44) { rowView, rowW, _ in
            resetTplBtn.frame = NSRect(x: rowW - 14 - 72, y: 9, width: 72, height: 26)
            addTplBtn.frame = NSRect(x: rowW - 14 - 72 - 8 - 72, y: 9, width: 72, height: 26)
            tplField.frame = NSRect(x: 14, y: 8, width: max(120, rowW - 14 - 72 - 8 - 72 - 10 - 14), height: 28)
            rowView.addSubview(tplField)
            rowView.addSubview(addTplBtn)
            rowView.addSubview(resetTplBtn)
        })
        y = addSettingGroup(tplRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("快捷启动项（支持 $folder / $file / $stash_items 变量）", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        var qlRows: [SettingRow] = []
        for item in settings.quickLaunchItems {
            let itemID = item.id
            qlRows.append(.customView(height: 44) { [weak self] rowView, rowW, t in
                self?.populateManageRow(
                    in: rowView,
                    width: rowW,
                    height: 44,
                    title: item.name,
                    subtitle: "\(item.kind.rawValue) · \(item.target)",
                    swatchHex: nil,
                    deleteKey: "ql:\(itemID.uuidString)",
                    isOn: item.isEnabled,
                    onToggle: { on in
                        AppState.shared.updateSettings { s in
                            if let idx = s.quickLaunchItems.firstIndex(where: { $0.id == itemID }) {
                                s.quickLaunchItems[idx].isEnabled = on
                            }
                        }
                    },
                    theme: t
                )
            })
        }
        let qlNameField = GotooCapsuleTextField()
        qlNameField.placeholderString = "显示名称，如：Git 状态 / 预览脚本"
        self.newQuickLaunchNameField = qlNameField
        let qlTargetField = GotooCapsuleTextField()
        qlTargetField.font = DesignTokens.fontMonoDigits(11.5)
        qlTargetField.placeholderString = "命令或应用路径，如：open -a Fork $folder"
        self.newQuickLaunchTargetField = qlTargetField
        let qlKindSeg = GotooSegmentedPill(titles: [QuickLaunchKind.shellCommand.rawValue, QuickLaunchKind.application.rawValue])
        qlKindSeg.selectedIndex = (newQuickLaunchKind == .application) ? 1 : 0
        qlKindSeg.onSelect = { [weak self] idx in
            self?.newQuickLaunchKind = (idx == 1) ? .application : .shellCommand
        }
        let addQLBtn = GotooPillButton(title: "添加启动项", style: .accent)
        addQLBtn.controlSize = .small
        addQLBtn.target = self
        addQLBtn.action = #selector(addQuickLaunchClicked)
        qlRows.append(.customView(height: 78) { rowView, rowW, _ in
            qlKindSeg.frame = NSRect(x: rowW - 14 - 116, y: 8, width: 116, height: 26)
            qlNameField.frame = NSRect(x: 14, y: 7, width: max(120, rowW - 14 - 116 - 10 - 14), height: 28)
            addQLBtn.frame = NSRect(x: rowW - 14 - 86, y: 42, width: 86, height: 26)
            qlTargetField.frame = NSRect(x: 14, y: 41, width: max(120, rowW - 14 - 86 - 10 - 14), height: 28)
            rowView.addSubview(qlNameField)
            rowView.addSubview(qlKindSeg)
            rowView.addSubview(qlTargetField)
            rowView.addSubview(addQLBtn)
        })
        y = addSettingGroup(qlRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签 3：位置与工作区

    private func buildLocationsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        let gCount = settings.cloudAccounts.filter { $0.provider == .googleDrive }.count
        let pCount = settings.cloudAccounts.filter { $0.provider == .cloud123 }.count
        let cloudSub: String
        if settings.cloudAccounts.isEmpty {
            cloudSub = "尚未接入云盘 · 支持 Google Drive 与 123云盘（钥匙串存储）"
        } else {
            let names = settings.cloudAccounts.prefix(3).map(\.displayName).joined(separator: "、")
            cloudSub = "已接入 \(settings.cloudAccounts.count) 个账号（Google Drive \(gCount) · 123云盘 \(pCount)）：\(names)"
        }

        let cloudBtn = GotooPillButton(title: "连接 / 管理云盘…", symbol: "icloud.and.arrow.up", style: .neutral)
        cloudBtn.controlSize = .small
        cloudBtn.target = self
        cloudBtn.action = #selector(openCloudDriveManagerClicked)

        let srvSub = settings.savedServers.isEmpty
            ? "支持 SFTP（含 ~/.ssh 私钥权限自检）与 WebDAV / HTTPS"
            : "已保存 \(settings.savedServers.count) 台服务器配置，密码仅存系统钥匙串"
        let srvBtn = GotooPillButton(title: "连接服务器…", symbol: "server.rack", style: .neutral)
        srvBtn.controlSize = .small
        srvBtn.target = self
        srvBtn.action = #selector(openConnectServerClicked)

        y = addSectionHeading("云端存储与远程连接", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup([
            .action(title: "云端网盘账号", subtitle: cloudSub, buttons: [cloudBtn]),
            .action(title: "远程文件服务器", subtitle: srvSub, buttons: [srvBtn]),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("工作区、书签与历史", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearRecentsBtn = GotooPillButton(title: "清空最近访问", style: .neutral)
        clearRecentsBtn.controlSize = .small
        clearRecentsBtn.isEnabled = !settings.recentLocations.isEmpty
        clearRecentsBtn.target = self
        clearRecentsBtn.action = #selector(clearRecentLocationsClicked)

        y = addSettingGroup([
            .info(
                title: "工作区与标签页组",
                subtitle: "已保存工作区 \(settings.workspaces.count) 个 · 标签页组 \(settings.tabGroups.count) 个 · 侧栏书签 \(settings.bookmarks.count) 个",
                valueText: "\(settings.workspaces.count + settings.bookmarks.count + settings.tabGroups.count) 项"
            ),
            .action(
                title: "最近访问历史",
                subtitle: "当前记录了 \(settings.recentLocations.count) 个常用路径（最多保留 12 条）",
                buttons: [clearRecentsBtn]
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("配置备份与迁移", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let exportBtn = GotooPillButton(title: "导出备份…", symbol: "square.and.arrow.up", style: .neutral)
        exportBtn.controlSize = .small
        exportBtn.target = self
        exportBtn.action = #selector(exportSettings)

        let importBtn = GotooPillButton(title: "从备份恢复…", symbol: "square.and.arrow.down", style: .neutral)
        importBtn.controlSize = .small
        importBtn.target = self
        importBtn.action = #selector(importSettings)

        y = addSettingGroup([
            .action(
                title: "JSON 配置档案",
                subtitle: "导出或恢复外观、快捷键与规则（密钥存钥匙串，不写入备份）",
                buttons: [importBtn, exportBtn]
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签 4：AI 与隐私（迭代优化版）

    private func buildAIPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let isHybrid = (settings.ai.privacyMode == .hybridOptIn)
        let showsOllamaConfig = (settings.ai.providerPreference == .auto || settings.ai.providerPreference == .localOpenAICompatible)

        y = addSectionHeading("隐私边界与推理路由", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let privacyHint = isHybrid
            ? "允许将用户授权目录的脱敏文件摘要发送至下方的自定义云端接口（敏感文件仍严格拦截）"
            : "严格本地：内容、OCR 与向量仅在本机处理，禁止出站请求"
        let probeBtn = GotooPillButton(title: "检测引擎", symbol: "cpu", style: .neutral)
        probeBtn.controlSize = .small
        probeBtn.target = self
        probeBtn.action = #selector(probeEnginesClicked)

        let engLbl = NSTextField(labelWithString: "点击右侧按钮实时检测 Apple 端侧智能与本地 Ollama 可用性")
        engLbl.font = DesignTokens.fontSmall(11)
        engLbl.textColor = theme.inkTertiary
        engLbl.lineBreakMode = .byTruncatingTail
        self.engineStatusLabel = engLbl

        let providerLabels = AIProviderPreference.allCases.map(Self.providerDisplayLabel(for:))

        y = addSettingGroup([
            .segmented(
                title: "隐私路由边界",
                subtitle: privacyHint,
                titles: ["仅限本地", "允许授权云端"],
                selectedIndex: isHybrid ? 1 : 0
            ) { [weak self] idx in
                let mode: AIPrivacyMode = (idx == 1) ? .hybridOptIn : .strictLocal
                AppState.shared.updateSettings { $0.ai.privacyMode = mode }
                self?.showCategory(4)
            },
            .popup(
                title: "规划推理引擎",
                subtitle: "决定 ⌘K 意图规划与语义重命名的优先调用顺序",
                items: providerLabels,
                selectedIndex: AIProviderPreference.allCases.firstIndex(of: settings.ai.providerPreference) ?? 0
            ) { [weak self] idx, _ in
                guard let pref = AIProviderPreference.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.ai.providerPreference = pref }
                self?.showCategory(4)
            },
            .statusAction(title: "当前引擎探测", statusLabel: engLbl, buttons: [probeBtn]),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        if showsOllamaConfig {
            y = addSectionHeading("本地模型服务 (Ollama / MLX)", to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let urlField = GotooCapsuleTextField()
            urlField.font = DesignTokens.fontMonoDigits(11.5)
            urlField.stringValue = settings.ai.ollamaBaseURL
            urlField.placeholderString = "http://127.0.0.1:11434/v1"
            urlField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            urlField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.ollamaURLField = urlField

            let modelField = GotooCapsuleTextField()
            modelField.font = DesignTokens.fontMonoDigits(11.5)
            modelField.stringValue = settings.ai.ollamaModel
            modelField.placeholderString = "qwen2.5:7b"
            modelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            modelField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.ollamaModelField = modelField

            y = addSettingGroup([
                .textField(title: "OpenAI 兼容端点", subtitle: nil, field: urlField),
                .textField(title: "本地模型名称", subtitle: nil, field: modelField),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        if isHybrid {
            y = addSectionHeading("云端模型接口 (BYOK)", to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let cURLField = GotooCapsuleTextField()
            cURLField.font = DesignTokens.fontMonoDigits(11.5)
            cURLField.stringValue = settings.ai.cloudBaseURL
            cURLField.placeholderString = "https://api.openai.com/v1"
            cURLField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cURLField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.cloudURLField = cURLField

            let cModelField = GotooCapsuleTextField()
            cModelField.font = DesignTokens.fontMonoDigits(11.5)
            cModelField.stringValue = settings.ai.cloudModel
            cModelField.placeholderString = "gpt-4o-mini"
            cModelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cModelField.onEndEditing = { [weak self] _ in self?.commitAIServerFields() }
            self.cloudModelField = cModelField

            let cKeyField = GotooCapsuleTextField(secure: true)
            cKeyField.font = DesignTokens.fontMonoDigits(11.5)
            cKeyField.stringValue = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key") ?? ""
            cKeyField.placeholderString = "仅存 macOS 系统钥匙串"
            cKeyField.onTextChanged = { [weak self] _ in self?.saveCloudAPIKey() }
            cKeyField.onEndEditing = { [weak self] _ in self?.saveCloudAPIKey() }
            self.cloudKeyField = cKeyField

            y = addSettingGroup([
                .textField(title: "云端 API Base URL", subtitle: nil, field: cURLField),
                .textField(title: "云端模型名称", subtitle: nil, field: cModelField),
                .textField(title: "API Key（系统钥匙串）", subtitle: nil, field: cKeyField),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        y = addSectionHeading("目录智能摘要与语义索引", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let idxLbl = NSTextField(labelWithString: "正在读取本地语义索引统计…")
        idxLbl.font = DesignTokens.fontSmall(11)
        idxLbl.textColor = theme.inkTertiary
        idxLbl.lineBreakMode = .byTruncatingTail
        self.indexStatusLabel = idxLbl

        let reindexBtn = GotooPillButton(title: "立即索引当前目录", style: .neutral)
        reindexBtn.controlSize = .small
        reindexBtn.target = self
        reindexBtn.action = #selector(rebuildIndexClicked)

        let clearIndexBtn = GotooPillButton(title: "清空索引", style: .destructive)
        clearIndexBtn.controlSize = .small
        clearIndexBtn.target = self
        clearIndexBtn.action = #selector(clearIndexClicked)

        let ignoreField = GotooCapsuleTextField()
        ignoreField.font = DesignTokens.fontMonoDigits(11.5)
        ignoreField.placeholderString = "例如: *.secret, private/, secrets.json"
        ignoreField.stringValue = settings.ai.customIgnorePatterns.joined(separator: ", ")
        ignoreField.onTextChanged = { [weak self] _ in self?.scheduleCommitAIIgnorePatterns() }
        ignoreField.onEndEditing = { [weak self] _ in
            self?.aiIgnoreDebounce?.cancel()
            self?.commitAIIgnorePatterns()
        }
        self.customIgnoreField = ignoreField

        y = addSettingGroup([
            .toggle(
                title: "显示目录顶部智能摘要条",
                subtitle: "在活动窗格顶部单行展示当前目录文件构成、近期更新与相似图提醒",
                isOn: settings.ai.showFolderBrief
            ) { _ in
                AppState.shared.updateSettings { $0.ai.showFolderBrief.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(
                title: "后台低功耗本地语义索引",
                subtitle: "空闲时在本机为桌面、文稿与下载建立 FTS5、向量与 Vision 特征索引",
                isOn: settings.ai.backgroundIndexingEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.ai.backgroundIndexingEnabled.toggle() }
            },
            .statusAction(title: "本地索引数据库", statusLabel: idxLbl, buttons: [clearIndexBtn, reindexBtn]),
            .textField(
                title: "自定义 AI 屏蔽规则",
                subtitle: "额外排除不参与索引与 AI 分析的路径（默认已永久屏蔽 .ssh / .env / .git / 钥匙串）",
                field: ignoreField
            ),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading("外部 Agent 接入 (Gotoo MCP)", to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let mcpLbl = NSTextField(labelWithString: "外部 Agent 通过 stdio MCP 仅可提交只读检索与 Ghost-Diff 提案，严禁静默删改")
        mcpLbl.font = DesignTokens.fontSmall(11)
        mcpLbl.textColor = theme.inkTertiary
        mcpLbl.lineBreakMode = .byTruncatingTail
        self.mcpStatusLabel = mcpLbl

        let copyMCPBtn = GotooPillButton(title: "复制配置 JSON", symbol: "doc.on.doc", style: .neutral)
        copyMCPBtn.controlSize = .small
        copyMCPBtn.target = self
        copyMCPBtn.action = #selector(copyMCPConfig)

        y = addSettingGroup([
            .statusAction(title: "MCP 客户端配置", statusLabel: mcpLbl, buttons: [copyMCPBtn]),
        ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        refreshIndexCountAsync()
        return y
    }

    // MARK: - 页签 5：快捷键编辑器

    private func buildShortcutsPage(in container: NSView, width: CGFloat, topY: CGFloat, theme: ResolvedTheme) {
        shortcutSearchField.placeholderString = "搜索命令、分类或快捷键"
        shortcutSearchField.onTextChanged = { [weak self] _ in
            self?.refreshShortcutsFilter()
        }
        shortcutSearchField.applyTheme()
        shortcutSearchField.frame = NSRect(x: 24, y: topY - 26, width: width - 160, height: 26)
        shortcutSearchField.autoresizingMask = [.width, .minYMargin]
        container.addSubview(shortcutSearchField)

        resetShortcutsBtn.controlSize = .small
        resetShortcutsBtn.target = self
        resetShortcutsBtn.action = #selector(resetAllShortcutsClicked)
        resetShortcutsBtn.applyTheme()
        resetShortcutsBtn.frame = NSRect(x: width - 126, y: topY - 25, width: 102, height: 24)
        resetShortcutsBtn.autoresizingMask = [.minXMargin, .minYMargin]
        container.addSubview(resetShortcutsBtn)

        if shortcutsTable.tableColumns.isEmpty {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
            col.resizingMask = .autoresizingMask
            shortcutsTable.addTableColumn(col)
            shortcutsTable.style = .plain
            shortcutsTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            shortcutsTable.headerView = nil
            shortcutsTable.rowHeight = 32
            shortcutsTable.intercellSpacing = NSSize(width: 0, height: 1)
            shortcutsTable.selectionHighlightStyle = .none
            shortcutsTable.backgroundColor = .clear
            shortcutsTable.dataSource = self
            shortcutsTable.delegate = self
        }

        let conflictH: CGFloat = pendingConflict == nil ? 0 : 38
        conflictBanner.isHidden = (pendingConflict == nil)
        conflictBanner.cornerRadius = 7
        conflictBanner.borderWidth = 0.75
        conflictBanner.backgroundColor = theme.warning.withAlphaComponent(0.14)
        conflictBanner.borderColor = theme.warning.withAlphaComponent(0.55)
        conflictBanner.frame = NSRect(x: 24, y: 14, width: width - 48, height: 30)
        conflictBanner.autoresizingMask = [.width, .maxYMargin]
        conflictLabel.font = DesignTokens.fontSmall(11.5)
        conflictLabel.textColor = theme.inkPrimary
        conflictLabel.lineBreakMode = .byTruncatingTail
        conflictLabel.frame = NSRect(x: 10, y: 7, width: max(100, width - 216), height: 16)
        conflictOverrideBtn.controlSize = .mini
        conflictOverrideBtn.font = DesignTokens.fontMedium(10.5)
        conflictOverrideBtn.target = self
        conflictOverrideBtn.action = #selector(confirmConflictOverride)
        conflictOverrideBtn.applyTheme()
        conflictOverrideBtn.frame = NSRect(x: width - 174, y: 5, width: 68, height: 20)
        conflictCancelBtn.controlSize = .mini
        conflictCancelBtn.font = DesignTokens.fontMedium(10.5)
        conflictCancelBtn.target = self
        conflictCancelBtn.action = #selector(cancelConflictOverride)
        conflictCancelBtn.applyTheme()
        conflictCancelBtn.frame = NSRect(x: width - 102, y: 5, width: 46, height: 20)
        conflictBanner.subviews.forEach { $0.removeFromSuperview() }
        conflictBanner.addSubview(conflictLabel)
        conflictBanner.addSubview(conflictOverrideBtn)
        conflictBanner.addSubview(conflictCancelBtn)
        container.addSubview(conflictBanner)

        let tableBottom: CGFloat = 16 + conflictH
        let tableH = max(80, (topY - 36) - tableBottom)
        shortcutsContainer.cornerRadius = 8
        shortcutsContainer.borderWidth = 0.75
        shortcutsContainer.backgroundColor = theme.surfaceRaised
        shortcutsContainer.borderColor = theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.52)
            : theme.hairline.scalingAlpha(by: 1.05)
        shortcutsContainer.frame = NSRect(x: 24, y: tableBottom, width: width - 48, height: tableH)
        shortcutsContainer.autoresizingMask = [.width, .height]
        container.addSubview(shortcutsContainer)

        shortcutsScroll.frame = NSRect(x: 1, y: 6, width: max(0, shortcutsContainer.bounds.width - 2), height: max(20, shortcutsContainer.bounds.height - 10))
        shortcutsScroll.autoresizingMask = [.width, .height]
        shortcutsScroll.documentView = shortcutsTable
        shortcutsScroll.hasVerticalScroller = true
        shortcutsScroll.drawsBackground = false
        shortcutsScroll.borderType = .noBorder
        shortcutsScroll.applyThemeToScrollers()
        shortcutsContainer.subviews.forEach { $0.removeFromSuperview() }
        shortcutsContainer.addSubview(shortcutsScroll)

        shortcutsBottomFade.baseColor = theme.surfaceRaised
        shortcutsBottomFade.frame = NSRect(x: 1, y: 6, width: max(0, shortcutsContainer.bounds.width - 2), height: 12)
        shortcutsBottomFade.autoresizingMask = [.width, .maxYMargin]
        shortcutsContainer.addSubview(shortcutsBottomFade)
        let contentW = max(200, shortcutsScroll.contentSize.width)
        if let col = shortcutsTable.tableColumns.first {
            col.width = contentW
        }
        shortcutsTable.frame.size.width = contentW
        refreshShortcutsFilter()
        shortcutsTable.layoutSubtreeIfNeeded()
        for r in 0..<shortcutsTable.numberOfRows {
            shortcutsTable.view(atColumn: 0, row: r, makeIfNecessary: false)?.needsLayout = true
        }
    }

    // MARK: - 声明式设置分组构建器

    private enum SettingRow {
        case toggle(title: String, subtitle: String?, isOn: Bool, onChange: (Bool) -> Void)
        case segmented(title: String, subtitle: String?, titles: [String], selectedIndex: Int, onChange: (Int) -> Void)
        case popup(title: String, subtitle: String?, items: [String], selectedIndex: Int, onSelect: (Int, String) -> Void)
        case textField(title: String, subtitle: String?, field: GotooCapsuleTextField)
        case action(title: String, subtitle: String?, buttons: [GotooPillButton])
        case statusAction(title: String, statusLabel: NSTextField, buttons: [GotooPillButton])
        case info(title: String, subtitle: String?, valueText: String)
        case customView(height: CGFloat, build: (NSView, CGFloat, ResolvedTheme) -> Void)
    }

    private func addSectionHeading(_ title: String, to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.textColor = theme.inkSecondary
        lbl.frame = NSRect(x: x + 4, y: y, width: width - 8, height: 15)
        doc.addSubview(lbl)
        return y + 21
    }

    private func makeGroupBox(x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> FlippedSettingsGroupBoxView {
        let box = FlippedSettingsGroupBoxView(frame: NSRect(x: x, y: y, width: width, height: 40))
        box.cornerRadius = 8
        box.borderWidth = 0.75
        box.backgroundColor = theme.surfaceRaised
        box.borderColor = theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.52)
            : theme.hairline.scalingAlpha(by: 1.05)
        return box
    }

    private func addSettingGroup(_ rows: [SettingRow], to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        guard !rows.isEmpty else { return y }
        let groupBox = makeGroupBox(x: x, y: y, width: width, theme: theme)
        var curY: CGFloat = 0

        for (idx, row) in rows.enumerated() {
            let rowH = buildSettingRow(row, in: groupBox, y: curY, width: width, theme: theme)
            curY += rowH
            if idx < rows.count - 1 {
                let line = HairlineView(frame: NSRect(x: 14, y: curY - 0.5, width: width - 28, height: 0.5))
                line.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.15 : 0.75)
                groupBox.addSubview(line)
            }
        }

        groupBox.frame.size.height = curY
        doc.addSubview(groupBox)
        return y + curY + 16
    }

    private func buildSettingRow(_ row: SettingRow, in container: NSView, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let padX: CGFloat = 14
        switch row {
        case .toggle(let title, let subtitle, let isOn, let onChange):
            let textW = max(120, width - padX * 2 - 48)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 68 : (hasSub ? 52 : 38)
            let sw = GotooToggleSwitch(isOn: isOn, onToggle: onChange)
            sw.setAccessibilityLabel(title)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                sw.frame = NSRect(x: width - padX - 36, y: floor((rowH - 20) / 2), width: 36, height: 20)
                rowView.addSubview(sw)
                addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, wrapSubtitle: subNeedsWrap, theme: theme)
            }

        case .segmented(let title, let subtitle, let titles, let selectedIndex, let onChange):
            let seg = GotooSegmentedPill(titles: titles)
            seg.setAccessibilityLabel(title)
            seg.selectedIndex = max(0, min(max(0, titles.count - 1), selectedIndex))
            seg.onSelect = onChange
            let naturalSegW = seg.intrinsicContentSize.width
            let hasSub = (subtitle?.isEmpty == false)

            // 宽分段（如 5 项视图 / 6 项并发 / 4 项冲突）拆成三层：标题 -> 说明 -> 全宽分段条
            if naturalSegW > width * 0.48 {
                let rowH: CGFloat = hasSub ? 82 : 66
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let titleLbl = NSTextField(labelWithString: title)
                    titleLbl.font = DesignTokens.fontBody(13)
                    titleLbl.textColor = theme.inkPrimary
                    titleLbl.frame = NSRect(x: padX, y: 10, width: width - padX * 2, height: 17)
                    rowView.addSubview(titleLbl)

                    if let subtitle, !subtitle.isEmpty {
                        let subLbl = NSTextField(labelWithString: subtitle)
                        subLbl.font = DesignTokens.fontSmall(11)
                        subLbl.textColor = theme.inkTertiary
                        subLbl.lineBreakMode = .byTruncatingTail
                        subLbl.frame = NSRect(x: padX, y: 29, width: width - padX * 2, height: 14)
                        rowView.addSubview(subLbl)
                    }

                    let segY: CGFloat = hasSub ? 47 : 31
                    let segW = max(240, width - padX * 2)
                    seg.frame = NSRect(x: padX, y: segY, width: segW, height: 26)
                    rowView.addSubview(seg)
                }
            } else {
                let rowH: CGFloat = hasSub ? 52 : 40
                let segW = min(width * 0.52, naturalSegW)
                let textW = max(100, width - padX * 2 - segW - 14)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    seg.frame = NSRect(x: width - padX - segW, y: floor((rowH - 26) / 2), width: segW, height: 26)
                    rowView.addSubview(seg)
                    addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, theme: theme)
                }
            }

        case .popup(let title, let subtitle, let items, let selectedIndex, let onSelect):
            let popW: CGFloat = min(268, floor(width * 0.50))
            let textW = max(100, width - padX * 2 - popW - 14)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 68 : (hasSub ? 54 : 42)
            let pop = GotooPopUpButton(frame: NSRect(x: width - padX - popW, y: floor((rowH - 26) / 2), width: popW, height: 26))
            pop.setItems(items, selectedIndex: selectedIndex)
            pop.onSelect = onSelect
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                rowView.addSubview(pop)
                addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, wrapSubtitle: subNeedsWrap, theme: theme)
            }

        case .textField(let title, let subtitle, let field):
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = hasSub ? 64 : 44
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                if hasSub {
                    let lbl = NSTextField(labelWithString: title)
                    lbl.font = DesignTokens.fontBody(12.5)
                    lbl.textColor = theme.inkPrimary
                    lbl.frame = NSRect(x: padX, y: 12, width: 150, height: 17)
                    rowView.addSubview(lbl)

                    field.frame = NSRect(x: 172, y: 7, width: width - 172 - padX, height: 28)
                    rowView.addSubview(field)

                    if let subtitle, !subtitle.isEmpty {
                        let sub = NSTextField(labelWithString: subtitle)
                        sub.font = DesignTokens.fontSmall(11)
                        sub.textColor = theme.inkTertiary
                        sub.lineBreakMode = .byTruncatingTail
                        sub.frame = NSRect(x: padX, y: 41, width: width - padX * 2, height: 15)
                        rowView.addSubview(sub)
                    }
                } else {
                    let lbl = NSTextField(labelWithString: title)
                    lbl.font = DesignTokens.fontBody(12.5)
                    lbl.textColor = theme.inkPrimary
                    lbl.frame = NSRect(x: padX, y: 13, width: 150, height: 17)
                    rowView.addSubview(lbl)

                    field.frame = NSRect(x: 172, y: 8, width: width - 172 - padX, height: 28)
                    rowView.addSubview(field)
                }
            }

        case .action(let title, let subtitle, let buttons):
            var usedBtnW: CGFloat = 0
            for btn in buttons {
                let btnW = max(68, btn.intrinsicContentSize.width + 4)
                usedBtnW += btnW + 8
            }
            let textW = max(120, width - padX * 2 - usedBtnW)
            let subNeedsWrap: Bool = {
                guard let subtitle, !subtitle.isEmpty else { return false }
                let w = ceil((subtitle as NSString).size(withAttributes: [.font: DesignTokens.fontSmall(11)]).width)
                return w > textW - 2
            }()
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = subNeedsWrap ? 72 : (hasSub ? 58 : 42)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(68, sz.width + 4)
                    let btnH = max(24, sz.height)
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: floor((rowH - btnH) / 2), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    in: rowView,
                    x: padX,
                    rowH: rowH,
                    textW: max(120, rightEdge - padX),
                    wrapSubtitle: subNeedsWrap,
                    theme: theme
                )
            }

        case .statusAction(let title, let statusLabel, let buttons):
            let rowH: CGFloat = 54
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(64, sz.width + 4)
                    let btnH = max(24, sz.height)
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: floor((rowH - btnH) / 2), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                let textW = max(100, rightEdge - padX)
                let titleLbl = NSTextField(labelWithString: title)
                titleLbl.font = DesignTokens.fontBody(13)
                titleLbl.textColor = theme.inkPrimary
                titleLbl.lineBreakMode = .byTruncatingTail
                titleLbl.frame = NSRect(x: padX, y: 9, width: textW, height: 17)
                rowView.addSubview(titleLbl)

                statusLabel.frame = NSRect(x: padX, y: 29, width: textW, height: 15)
                rowView.addSubview(statusLabel)
            }

        case .info(let title, let subtitle, let valueText):
            let hasSub = (subtitle?.isEmpty == false)
            let rowH: CGFloat = hasSub ? 52 : 38
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                let valLbl = NSTextField.gotooOpticallyCenteredLabel(
                    valueText,
                    font: DesignTokens.fontMonoDigits(11),
                    alignment: .center
                )
                valLbl.textColor = theme.inkTertiary
                let valW = max(38, ceil(valLbl.intrinsicContentSize.width) + 14)
                let pill = BackgroundView(frame: NSRect(x: width - padX - valW, y: round(((rowH - 20) / 2) * 2) / 2, width: valW, height: 20))
                pill.cornerRadius = 6
                pill.borderWidth = 0.5
                pill.backgroundColor = theme.controlBg
                pill.borderColor = theme.hairline.scalingAlpha(by: 0.7)
                valLbl.frame = NSRect(x: 0, y: 0, width: valW, height: 20)
                pill.addSubview(valLbl)
                rowView.addSubview(pill)
                let textW = max(120, width - padX * 2 - valW - 10)
                addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: rowH, textW: textW, theme: theme)
            }

        case .customView(let height, let build):
            return layoutFlippedRow(in: container, y: y, width: width, height: height) { rowView in
                build(rowView, width, theme)
            }
        }
    }

    private func populateManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        swatchHex: String?,
        deleteKey: String,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.frame = NSRect(x: width - 14 - 52 - 10 - 36, y: floor((height - 20) / 2), width: 36, height: 20)
        rowView.addSubview(sw)

        let delBtn = GotooPillButton(title: "移除", style: .destructive)
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - 52, y: floor((height - 22) / 2), width: 52, height: 22)
        delBtn.identifier = NSUserInterfaceItemIdentifier(deleteKey)
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        var textX: CGFloat = 14
        if let hex = swatchHex, let col = LocationColorPalette.nsColor(fromHex: hex) {
            let dot = BackgroundView(frame: NSRect(x: 14, y: floor((height - 10) / 2), width: 10, height: 10))
            dot.backgroundColor = col
            dot.cornerRadius = 5
            rowView.addSubview(dot)
            textX = 32
        }
        let textW = max(100, sw.frame.minX - textX - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: textX, rowH: height, textW: textW, theme: theme)
    }

    private func layoutFlippedRow(
        in container: NSView,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        populate: (NSView) -> Void
    ) -> CGFloat {
        let rowView = FlippedSettingsDocView(frame: NSRect(x: 0, y: y, width: width, height: height))
        populate(rowView)
        container.addSubview(rowView)
        return height
    }

    private func makeFontPickerRow(
        mode: FontPickerMode,
        selectedFamily: String,
        title: String,
        subtitle: String,
        subtitleHighlightedWarning: Bool,
        onSelect: @escaping (String) -> Void
    ) -> SettingRow {
        let picker = GotooFontPickerButton(mode: mode, selectedFamily: selectedFamily)
        picker.onSelectFont = onSelect
        fontPickerButtons.append(picker)

        let resetBtn = GotooPillButton(title: "恢复默认", style: .neutral)
        resetBtn.controlSize = .small
        resetBtn.isEnabled = !selectedFamily.isEmpty
        resetBtn.toolTip = "恢复为系统默认字体"
        resetBtn.target = self
        resetBtn.action = (mode == .ui) ? #selector(resetUIFontClicked) : #selector(resetTerminalFontClicked)

        return .customView(height: 54) { [weak self] rowView, rowW, t in
            let padX: CGFloat = 14
            let resetW: CGFloat = 68
            let pickerW: CGFloat = min(204, max(140, floor(rowW * 0.34)))
            let controlsW = pickerW + 8 + resetW
            let textW = max(120, rowW - padX * 2 - controlsW - 12)

            resetBtn.frame = NSRect(x: rowW - padX - resetW, y: 14, width: resetW, height: 26)
            picker.frame = NSRect(x: rowW - padX - resetW - 8 - pickerW, y: 14, width: pickerW, height: 26)
            rowView.addSubview(picker)
            rowView.addSubview(resetBtn)

            self?.addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: padX, rowH: 54, textW: textW, theme: t)
            if subtitleHighlightedWarning,
               let subLbl = rowView.subviews.compactMap({ $0 as? NSTextField }).last {
                subLbl.textColor = t.warning
            }
        }
    }

    private func makeFontPreviewRow(
        mode: FontPickerMode,
        familyName: String,
        fontSize: CGFloat
    ) -> SettingRow {
        .customView(height: 44) { rowView, rowW, _ in
            let padX: CGFloat = 14
            let previewStrip = GotooFontPreviewStripView(
                mode: mode,
                familyName: familyName,
                fontSize: fontSize,
                frame: NSRect(x: padX, y: 6, width: rowW - padX * 2, height: 32)
            )
            rowView.addSubview(previewStrip)
        }
    }

    @objc private func resetUIFontClicked() {
        AppState.shared.applyUIFontFamily("")
        applyTheme()
    }

    @objc private func resetTerminalFontClicked() {
        AppState.shared.applyTerminalFontFamily("")
        showCategory(selectedCategory, preserveScroll: true)
    }

    private func addRowLabels(title: String, subtitle: String?, in container: NSView, x: CGFloat, y: CGFloat, rowH: CGFloat, textW: CGFloat, theme: ResolvedTheme) {
        // 保留签名占位（实际布局统一走 addRowLabelsFlipped）
        _ = (title, subtitle, container, x, y, rowH, textW, theme)
    }

    private func addRowLabelsFlipped(
        title: String,
        subtitle: String?,
        in rowView: NSView,
        x: CGFloat,
        rowH: CGFloat,
        textW: CGFloat,
        wrapSubtitle: Bool = false,
        theme: ResolvedTheme
    ) {
        if let subtitle, !subtitle.isEmpty {
            let titleLbl = NSTextField(labelWithString: title)
            titleLbl.font = DesignTokens.fontBody(13)
            titleLbl.textColor = theme.inkPrimary
            titleLbl.lineBreakMode = .byTruncatingTail
            titleLbl.frame = NSRect(x: x, y: 9, width: textW, height: 17)
            rowView.addSubview(titleLbl)

            let subLbl = wrapSubtitle ? NSTextField(wrappingLabelWithString: subtitle) : NSTextField(labelWithString: subtitle)
            subLbl.font = DesignTokens.fontSmall(11)
            subLbl.textColor = theme.inkTertiary
            subLbl.lineBreakMode = wrapSubtitle ? .byWordWrapping : .byTruncatingTail
            if wrapSubtitle {
                subLbl.maximumNumberOfLines = 2
            }
            subLbl.frame = NSRect(x: x, y: 28, width: textW, height: wrapSubtitle ? 30 : 15)
            rowView.addSubview(subLbl)
        } else {
            let titleLbl = NSTextField.gotooOpticallyCenteredLabel(
                title,
                font: DesignTokens.fontBody(13),
                lineBreakMode: .byTruncatingTail
            )
            titleLbl.textColor = theme.inkPrimary
            titleLbl.frame = NSRect(x: x, y: 0, width: textW, height: rowH)
            rowView.addSubview(titleLbl)
        }
    }

    // MARK: - 快捷键与异步回调处理

    private func refreshShortcutsFilter() {
        let custom = AppState.shared.settings.customShortcuts
        let q = shortcutSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredShortcuts = ShortcutRegistry.allDescriptors.filter { desc in
            if q.isEmpty { return true }
            let cur = ShortcutRegistry.effectiveBinding(for: desc.action, custom: custom).displayString
            return desc.title.localizedCaseInsensitiveContains(q)
                || desc.category.localizedCaseInsensitiveContains(q)
                || cur.localizedCaseInsensitiveContains(q)
        }
        shortcutsTable.reloadData()
        updateShortcutsBottomFade()
    }

    @objc private func handleBodyScrollChanged(_ notification: Notification) {
        updateBodyBottomFade()
    }

    @objc private func handleShortcutsScrollChanged(_ notification: Notification) {
        updateShortcutsBottomFade()
    }

    private func updateBodyBottomFade() {
        guard selectedCategory != 5, bodyScroll.frame.height > 20 else {
            bodyBottomFade.isHidden = true
            return
        }
        let contentMaxY = bodyDoc.frame.height
        let visibleMaxY = bodyScroll.contentView.bounds.maxY
        bodyBottomFade.isHidden = (contentMaxY - visibleMaxY) <= 1.0
    }

    private func updateShortcutsBottomFade() {
        guard selectedCategory == 5, shortcutsTable.numberOfRows > 0, shortcutsScroll.frame.height > 20 else {
            shortcutsBottomFade.isHidden = true
            return
        }
        let contentMaxY = shortcutsTable.rect(ofRow: shortcutsTable.numberOfRows - 1).maxY
        let visibleMaxY = shortcutsScroll.contentView.bounds.maxY
        shortcutsBottomFade.isHidden = (contentMaxY - visibleMaxY) <= 1.0
    }

    private static func providerDisplayLabel(for pref: AIProviderPreference) -> String {
        switch pref {
        case .auto: return "自动路由（Apple → 本地 → 规则）"
        case .appleOnDevice: return "Apple 端侧模型 (macOS 26+)"
        case .localOpenAICompatible: return "本地 Ollama / MLX"
        case .cloudBYOK: return "自带密钥云端 (BYOK)"
        }
    }

    private func stopShortcutRecording() {
        if let mon = shortcutMonitor {
            NSEvent.removeMonitor(mon)
            shortcutMonitor = nil
        }
        recordingAction = nil
    }

    public func windowDidResize(_ notification: Notification) {
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }
        if selectedCategory != 5 {
            let docW = detailContainer.bounds.width
            bodyDoc.frame = NSRect(x: 0, y: 0, width: docW, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
            updateBodyBottomFade()
        } else {
            let contentW = max(200, shortcutsScroll.contentSize.width)
            if let col = shortcutsTable.tableColumns.first {
                col.width = contentW
            }
            shortcutsTable.frame.size.width = contentW
            updateShortcutsBottomFade()
        }
    }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard selectedCategory == 2, !isUpdatingDefaultFileManager else { return }
        let latest = defaultFileManagerService.currentStatus()
        if latest != lastRenderedDefaultFileManagerStatus {
            showCategory(2, preserveScroll: true)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        fontPickerButtons.forEach { $0.closePopover() }
        stopShortcutRecording()
        pendingConflict = nil
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    private func saveCloudAPIKey() {
        guard let cloudKeyField else { return }
        let key = cloudKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            KeychainHelper.deletePassword(account: "gotoo-ai-cloud-key")
        } else {
            KeychainHelper.savePassword(key, account: "gotoo-ai-cloud-key")
        }
    }

    private func commitAIServerFields() {
        AppState.shared.updateSettings { s in
            if let ollamaURLField {
                s.ai.ollamaBaseURL = ollamaURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let ollamaModelField {
                s.ai.ollamaModel = ollamaModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudURLField {
                s.ai.cloudBaseURL = cloudURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudModelField {
                s.ai.cloudModel = cloudModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func scheduleCommitHiddenPatterns() {
        hiddenPatternsDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitHiddenPatterns()
        }
        hiddenPatternsDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitHiddenPatterns() {
        guard let hiddenPatternsField else { return }
        let parsed = hiddenPatternsField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.customHiddenPatterns = parsed }
        AppState.shared.applyDensity(AppState.shared.settings.density)
    }

    private func scheduleCommitCustomTerminalCommand() {
        customTerminalCommandDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitCustomTerminalCommand()
        }
        customTerminalCommandDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitCustomTerminalCommand() {
        guard let customTerminalCommandField else { return }
        let cmd = customTerminalCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.customTerminalCommand = cmd }
        AppState.shared.notifyTerminalSettingsChanged()
    }

    @objc private func setAsDefaultFileManagerClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = "正在更新系统默认文件管理设置…"
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.setGotooAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: "已将 Gotoo 设为默认文件管理 App（部分已运行应用重启后生效）"
            )
        }
    }

    @objc private func restoreFinderDefaultClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = "正在恢复系统默认文件管理设置…"
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.restoreFinderAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: "已恢复访达 (Finder) 为默认文件管理 App"
            )
        }
    }

    private func finishDefaultFileManagerUpdate(result: DefaultFileManagerChangeResult, successStatus: String) {
        isUpdatingDefaultFileManager = false
        if result.succeeded {
            AppState.shared.setStatus(successStatus, severity: .success)
        } else if let warning = result.warningMessage {
            AppState.shared.setStatus(warning, severity: .info)
        } else if let error = result.errorMessage {
            AppState.shared.setStatus(error, severity: .error)
        }

        if selectedCategory == 2 {
            showCategory(2)
            let theme = AppState.shared.resolvedTheme
            if let warning = result.warningMessage {
                defaultFileManagerStatusLabel?.stringValue = warning
                defaultFileManagerStatusLabel?.textColor = theme.warning
            } else if let error = result.errorMessage {
                defaultFileManagerStatusLabel?.stringValue = error
                defaultFileManagerStatusLabel?.textColor = theme.danger
            }
        }
    }

    @objc private func browseCustomEditorClicked() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义编辑器应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            AppState.shared.updateSettings { $0.customEditorApp = url.path }
            AppState.shared.setStatus(
                "已将默认编辑器设为「\(QuickLaunchService.displayNameForApp(at: url.path))」",
                severity: .success
            )
        }
        showCategory(2, preserveScroll: true)
    }

    @objc private func browseCustomTerminalClicked() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义终端应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AppState.shared.updateSettings { $0.customTerminalApp = url.path }
        AppState.shared.notifyTerminalSettingsChanged()
        showCategory(2, preserveScroll: true)
    }

    @objc private func addAutoStashDirectoryClicked() {
        let panel = NSOpenPanel()
        panel.title = "新增自动收入监控目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = AutoStashService.defaultWatchDirectory
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let paths = panel.urls.map { $0.standardizedFileURL.path }
        AppState.shared.updateSettings { $0.addAutoStashDirectories(paths) }
        showCategory(2, preserveScroll: true)
    }

    @objc private func resetAutoStashDirectoriesClicked() {
        AppState.shared.updateSettings { $0.autoStashDirectories = [] }
        showCategory(2, preserveScroll: true)
    }

    private func scheduleCommitAIIgnorePatterns() {
        aiIgnoreDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.commitAIIgnorePatterns()
        }
        aiIgnoreDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitAIIgnorePatterns() {
        guard let customIgnoreField else { return }
        let parsed = customIgnoreField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.ai.customIgnorePatterns = parsed }
    }

    private func refreshIndexCountAsync() {
        Task { @MainActor [weak self] in
            let count = await AppState.shared.aiCoordinator.indexedDocumentCount()
            self?.indexStatusLabel?.stringValue = "当前已索引 \(count) 个本地文件（SQLite FTS5 + 向量特征）"
            self?.indexStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary
        }
    }

    @objc private func probeEnginesClicked(_ sender: NSButton) {
        sender.isEnabled = false
        let theme = AppState.shared.resolvedTheme
        engineStatusLabel?.stringValue = "正在探测端侧模型与本地服务连通性…"
        engineStatusLabel?.textColor = theme.inkSecondary
        let aiSettings = AppState.shared.settings.ai
        let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
        Task { @MainActor [weak self] in
            let status = await AppState.shared.aiCoordinator.probeEngineStatus(settings: aiSettings, cloudAPIKey: cloudKey)
            sender.isEnabled = true
            self?.engineStatusLabel?.stringValue = status
            self?.engineStatusLabel?.textColor = AppState.shared.resolvedTheme.inkPrimary
        }
    }

    @objc private func rebuildIndexClicked() {
        if let onRebuildSemanticIndex {
            onRebuildSemanticIndex()
        } else {
            let root = AppState.shared.activePane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            AppState.shared.aiCoordinator.scheduleBackgroundIndex(for: root, settings: AppState.shared.settings.ai, force: true)
        }
        indexStatusLabel?.stringValue = "已派发当前目录深度索引任务，完成后自动更新统计…"
        indexStatusLabel?.textColor = AppState.shared.resolvedTheme.accent
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.refreshIndexCountAsync()
        }
    }

    @objc private func clearIndexClicked() {
        Task { @MainActor [weak self] in
            let ok = await AppState.shared.aiCoordinator.clearSemanticIndex()
            let theme = AppState.shared.resolvedTheme
            if ok {
                self?.indexStatusLabel?.stringValue = "本地语义索引已清空（共 0 个文件）"
                self?.indexStatusLabel?.textColor = theme.success
            } else {
                self?.indexStatusLabel?.stringValue = "索引库当前未初始化或清空失败"
                self?.indexStatusLabel?.textColor = theme.warning
            }
        }
    }

    @objc private func openCloudDriveManagerClicked() {
        if let onOpenCloudDriveManager {
            onOpenCloudDriveManager()
        } else {
            let ctrl = CloudDriveWindowController()
            ctrl.onAccountSaved = { [weak self] _ in
                guard let self else { return }
                self.showCategory(self.selectedCategory)
            }
            cloudDriveFallbackWindow = ctrl
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func openConnectServerClicked() {
        if let onOpenConnectServer {
            onOpenConnectServer()
        } else {
            let ctrl = ConnectServerWindowController()
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func clearRecentLocationsClicked() {
        AppState.shared.updateSettings { $0.recentLocations.removeAll() }
        AppState.shared.rebuildSidebarNodes()
        showCategory(3)
    }

    @objc private func clearFolderSortPreferencesClicked() {
        AppState.shared.updateSettings { $0.folderSortPreferences.removeAll() }
        AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
        showCategory(1)
    }

    @objc private func addColorRuleClicked() {
        let raw = newColorRuleExtField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exts = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        guard !exts.isEmpty else { return }
        let paletteIdx = AppState.shared.settings.fileColorRules.count % LocationColorPalette.options.count
        let chosen = LocationColorPalette.options[paletteIdx]
        let rule = FileColorRule(
            name: "自定义：.\(exts.joined(separator: "/."))",
            isEnabled: true,
            target: .filesOnly,
            extensions: exts,
            textColorHex: chosen.hex,
            backgroundColorHex: chosen.hex
        )
        AppState.shared.updateSettings {
            $0.fileColoringEnabled = true
            $0.fileColorRules.append(rule)
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showCategory(0)
    }

    @objc private func resetColorRulesClicked() {
        AppState.shared.updateSettings {
            $0.fileColorRules = FileColoringService.defaultPresetRules
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showCategory(0)
    }

    @objc private func addTemplateClicked() {
        let pat = newTemplatePatternField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pat.isEmpty else { return }
        let ext = (pat as NSString).pathExtension.lowercased()
        let tpl = NewFileTemplate(
            name: pat,
            fileNamePattern: pat,
            defaultContent: ext == "md" ? "# \(pat)\n\n" : "",
            makeExecutable: ext == "sh"
        )
        AppState.shared.updateSettings { $0.newFileTemplates.append(tpl) }
        showCategory(2)
    }

    @objc private func resetTemplatesClicked() {
        AppState.shared.updateSettings { $0.newFileTemplates = NewFileTemplate.builtInDefaults }
        showCategory(2)
    }

    @objc private func addQuickLaunchClicked() {
        let name = newQuickLaunchNameField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = newQuickLaunchTargetField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, !target.isEmpty else { return }
        let sym = (newQuickLaunchKind == .application) ? "app.badge" : "terminal.fill"
        let item = QuickLaunchItem(name: name, kind: newQuickLaunchKind, target: target, symbolName: sym)
        AppState.shared.updateSettings { $0.quickLaunchItems.append(item) }
        showCategory(2)
    }

    @objc private func deleteManageItemClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        if raw.hasPrefix("color:"), let id = UUID(uuidString: String(raw.dropFirst("color:".count))) {
            AppState.shared.updateSettings { $0.fileColorRules.removeAll { $0.id == id } }
            AppState.shared.applyDensity(AppState.shared.settings.density)
            showCategory(0)
        } else if raw.hasPrefix("tpl:"), let id = UUID(uuidString: String(raw.dropFirst("tpl:".count))) {
            AppState.shared.updateSettings { $0.newFileTemplates.removeAll { $0.id == id } }
            showCategory(2)
        } else if raw.hasPrefix("ql:"), let id = UUID(uuidString: String(raw.dropFirst("ql:".count))) {
            AppState.shared.updateSettings { $0.quickLaunchItems.removeAll { $0.id == id } }
            showCategory(2)
        } else if raw.hasPrefix("autostash:") {
            let path = String(raw.dropFirst("autostash:".count))
            AppState.shared.updateSettings { $0.removeAutoStashDirectory(path) }
            showCategory(2, preserveScroll: true)
        }
    }

    @objc private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Gotoo-Settings-Backup.json"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        switch SettingsStore.exportJSON(AppState.shared.settings, to: dest) {
        case .success: AppState.shared.setStatus("已导出配置备份：\(dest.lastPathComponent)", severity: .success)
        case .failure(let err): AppState.shared.setStatus(err.message, severity: .error)
        }
    }

    @objc private func importSettings() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let src = panel.url else { return }
        switch SettingsStore.importJSON(from: src) {
        case .success(let restored):
            AppState.shared.replaceSettings(restored)
            applyTheme()
            AppState.shared.setStatus("已从备份恢复配置", severity: .success)
        case .failure(let err):
            AppState.shared.setStatus(err.message, severity: .error)
        }
    }

    @objc private func copyMCPConfig() {
        let json = SystemIntegrationService.mcpConfigSnippetJSON()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        mcpStatusLabel?.stringValue = "✓ 已复制 MCP 客户端配置 JSON 至剪贴板"
        mcpStatusLabel?.textColor = AppState.shared.resolvedTheme.success
    }

    @objc private func shortcutPillClicked(_ sender: NSButton) {
        guard let desc = filteredShortcuts[safe: sender.tag] else { return }
        if recordingAction == desc.action {
            stopShortcutRecording()
            shortcutsTable.reloadData()
            return
        }
        stopShortcutRecording()
        pendingConflict = nil
        recordingAction = desc.action
        shortcutsTable.reloadData()

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = self.recordingAction else { return event }
            if event.keyCode == 53 { // Esc 取消录制
                self.stopShortcutRecording()
                self.shortcutsTable.reloadData()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && flags.isEmpty { // 裸退格键恢复默认
                self.stopShortcutRecording()
                AppState.shared.setShortcut(nil, for: action)
                self.showCategory(5)
                return nil
            }
            guard let binding = KeyBinding.from(event: event) else {
                NSSound.beep()
                return nil
            }
            self.stopShortcutRecording()
            let custom = AppState.shared.settings.customShortcuts
            if let conflictID = ShortcutRegistry.findConflict(for: binding, excluding: action, custom: custom) {
                let conflictTitle = ShortcutRegistry.descriptor(for: conflictID).title
                let targetTitle = ShortcutRegistry.descriptor(for: action).title
                self.pendingConflict = (action, conflictID, binding)
                self.conflictLabel.stringValue = "⚠ \(binding.displayString) 已分配给「\(conflictTitle)」，是否替换给「\(targetTitle)」？"
                self.showCategory(5)
                self.conflictLabel.stringValue = "⚠ \(binding.displayString) 已分配给「\(conflictTitle)」，是否替换给「\(targetTitle)」？"
            } else {
                AppState.shared.setShortcut(binding, for: action)
                self.shortcutsTable.reloadData()
            }
            return nil
        }
    }

    @objc private func confirmConflictOverride() {
        guard let pending = pendingConflict else { return }
        pendingConflict = nil
        AppState.shared.setShortcut(pending.binding, for: pending.target, clearConflictingAction: pending.conflict)
        showCategory(5)
    }

    @objc private func cancelConflictOverride() {
        pendingConflict = nil
        showCategory(5)
    }

    @objc private func resetAllShortcutsClicked() {
        stopShortcutRecording()
        pendingConflict = nil
        AppState.shared.resetAllShortcuts()
        showCategory(5)
    }
}

extension PreferencesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === shortcutsTable ? filteredShortcuts.count : categories.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === shortcutsTable {
            guard let desc = filteredShortcuts[safe: row] else { return nil }
            let cell = Reuse.cell(tableView, ShortcutRowCell.self)
            let custom = AppState.shared.settings.customShortcuts
            let binding = ShortcutRegistry.effectiveBinding(for: desc.action, custom: custom)
            let prevCategory = row > 0 ? filteredShortcuts[row - 1].category : nil
            cell.configure(
                descriptor: desc,
                binding: binding,
                isRecording: recordingAction == desc.action,
                isCustomized: ShortcutRegistry.isCustomized(desc.action, custom: custom),
                showCategory: prevCategory != desc.category,
                showDivider: row < filteredShortcuts.count - 1,
                rowIndex: row,
                target: self,
                action: #selector(shortcutPillClicked(_:))
            )
            return cell
        }
        let cell = Reuse.cell(tableView, PrefsSidebarCell.self)
        let title = categories[safe: row] ?? ""
        let symbol = categorySymbols[safe: row] ?? "gearshape"
        cell.configure(title: title, symbol: symbol, selected: row == selectedCategory)
        return cell
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView === sidebarTable ? PrefsSidebarRowView() : nil
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === sidebarTable else { return }
        let row = sidebarTable.selectedRow
        if row >= 0 && row != selectedCategory {
            showCategory(row)
        }
    }
}

// MARK: - 辅助子视图

private final class FlippedSettingsDocView: NSView {
    override var isFlipped: Bool { true }
}

private final class FlippedSettingsGroupBoxView: NSView {
    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 8 { didSet { needsDisplay = true } }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

/// 5 主题微缩配色预览按钮（绘制侧栏 + 浮动内容卡 + 强调色点）。
@MainActor
private final class ThemeSwatchButton: NSView {
    private let preset: ThemePreset
    private let appearanceMode: AppearanceMode
    private let isSelectedSwatch: Bool
    private let onPick: (ThemePreset) -> Void
    private var isHovered = false

    init(preset: ThemePreset, appearanceMode: AppearanceMode, isSelected: Bool, onPick: @escaping (ThemePreset) -> Void) {
        self.preset = preset
        self.appearanceMode = appearanceMode
        self.isSelectedSwatch = isSelected
        self.onPick = onPick
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onPick(preset)
    }

    override func draw(_ dirtyRect: NSRect) {
        let activeTheme = AppState.shared.resolvedTheme
        let previewTheme = ResolvedTheme.resolve(preset: preset, appearanceMode: appearanceMode)

        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        previewTheme.windowBackground.setFill()
        cardPath.fill()

        // 迷你界面构图（侧栏高亮项 + 主视图画布 + 选中行预览 + 强调色标识条）
        let inner = NSRect(x: cardRect.minX + 6, y: cardRect.minY + 20, width: cardRect.width - 12, height: cardRect.height - 26)
        let sideRect = NSRect(x: inner.minX, y: inner.minY, width: floor(inner.width * 0.30), height: inner.height)
        previewTheme.sidebarBackground.setFill()
        NSBezierPath(roundedRect: sideRect, xRadius: 3.5, yRadius: 3.5).fill()

        let sideSel = NSRect(x: sideRect.minX + 2.5, y: sideRect.maxY - 10, width: sideRect.width - 5, height: 5)
        previewTheme.sidebarSelected.setFill()
        NSBezierPath(roundedRect: sideSel, xRadius: 2, yRadius: 2).fill()

        let sideBar2 = NSRect(x: sideRect.minX + 3, y: sideRect.maxY - 17, width: sideRect.width - 8, height: 3)
        previewTheme.inkTertiary.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: sideBar2, xRadius: 1.5, yRadius: 1.5).fill()

        let paneRect = NSRect(x: sideRect.maxX + 4, y: inner.minY, width: inner.maxX - sideRect.maxX - 4, height: inner.height)
        let panePath = NSBezierPath(roundedRect: paneRect, xRadius: 4, yRadius: 4)
        previewTheme.canvasBackground.setFill()
        panePath.fill()
        previewTheme.paneBorderOuter.setStroke()
        panePath.lineWidth = 0.75
        panePath.stroke()

        let accentPill = NSRect(x: paneRect.minX + 5, y: paneRect.maxY - 9, width: 14, height: 4.5)
        previewTheme.accent.setFill()
        NSBezierPath(roundedRect: accentPill, xRadius: 2, yRadius: 2).fill()

        let rowSel = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 19, width: paneRect.width - 8, height: 6)
        previewTheme.rowSelected.setFill()
        NSBezierPath(roundedRect: rowSel, xRadius: 2, yRadius: 2).fill()

        let row2 = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 28, width: (paneRect.width - 12) * 0.72, height: 4)
        previewTheme.inkSecondary.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: row2, xRadius: 1.5, yRadius: 1.5).fill()

        // 标题栏（画在底端 y: 4..18，居中排版）
        let titlePara = NSMutableParagraphStyle()
        titlePara.alignment = .center
        titlePara.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: isSelectedSwatch ? DesignTokens.fontMedium(10.5) : DesignTokens.fontSmall(10.5),
            .foregroundColor: isSelectedSwatch ? activeTheme.accent : previewTheme.inkPrimary,
            .paragraphStyle: titlePara,
        ]
        let labelStr = preset.rawValue as NSString
        labelStr.draw(
            with: NSRect(x: cardRect.minX + 4, y: cardRect.minY + 3, width: cardRect.width - 8, height: 14),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )

        if isSelectedSwatch {
            activeTheme.accent.setStroke()
            cardPath.lineWidth = 1.75
            cardPath.stroke()
        } else {
            (isHovered ? activeTheme.strokeStrong : activeTheme.hairline).setStroke()
            cardPath.lineWidth = DesignTokens.strokeHairline
            cardPath.stroke()
        }
    }
}

@MainActor
private final class PrefsSidebarCell: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "paintbrush", pointSize: 12, weight: .medium)
    private let titleLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(13))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 20, y: 0, width: 14, height: h)
        titleLbl.frame = NSRect(x: 42, y: 0, width: max(60, bounds.width - 52), height: h)
    }

    func configure(title: String, symbol: String, selected: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = symbol
        iconView.weight = selected ? .semibold : .medium
        iconView.accessibilityLabel = title
        iconView.tintColor = selected ? theme.accent : theme.inkSecondary
        titleLbl.stringValue = title
        titleLbl.font = selected ? DesignTokens.fontMedium(13) : DesignTokens.fontBody(13)
        titleLbl.textColor = theme.inkPrimary
    }
}

@MainActor
private final class ShortcutRowCell: NSTableCellView {
    private let catLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMicro(10), alignment: .center)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(12.5))
    private let pillBtn = GotooPillButton(title: "", style: .neutral)
    private let dividerLine = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pillBtn.controlSize = .small
        pillBtn.font = DesignTokens.fontMonoDigits(11)
        pillBtn.horizontalPadding = 8
        for v: NSView in [catLabel, titleLabel, pillBtn, dividerLine] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        catLabel.frame = NSRect(x: 8, y: 0, width: 52, height: h)
        pillBtn.frame = NSRect(x: w - 108, y: round(((h - 22) / 2) * 2) / 2, width: 96, height: 22)
        titleLabel.frame = NSRect(x: 66, y: 0, width: max(80, w - 182), height: h)
        dividerLine.frame = NSRect(x: 12, y: 0, width: max(40, w - 24), height: 0.5)
    }

    func configure(
        descriptor: ShortcutDescriptor,
        binding: KeyBinding,
        isRecording: Bool,
        isCustomized: Bool,
        showCategory: Bool,
        showDivider: Bool,
        rowIndex: Int,
        target: AnyObject?,
        action: Selector
    ) {
        let theme = AppState.shared.resolvedTheme
        catLabel.stringValue = showCategory ? descriptor.category : ""
        catLabel.textColor = theme.inkTertiary
        titleLabel.stringValue = descriptor.title
        titleLabel.textColor = theme.inkPrimary
        dividerLine.isHidden = !showDivider
        dividerLine.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.9 : 0.55)

        if isRecording {
            pillBtn.style = .accent
            pillBtn.isToggledOn = false
            pillBtn.title = "按下快捷键…"
        } else if binding.keyEquivalent.isEmpty {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = false
            pillBtn.title = "点击录制"
        } else {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = isCustomized
            pillBtn.title = binding.displayString
        }
        pillBtn.tag = rowIndex
        pillBtn.target = target
        pillBtn.action = action
        pillBtn.applyTheme()
        needsLayout = true
    }
}

@MainActor
private final class PrefsSidebarRowView: NSTableRowView {
    private var hovered = false

    override var isSelected: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let pill = bounds.insetBy(dx: 10, dy: 2)
        let path = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
        if isSelected {
            theme.sidebarSelected.setFill()
            path.fill()
        } else if hovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}
