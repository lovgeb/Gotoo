import AppKit
import GotooAI

/// 批量重命名窗口（上下文动态表单：仅显示当前规则所需参数 + 实时双向预览 + 正则/$n 模板/AI 语义 + 预置 + 撤销 + 日志）。
@MainActor
public final class BatchRenameWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let entries: [FileEntry]
    private var rule = BatchRenameRule()
    private var previews: [(old: String, new: String)] = []
    private var duplicateNames: Set<String> = []
    private var aiSuggestedByPath: [String: String] = [:]
    private var presets: [RenamePresetStore.Preset] = []

    public var onComplete: (([(from: URL, to: URL)]) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public var currentRuleForTesting: BatchRenameRule { rule }

    internal func selectModeForTesting(_ mode: BatchRenameRule.Mode) {
        modePopUp.selectCase(mode, in: BatchRenameRule.Mode.allCases)
        ruleChanged()
    }

    private let presetPopUp = GotooPopUpButton(frame: .zero)
    private let delPresetBtn = GotooPillButton(
        title: GotooL10n.text("batchRename.button.deletePreset", defaultValue: "Delete Preset"),
        style: .destructive
    )
    private let modePopUp = GotooPopUpButton(frame: .zero)
    private let extCheck = GotooCheckBox(
        title: GotooL10n.text("batchRename.check.includeExtension", defaultValue: "Include Extension"),
        isChecked: false
    )

    private let findField = GotooCapsuleTextField(frame: .zero)
    private let replaceField = GotooCapsuleTextField(frame: .zero)
    private let regexCheck = GotooCheckBox(
        title: GotooL10n.text("batchRename.check.regex", defaultValue: "Regex"),
        isChecked: false
    )
    private let addField = GotooCapsuleTextField(frame: .zero)
    private let positionPopUp = GotooPopUpButton(frame: .zero)

    private let rangeStartField = GotooCapsuleTextField(frame: .zero)
    private let rangeLengthField = GotooCapsuleTextField(frame: .zero)
    private let rangeActionPopUp = GotooPopUpButton(frame: .zero)
    private let rangeFromEndCheck = GotooCheckBox(
        title: GotooL10n.text("batchRename.check.fromEnd", defaultValue: "From End"),
        isChecked: false
    )

    private let startField = GotooCapsuleTextField(frame: .zero)
    private let stepField = GotooCapsuleTextField(frame: .zero)
    private let digitsField = GotooCapsuleTextField(frame: .zero)
    private let templateField = GotooCapsuleTextField(frame: .zero)

    private let casePopUp = GotooPopUpButton(frame: .zero)
    private let dateFormatField = GotooCapsuleTextField(frame: .zero)
    private let dateSourcePopUp = GotooPopUpButton(frame: .zero)
    private let aiAnalyzeButton = GotooPillButton(
        title: GotooL10n.text("batchRename.button.aiAnalyze", defaultValue: "AI Semantic Extract"),
        symbol: "sparkles",
        style: .accent
    )

    private let rulesCard = GotooCardView(frame: .zero)
    private let rulesScroll = GotooScrollView(frame: .zero)
    private let rulesDocView = NSView(frame: .zero)
    private let previewCard = GotooCardView(frame: .zero)
    private let previewTable = NSTableView(frame: .zero)
    private let previewScroll = GotooScrollView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let footerDivider = HairlineView(frame: .zero)
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let applyButton = GotooPillButton(
        title: GotooL10n.text("batchRename.button.apply", defaultValue: "Rename"),
        style: .accent
    )
    private var formLabels: [NSTextField] = []
    private var topBarRow1Views: [NSView] = []
    private var topBarRow2Views: [NSView] = []

    // 上下文参数容器，按当前 rule.mode 显示对应分组并动态收缩卡片高度
    private let topBar = NSView(frame: .zero)
    private let ctxFindReplaceRow = NSView(frame: .zero)
    private let ctxAddPosRow = NSView(frame: .zero)
    private let ctxRangeRow = NSView(frame: .zero)
    private let ctxSeqRow = NSView(frame: .zero)
    private let ctxTemplateRow = NSView(frame: .zero)
    private let ctxCaseRow = NSView(frame: .zero)
    private let ctxDateRow = NSView(frame: .zero)
    private let ctxAIRow = NSView(frame: .zero)

    private let findLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.find", defaultValue: "Find"))
    private let seqPosHost = NSView(frame: .zero)
    private let datePosHost = NSView(frame: .zero)
    private let addPosHost = NSView(frame: .zero)
    private let tplDateHost = NSView(frame: .zero)
    private let seqFieldsHost = NSView(frame: .zero)

    public init(entries: [FileEntry]) {
        self.entries = entries
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 590),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(
            format: GotooL10n.text("batchRename.window.title", defaultValue: "Batch Rename (%lld items)"),
            entries.count
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 660, height: 500)
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        reloadPresets()
        applyModeVisibility()
        refreshPreview(announce: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTextScale() {
        previewTable.rowHeight = DesignTokens.scaledRowHeight(25)
        if previewTable.numberOfRows > 0 {
            previewTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<previewTable.numberOfRows))
        }
        layoutCards()
        attachSharedControlsForMode()
        previewTable.reloadData()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        findLbl.textColor = theme.inkSecondary
        summaryLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        previewTable.gridColor = theme.hairline.scalingAlpha(by: 0.45)
        previewTable.headerView?.needsDisplay = true
        for field in [
            findField, replaceField, addField, rangeStartField, rangeLengthField,
            startField, stepField, digitsField, templateField, dateFormatField,
        ] {
            field.applyTheme()
        }
        rulesCard.needsDisplay = true
        previewCard.needsDisplay = true
        for view: NSView in [
            presetPopUp, delPresetBtn, modePopUp, extCheck, regexCheck, positionPopUp,
            rangeActionPopUp, rangeFromEndCheck, casePopUp, dateSourcePopUp,
            aiAnalyzeButton, cancelBtn, applyButton,
        ] {
            if let responsive = view as? any TextScaleResponsive {
                responsive.applyTextScale()
            } else {
                view.needsDisplay = true
            }
        }
        topBar.subviews.forEach { $0.needsDisplay = true }
        rulesScroll.applyThemeToScrollers()
        applyTextScale()
    }

    private func buildUI() {
        guard let window, let content = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        modePopUp.setCases(BatchRenameRule.Mode.allCases, selected: rule.mode, title: \.localizedTitle)
        positionPopUp.setCases(BatchRenameRule.AddPosition.allCases, selected: rule.addPosition, title: \.localizedTitle)
        positionPopUp.setAccessibilityLabel(
            GotooL10n.text("batchRename.accessibility.position", defaultValue: "Insert Position")
        )
        rangeActionPopUp.setCases(BatchRenameRule.RangeAction.allCases, selected: rule.rangeAction, title: \.localizedTitle)
        casePopUp.setCases(BatchRenameRule.CaseStyle.allCases, selected: rule.caseStyle, title: \.localizedTitle)
        dateSourcePopUp.setCases(BatchRenameRule.DateSource.allCases, selected: rule.dateSource, title: \.localizedTitle)
        dateSourcePopUp.setAccessibilityLabel(
            GotooL10n.text("batchRename.accessibility.dateSource", defaultValue: "Date Source")
        )

        for pop in [modePopUp, positionPopUp, rangeActionPopUp, casePopUp, dateSourcePopUp] {
            pop.onSelect = { [weak self] _, _ in
                self?.ruleChanged()
            }
        }
        extCheck.onToggle = { [weak self] _ in self?.ruleChanged() }
        regexCheck.onToggle = { [weak self] _ in self?.ruleChanged() }
        rangeFromEndCheck.onToggle = { [weak self] _ in self?.ruleChanged() }

        findField.placeholderString = GotooL10n.text("batchRename.placeholder.find", defaultValue: "Find text / regex pattern")
        replaceField.placeholderString = GotooL10n.text("batchRename.placeholder.replace", defaultValue: "Replace with (leave empty to remove)")
        addField.placeholderString = GotooL10n.text("batchRename.placeholder.add", defaultValue: "Or add text as prefix / suffix")
        rangeStartField.stringValue = "0"
        rangeLengthField.stringValue = "3"
        startField.stringValue = "1"
        stepField.stringValue = "1"
        digitsField.stringValue = "2"
        templateField.stringValue = "$name_$nnn"
        templateField.placeholderString = GotooL10n.text("batchRename.placeholder.template", defaultValue: "Variables: $name $ext $date $n/$nnn")
        dateFormatField.stringValue = "yyyy-MM-dd"

        for tf in [findField, replaceField, addField, rangeStartField, rangeLengthField, startField, stepField, digitsField, templateField, dateFormatField] {
            tf.font = DesignTokens.fontSmall(12)
            tf.onTextChanged = { [weak self] _ in
                self?.applyRuleFromControls(modeChanged: false)
            }
        }

        presetPopUp.onSelect = { [weak self] _, _ in
            self?.loadPreset()
        }

        let savePresetBtn = GotooPillButton(
            title: GotooL10n.text("batchRename.button.savePreset", defaultValue: "Save Preset…"),
            style: .neutral
        )
        savePresetBtn.controlSize = .small
        savePresetBtn.target = self
        savePresetBtn.action = #selector(savePreset)

        delPresetBtn.controlSize = .small
        delPresetBtn.target = self
        delPresetBtn.action = #selector(deletePreset)

        let openLogsBtn = GotooPillButton(
            title: GotooL10n.text("batchRename.button.openLogs", defaultValue: "Logs Folder"),
            style: .neutral
        )
        openLogsBtn.controlSize = .small
        openLogsBtn.target = self
        openLogsBtn.action = #selector(openLogsFolder)

        rulesCard.showsShadow = false
        previewCard.showsShadow = false
        content.addSubview(rulesCard)
        let cardW = content.bounds.width - 32
        rulesCard.frame = NSRect(x: 16, y: content.bounds.height - 170, width: cardW, height: 158)
        rulesCard.layoutSubtreeIfNeeded()
        rulesScroll.documentView = rulesDocView
        rulesScroll.hasVerticalScroller = true
        rulesScroll.drawsBackground = false
        rulesScroll.borderType = .noBorder
        rulesScroll.autoresizingMask = [.width, .height]
        rulesCard.contentContainer.addSubview(rulesScroll)
        let rc = rulesDocView

        func makeLbl(_ t: String, x: CGFloat, y: CGFloat, w: CGFloat? = nil, align: NSTextAlignment = .right) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            l.font = DesignTokens.fontSmall(11.5)
            l.textColor = theme.inkSecondary
            l.alignment = align
            let measuredW = ceil(l.intrinsicContentSize.width) + 4
            let finalW = max(w ?? 60, measuredW)
            l.frame = NSRect(x: x, y: y, width: finalW, height: 16)
            formLabels.append(l)
            return l
        }

        let labelColW: CGFloat = 64
        let fieldX: CGFloat = 82

        // 固定行 1（预置） & 固定行 2（方式 + 含扩展名）位于 rulesCard 顶部（动态高度在 layoutContextualCards 中分配）
        topBar.frame = NSRect(x: 0, y: 0, width: cardW, height: 74)
        topBar.autoresizingMask = [.width, .minYMargin]
        let pLbl = makeLbl(GotooL10n.text("batchRename.label.preset", defaultValue: "Preset"), x: 10, y: 46, w: labelColW)
        let saveBtnW = max(88, ceil(savePresetBtn.intrinsicContentSize.width) + 6)
        let delBtnW = max(76, ceil(delPresetBtn.intrinsicContentSize.width) + 6)
        let logsBtnW = max(80, ceil(openLogsBtn.intrinsicContentSize.width) + 6)
        let presetPopW = max(140, cardW - fieldX - saveBtnW - delBtnW - logsBtnW - 42)
        presetPopUp.frame = NSRect(x: fieldX, y: 40, width: presetPopW, height: 26)
        savePresetBtn.frame = NSRect(x: presetPopUp.frame.maxX + 8, y: 40, width: saveBtnW, height: 26)
        delPresetBtn.frame = NSRect(x: savePresetBtn.frame.maxX + 8, y: 40, width: delBtnW, height: 26)
        openLogsBtn.frame = NSRect(x: cardW - logsBtnW - 14, y: 40, width: logsBtnW, height: 26)
        openLogsBtn.autoresizingMask = [.minXMargin]

        let mLbl = makeLbl(GotooL10n.text("batchRename.label.mode", defaultValue: "Mode"), x: 10, y: 12, w: labelColW)
        modePopUp.frame = NSRect(x: fieldX, y: 6, width: 176, height: 26)
        let extCheckW = max(96, ceil(extCheck.intrinsicContentSize.width) + 8)
        extCheck.frame = NSRect(x: modePopUp.frame.maxX + 12, y: 9, width: extCheckW, height: 20)
        topBarRow1Views = [pLbl, presetPopUp, savePresetBtn, delPresetBtn, openLogsBtn]
        topBarRow2Views = [mLbl, modePopUp, extCheck]
        GotooAccessibilityHelpers.associateLabel(pLbl, with: presetPopUp)
        GotooAccessibilityHelpers.associateLabel(mLbl, with: modePopUp)
        for v: NSView in topBarRow1Views + topBarRow2Views {
            topBar.addSubview(v)
        }
        rc.addSubview(topBar)

        // 上下文行：查找/替换 (.addReplace, .remove)
        ctxFindReplaceRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxFindReplaceRow.autoresizingMask = [.width]
        findLbl.font = DesignTokens.fontSmall(11.5)
        findLbl.textColor = theme.inkSecondary
        findLbl.alignment = .right
        findLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        findField.frame = NSRect(x: fieldX, y: 3, width: 200, height: 28)
        let repLbl = makeLbl(GotooL10n.text("batchRename.label.replace", defaultValue: "Replace"), x: findField.frame.maxX + 8, y: 8, w: 50)
        repLbl.tag = 201
        let regexW = max(56, ceil(regexCheck.intrinsicContentSize.width) + 8)
        let replaceX = repLbl.frame.maxX + 6
        replaceField.frame = NSRect(x: replaceX, y: 3, width: max(120, cardW - replaceX - regexW - 22), height: 28)
        replaceField.autoresizingMask = [.width]
        regexCheck.frame = NSRect(x: cardW - regexW - 12, y: 7, width: regexW, height: 20)
        regexCheck.autoresizingMask = [.minXMargin]
        GotooAccessibilityHelpers.associateLabel(findLbl, with: findField)
        GotooAccessibilityHelpers.associateLabel(repLbl, with: replaceField)
        for v: NSView in [findLbl, findField, repLbl, replaceField, regexCheck] { ctxFindReplaceRow.addSubview(v) }
        rc.addSubview(ctxFindReplaceRow)

        // 上下文行：追加文本 & 位置 (.addReplace 次行)
        ctxAddPosRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxAddPosRow.autoresizingMask = [.width]
        let addLbl = makeLbl(GotooL10n.text("batchRename.label.add", defaultValue: "Add"), x: 10, y: 8, w: labelColW)
        addField.frame = NSRect(x: fieldX, y: 3, width: max(160, cardW - fieldX - 150), height: 28)
        addField.autoresizingMask = [.width]
        addPosHost.frame = NSRect(x: cardW - 140, y: 4, width: 126, height: 26)
        addPosHost.autoresizingMask = [.minXMargin]
        GotooAccessibilityHelpers.associateLabel(addLbl, with: addField)
        for v: NSView in [addLbl, addField, addPosHost] { ctxAddPosRow.addSubview(v) }
        rc.addSubview(ctxAddPosRow)

        // 上下文行：区间 (.range)
        ctxRangeRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxRangeRow.autoresizingMask = [.width]
        let rLbl = makeLbl(GotooL10n.text("batchRename.label.action", defaultValue: "Action"), x: 10, y: 8, w: labelColW)
        rangeActionPopUp.frame = NSRect(x: fieldX, y: 4, width: 146, height: 26)
        let rsLbl = makeLbl(GotooL10n.text("batchRename.label.start", defaultValue: "Start"), x: rangeActionPopUp.frame.maxX + 8, y: 8, w: 38)
        rangeStartField.frame = NSRect(x: rsLbl.frame.maxX + 6, y: 3, width: 52, height: 28)
        let rlLbl = makeLbl(GotooL10n.text("batchRename.label.length", defaultValue: "Length"), x: rangeStartField.frame.maxX + 8, y: 8, w: 46)
        rangeLengthField.frame = NSRect(x: rlLbl.frame.maxX + 6, y: 3, width: 52, height: 28)
        let fromEndW = max(92, ceil(rangeFromEndCheck.intrinsicContentSize.width) + 8)
        rangeFromEndCheck.frame = NSRect(x: rangeLengthField.frame.maxX + 10, y: 7, width: fromEndW, height: 20)
        GotooAccessibilityHelpers.associateLabel(rLbl, with: rangeActionPopUp)
        GotooAccessibilityHelpers.associateLabel(rsLbl, with: rangeStartField)
        GotooAccessibilityHelpers.associateLabel(rlLbl, with: rangeLengthField)
        for v: NSView in [rLbl, rangeActionPopUp, rsLbl, rangeStartField, rlLbl, rangeLengthField, rangeFromEndCheck] { ctxRangeRow.addSubview(v) }
        rc.addSubview(ctxRangeRow)

        // 上下文行：序号 (.sequence)
        ctxSeqRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxSeqRow.autoresizingMask = [.width]
        let sLbl = makeLbl(GotooL10n.text("batchRename.label.start", defaultValue: "Start"), x: 10, y: 8, w: labelColW)
        startField.frame = NSRect(x: fieldX, y: 3, width: 56, height: 28)
        let stLbl = makeLbl(GotooL10n.text("batchRename.label.step", defaultValue: "Step"), x: startField.frame.maxX + 8, y: 8, w: 38)
        stepField.frame = NSRect(x: stLbl.frame.maxX + 6, y: 3, width: 56, height: 28)
        let dLbl = makeLbl(GotooL10n.text("batchRename.label.digits", defaultValue: "Digits"), x: stepField.frame.maxX + 8, y: 8, w: 44)
        digitsField.frame = NSRect(x: dLbl.frame.maxX + 6, y: 3, width: 56, height: 28)
        seqPosHost.frame = NSRect(x: digitsField.frame.maxX + 10, y: 4, width: 126, height: 26)
        GotooAccessibilityHelpers.associateLabel(sLbl, with: startField)
        GotooAccessibilityHelpers.associateLabel(stLbl, with: stepField)
        GotooAccessibilityHelpers.associateLabel(dLbl, with: digitsField)
        for v: NSView in [sLbl, startField, stLbl, stepField, dLbl, digitsField, seqPosHost] { ctxSeqRow.addSubview(v) }
        rc.addSubview(ctxSeqRow)

        // 上下文行：模板 (.template)
        ctxTemplateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxTemplateRow.autoresizingMask = [.width]
        let tLbl = makeLbl(GotooL10n.text("batchRename.label.template", defaultValue: "Template"), x: 10, y: 8, w: labelColW)
        templateField.frame = NSRect(x: fieldX, y: 3, width: max(180, cardW - fieldX - 150), height: 28)
        templateField.autoresizingMask = [.width]
        tplDateHost.frame = NSRect(x: cardW - 140, y: 4, width: 126, height: 26)
        tplDateHost.autoresizingMask = [.minXMargin]
        GotooAccessibilityHelpers.associateLabel(tLbl, with: templateField)
        for v: NSView in [tLbl, templateField, tplDateHost] { ctxTemplateRow.addSubview(v) }
        rc.addSubview(ctxTemplateRow)

        // 上下文行：大小写 (.caseChange)
        ctxCaseRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxCaseRow.autoresizingMask = [.width]
        let cLbl = makeLbl(GotooL10n.text("batchRename.label.caseStyle", defaultValue: "Style"), x: 10, y: 8, w: labelColW)
        casePopUp.frame = NSRect(x: fieldX, y: 4, width: 176, height: 26)
        GotooAccessibilityHelpers.associateLabel(cLbl, with: casePopUp)
        for v: NSView in [cLbl, casePopUp] { ctxCaseRow.addSubview(v) }
        rc.addSubview(ctxCaseRow)

        // 上下文行：日期 (.date)
        ctxDateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxDateRow.autoresizingMask = [.width]
        let dfLbl = makeLbl(GotooL10n.text("batchRename.label.format", defaultValue: "Format"), x: 10, y: 8, w: labelColW)
        dateFormatField.frame = NSRect(x: fieldX, y: 3, width: 170, height: 28)
        datePosHost.frame = NSRect(x: dateFormatField.frame.maxX + 8, y: 4, width: 126, height: 26)
        seqFieldsHost.frame = NSRect(x: datePosHost.frame.maxX + 8, y: 4, width: 146, height: 26)
        GotooAccessibilityHelpers.associateLabel(dfLbl, with: dateFormatField)
        for v: NSView in [dfLbl, dateFormatField, datePosHost, seqFieldsHost] { ctxDateRow.addSubview(v) }
        rc.addSubview(ctxDateRow)

        // 上下文行：AI 语义重命名 (.aiSemantic)
        ctxAIRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxAIRow.autoresizingMask = [.width]
        aiAnalyzeButton.controlSize = .small
        aiAnalyzeButton.target = self
        aiAnalyzeButton.action = #selector(runAISemanticAnalysis)
        let aiBtnW = max(152, ceil(aiAnalyzeButton.intrinsicContentSize.width) + 10)
        aiAnalyzeButton.frame = NSRect(x: cardW - aiBtnW - 14, y: 4, width: aiBtnW, height: 26)
        aiAnalyzeButton.autoresizingMask = [.minXMargin]
        let aiHintLbl = makeLbl(GotooL10n.text("batchRename.label.template", defaultValue: "Template"), x: 10, y: 8, w: labelColW)
        ctxAIRow.addSubview(aiHintLbl)
        ctxAIRow.addSubview(aiAnalyzeButton)
        rc.addSubview(ctxAIRow)

        // 实时双向预览表
        previewTable.headerView = GotooTableHeaderView()
        previewTable.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(25, for: previewTable)
        previewTable.intercellSpacing = NSSize(width: 0, height: 1)
        previewTable.dataSource = self
        previewTable.delegate = self
        GotooAccessibilityHelpers.labelTable(
            previewTable,
            label: GotooL10n.text("batchRename.accessibility.previewTable", defaultValue: "Rename Preview List")
        )

        let oldColTitle = GotooL10n.text("batchRename.table.originalName", defaultValue: "Original Name")
        let c1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("old"))
        c1.headerCell = GotooTableHeaderCell(textCell: oldColTitle)
        c1.title = oldColTitle
        c1.width = 310
        c1.resizingMask = .autoresizingMask

        let newColTitle = GotooL10n.text("batchRename.table.previewName", defaultValue: "New Name Preview")
        let c2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("new"))
        c2.headerCell = GotooTableHeaderCell(textCell: newColTitle)
        c2.title = newColTitle
        c2.width = 340
        c2.resizingMask = .autoresizingMask

        previewTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        previewTable.selectionHighlightStyle = .none
        previewTable.gridStyleMask = [.solidHorizontalGridLineMask]
        previewTable.gridColor = theme.hairline.scalingAlpha(by: 0.45)
        previewTable.addTableColumn(c1)
        previewTable.addTableColumn(c2)

        previewScroll.documentView = previewTable
        previewScroll.hasVerticalScroller = true
        previewScroll.drawsBackground = false
        previewScroll.borderType = .noBorder

        content.addSubview(previewCard)
        previewScroll.autoresizingMask = [.width, .height]
        previewCard.contentContainer.addSubview(previewScroll)

        summaryLabel.font = DesignTokens.fontSmall(11.5)
        summaryLabel.textColor = theme.inkTertiary
        content.addSubview(summaryLabel)

        footerDivider.frame = NSRect(x: 0, y: 50, width: content.bounds.width, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        footerDivider.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(footerDivider)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(performRename)
        content.addSubview(cancelBtn)
        content.addSubview(applyButton)

        layoutCards()
    }

    private func attachSharedControlsForMode() {
        let fieldX: CGFloat = 82
        switch rule.mode {
        case .addReplace:
            positionPopUp.frame = addPosHost.bounds
            addPosHost.addSubview(positionPopUp)
        case .sequence:
            positionPopUp.frame = seqPosHost.bounds
            seqPosHost.addSubview(positionPopUp)
        case .date:
            positionPopUp.frame = datePosHost.bounds
            datePosHost.addSubview(positionPopUp)
            dateSourcePopUp.frame = seqFieldsHost.bounds
            seqFieldsHost.addSubview(dateSourcePopUp)
        case .template:
            dateSourcePopUp.frame = tplDateHost.bounds
            tplDateHost.addSubview(dateSourcePopUp)
            let fieldH = DesignTokens.scaledDimension(28)
            let fieldY = floor((ctxTemplateRow.bounds.height - fieldH) / 2)
            templateField.frame = NSRect(x: fieldX, y: fieldY, width: max(180, ctxTemplateRow.bounds.width - fieldX - 150), height: fieldH)
            ctxTemplateRow.addSubview(templateField)
        case .aiSemantic:
            let aiBtnW = aiAnalyzeButton.frame.width
            let fieldH = DesignTokens.scaledDimension(28)
            let fieldY = floor((ctxAIRow.bounds.height - fieldH) / 2)
            templateField.frame = NSRect(x: fieldX, y: fieldY, width: max(180, ctxAIRow.bounds.width - fieldX - aiBtnW - 24), height: fieldH)
            ctxAIRow.addSubview(templateField)
        default:
            break
        }
    }

    private func applyModeVisibility() {
        let mode = rule.mode
        let allCtx = [ctxFindReplaceRow, ctxAddPosRow, ctxRangeRow, ctxSeqRow, ctxTemplateRow, ctxCaseRow, ctxDateRow, ctxAIRow]
        allCtx.forEach { $0.isHidden = true }

        let findReplaceShow = (mode == .addReplace || mode == .remove)
        ctxFindReplaceRow.isHidden = !findReplaceShow
        findLbl.stringValue =
            (mode == .remove)
            ? GotooL10n.text("batchRename.label.remove", defaultValue: "Remove")
            : GotooL10n.text("batchRename.label.find", defaultValue: "Find")
        GotooAccessibilityHelpers.associateLabel(findLbl, with: findField)
        let isReplaceMode = (mode == .addReplace)
        ctxFindReplaceRow.viewWithTag(201)?.isHidden = !isReplaceMode
        replaceField.isHidden = !isReplaceMode

        ctxAddPosRow.isHidden = (mode != .addReplace)
        ctxRangeRow.isHidden = (mode != .range)
        ctxSeqRow.isHidden = (mode != .sequence)
        ctxTemplateRow.isHidden = (mode != .template)
        ctxCaseRow.isHidden = (mode != .caseChange)
        ctxDateRow.isHidden = (mode != .date)
        ctxAIRow.isHidden = (mode != .aiSemantic)

        layoutCards()
        attachSharedControlsForMode()
        rebuildKeyViewLoop()
    }

    private func scaleRowSubviews(in row: NSView, rowHeight: CGFloat) {
        let fieldH = DesignTokens.scaledDimension(28)
        let popH = DesignTokens.scaledDimension(26)
        let lblH = DesignTokens.scaledDimension(16)
        for sub in row.subviews {
            let targetH: CGFloat
            if sub is GotooCapsuleTextField {
                targetH = fieldH
            } else if let check = sub as? GotooCheckBox {
                targetH = DesignTokens.activeTextScale <= 1.0 ? 20 : max(DesignTokens.minPointerTarget, check.intrinsicContentSize.height)
            } else if sub is GotooPopUpButton || sub is GotooPillButton {
                targetH = popH
            } else if sub is NSTextField {
                targetH = lblH
            } else {
                targetH = popH
            }
            var f = sub.frame
            f.size.height = targetH
            f.origin.y = floor((rowHeight - targetH) / 2)
            sub.frame = f
        }
    }

    private func layoutCards() {
        guard let content = window?.contentView else { return }
        let W = content.bounds.width
        let H = content.bounds.height
        let cardW = W - 32
        let extraRows: CGFloat = (rule.mode == .addReplace) ? 2 : 1
        let topBarH = DesignTokens.scaledDimension(74)
        let ctxRowH = DesignTokens.scaledDimension(34)
        let ctxRowStep = DesignTokens.scaledDimension(36)
        let rulesContentH = DesignTokens.scaledDimension(86) + extraRows * ctxRowStep
        let maxRulesH = max(158, H - 220)
        let rulesH = DesignTokens.activeTextScale <= 1.0 ? rulesContentH : min(rulesContentH, maxRulesH)

        rulesCard.frame = NSRect(x: 16, y: H - rulesH - 12, width: cardW, height: rulesH)
        rulesCard.autoresizingMask = [.width, .minYMargin]
        rulesCard.layoutSubtreeIfNeeded()
        rulesScroll.frame = rulesCard.contentContainer.bounds
        let docW = max(cardW, rulesScroll.contentSize.width)
        let docH = max(rulesContentH, rulesScroll.contentSize.height)
        rulesDocView.frame = NSRect(x: 0, y: 0, width: docW, height: docH)

        topBar.frame = NSRect(x: 0, y: docH - topBarH - 2, width: docW, height: topBarH)
        let popH = DesignTokens.scaledDimension(26)
        let lblH = DesignTokens.scaledDimension(16)
        let checkH: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 20
            : max(DesignTokens.minPointerTarget, extCheck.intrinsicContentSize.height)
        let topRow1Y: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 40 : (topBarH - popH - 6)
        let topRow2Y: CGFloat = 6
        for (views, baseY) in [(topBarRow1Views, topRow1Y), (topBarRow2Views, topRow2Y)] {
            for sub in views {
                var f = sub.frame
                if sub is GotooCheckBox {
                    f.size.height = checkH
                    f.origin.y = baseY + floor((popH - checkH) / 2)
                } else if sub is NSTextField {
                    f.size.height = lblH
                    f.origin.y = baseY + floor((popH - lblH) / 2)
                } else {
                    f.size.height = popH
                    f.origin.y = baseY
                }
                sub.frame = f
            }
        }

        let row1Y = docH - topBarH - ctxRowStep - 4
        let row2Y = row1Y - ctxRowStep
        let ctxRows = [ctxFindReplaceRow, ctxAddPosRow, ctxRangeRow, ctxSeqRow, ctxTemplateRow, ctxCaseRow, ctxDateRow, ctxAIRow]
        for row in ctxRows {
            let y = (row === ctxAddPosRow) ? row2Y : row1Y
            row.frame = NSRect(x: 0, y: y, width: docW, height: ctxRowH)
            scaleRowSubviews(in: row, rowHeight: ctxRowH)
        }

        let btnH = DesignTokens.scaledDimension(28)
        let footerH = DesignTokens.activeTextScale <= 1.0 ? 50 : btnH + 22
        footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: 0.5)

        let previewBottom = footerH + 10
        let previewTop = rulesCard.frame.minY - 10
        previewCard.frame = NSRect(x: 16, y: previewBottom, width: cardW, height: max(120, previewTop - previewBottom))
        previewCard.autoresizingMask = [.width, .height]

        previewScroll.frame = previewCard.contentContainer.bounds.insetBy(dx: 2, dy: 4)
        if let first = previewTable.tableColumns.first {
            let totalW = max(200, previewScroll.contentSize.width)
            first.width = floor(totalW * 0.48)
            previewTable.tableColumns.last?.width = max(120, totalW - first.width - 4)
        }

        let applyW = max(92, ceil(applyButton.intrinsicContentSize.width) + 8)
        let cancelW = max(76, ceil(cancelBtn.intrinsicContentSize.width) + 8)
        let btnY: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 14 : floor((footerH - btnH) / 2)
        applyButton.frame = NSRect(x: W - applyW - 16, y: btnY, width: applyW, height: btnH)
        applyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.frame = NSRect(x: applyButton.frame.minX - cancelW - 8, y: btnY, width: cancelW, height: btnH)
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        let sumH = DesignTokens.scaledDimension(16)
        let sumY: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 20 : floor((footerH - sumH) / 2)
        summaryLabel.frame = NSRect(x: 16, y: sumY, width: max(120, cancelBtn.frame.minX - 28), height: sumH)
        summaryLabel.autoresizingMask = [.width, .maxYMargin]
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .batchRename)
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .batchRename)
        close()
    }

    private func reloadPresets() {
        presets = RenamePresetStore.loadAll()
        if presets.isEmpty {
            presetPopUp.setItems(
                [GotooL10n.text("batchRename.presets.empty", defaultValue: "No Saved Presets")],
                selectedIndex: 0
            )
            delPresetBtn.isEnabled = false
        } else {
            presetPopUp.setItems(presets.map(\.name), selectedIndex: 0)
            delPresetBtn.isEnabled = true
        }
    }

    @objc private func loadPreset() {
        guard !presets.isEmpty else { return }
        let idx = presetPopUp.indexOfSelectedItem
        guard idx >= 0, let p = presets[safe: idx] else { return }
        rule = p.rule
        modePopUp.selectCase(rule.mode, in: BatchRenameRule.Mode.allCases)
        extCheck.isChecked = rule.applyToExtension
        regexCheck.isChecked = rule.useRegex
        findField.stringValue = rule.findText
        replaceField.stringValue = rule.replaceText
        addField.stringValue = rule.addText
        positionPopUp.selectCase(rule.addPosition, in: BatchRenameRule.AddPosition.allCases)
        rangeStartField.stringValue = "\(rule.rangeStart)"
        rangeLengthField.stringValue = "\(rule.rangeLength)"
        rangeActionPopUp.selectCase(rule.rangeAction, in: BatchRenameRule.RangeAction.allCases)
        rangeFromEndCheck.isChecked = rule.rangeFromEnd
        startField.stringValue = "\(rule.sequenceStart)"
        stepField.stringValue = "\(rule.sequenceStep)"
        digitsField.stringValue = "\(rule.sequenceDigits)"
        templateField.stringValue = (rule.mode == .aiSemantic && !rule.aiPattern.isEmpty) ? rule.aiPattern : rule.templateText
        casePopUp.selectCase(rule.caseStyle, in: BatchRenameRule.CaseStyle.allCases)
        dateFormatField.stringValue = rule.dateFormat
        dateSourcePopUp.selectCase(rule.dateSource, in: BatchRenameRule.DateSource.allCases)
        applyModeVisibility()
        refreshPreview()
    }

    @objc private func savePreset() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: GotooL10n.text("batchRename.alert.savePreset.title", defaultValue: "Save Batch Rename Preset"),
                    message: GotooL10n.text("batchRename.alert.savePreset.message", defaultValue: "Enter preset name"),
                    initialValue: "",
                    placeholder: GotooL10n.text("batchRename.placeholder.presetName", defaultValue: "Preset Name"),
                    confirmTitle: GotooL10n.text("common.save", defaultValue: "Save"),
                    cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel")
                )
            else { return }
            self.ruleChanged()
            if RenamePresetStore.save(name: name, rule: self.rule) {
                self.reloadPresets()
                self.presetPopUp.selectItem(withTitle: name)
                let savedStatus = String(
                    format: GotooL10n.text("batchRename.status.presetSaved", defaultValue: "Saved preset \"%@\""),
                    name
                )
                self.summaryLabel.setAccessibleStatus(
                    savedStatus,
                    priority: .medium,
                    channel: .batchRename,
                    service: self.announcementService,
                    element: self.window
                )
                self.summaryLabel.textColor = AppState.shared.resolvedTheme.success
            }
        }
    }

    @objc private func deletePreset() {
        guard !presets.isEmpty else { return }
        let idx = presetPopUp.indexOfSelectedItem
        guard idx >= 0, let p = presets[safe: idx] else { return }
        RenamePresetStore.delete(id: p.id)
        reloadPresets()
    }

    @objc private func openLogsFolder() {
        try? FileManager.default.createDirectory(at: RenamePresetStore.logsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(RenamePresetStore.logsDirectory)
    }

    @objc private func ruleChanged() {
        let selectedMode = modePopUp.selectedCase(from: BatchRenameRule.Mode.allCases) ?? .addReplace
        let modeChanged = (selectedMode != rule.mode)
        applyRuleFromControls(modeChanged: modeChanged)
        if modeChanged {
            applyModeVisibility()
        }
    }

    private func applyRuleFromControls(modeChanged: Bool) {
        rule.mode = modePopUp.selectedCase(from: BatchRenameRule.Mode.allCases) ?? .addReplace
        rule.applyToExtension = extCheck.isChecked
        rule.useRegex = regexCheck.isChecked
        rule.findText = findField.stringValue
        rule.replaceText = replaceField.stringValue
        rule.addText = addField.stringValue
        rule.addPosition = positionPopUp.selectedCase(from: BatchRenameRule.AddPosition.allCases) ?? .prefix
        addField.isEnabled = (rule.mode == .addReplace && rule.findText.isEmpty)

        rule.rangeStart = max(0, Int(rangeStartField.stringValue) ?? 0)
        rule.rangeLength = max(0, Int(rangeLengthField.stringValue) ?? 0)
        rule.rangeAction = rangeActionPopUp.selectedCase(from: BatchRenameRule.RangeAction.allCases) ?? .remove
        rule.rangeFromEnd = rangeFromEndCheck.isChecked

        rule.sequenceStart = Int(startField.stringValue) ?? 1
        rule.sequenceStep = Int(stepField.stringValue) ?? 1
        rule.sequenceDigits = max(1, Int(digitsField.stringValue) ?? 2)
        rule.templateText = templateField.stringValue
        if rule.mode == .aiSemantic {
            if modeChanged {
                let initial = rule.aiPattern.isEmpty ? "{date}_{kind}_{topic}" : rule.aiPattern
                rule.aiPattern = initial
                templateField.stringValue = initial
            } else {
                rule.aiPattern = templateField.stringValue
            }
            aiSuggestedByPath.removeAll()
        }
        rule.caseStyle = casePopUp.selectedCase(from: BatchRenameRule.CaseStyle.allCases) ?? .lower
        rule.dateFormat = dateFormatField.stringValue.isEmpty ? "yyyy-MM-dd" : dateFormatField.stringValue
        rule.dateSource = dateSourcePopUp.selectedCase(from: BatchRenameRule.DateSource.allCases) ?? .current
        refreshPreview()
    }

    private var aiLastRenameResult: AIRenameResult?

    @objc private func runAISemanticAnalysis() {
        let state = AppState.shared
        let urls = entries.map(\.url)
        let pattern = rule.aiPattern
        aiAnalyzeButton.isEnabled = false
        aiLastRenameResult = nil
        summaryLabel.textColor = state.resolvedTheme.inkSecondary
        let analyzingStatus = GotooL10n.text("batchRename.status.aiAnalyzing", defaultValue: "Analyzing file contents with OCR and model…")
        summaryLabel.setAccessibleStatus(
            analyzingStatus,
            priority: .low,
            channel: .batchRename,
            service: announcementService,
            element: window
        )
        Task { [weak self] in
            let result = await state.aiCoordinator.suggestSemanticRenames(
                urls: urls,
                pattern: pattern,
                settings: state.settings.ai
            )
            await MainActor.run {
                guard let self else { return }
                self.aiAnalyzeButton.isEnabled = true
                self.aiLastRenameResult = result
                for item in result.suggestions {
                    self.aiSuggestedByPath[item.sourceURL.standardizedFileURL.path] = item.suggestedName
                }
                self.refreshPreview()
            }
        }
    }

    internal func setFindReplaceForTesting(find: String, replace: String) {
        findField.stringValue = find
        replaceField.stringValue = replace
        ruleChanged()
    }

    private func refreshPreview(announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        previews = entries.enumerated().map { idx, e in
            if rule.mode == .aiSemantic, let overrideName = aiSuggestedByPath[e.url.standardizedFileURL.path] {
                return (e.name, overrideName)
            }
            return (e.name, rule.apply(to: e, index: idx))
        }

        let changed = previews.filter { $0.old != $0.new }.count
        var seen = Set<String>()
        var dups = Set<String>()
        for p in previews {
            if !seen.insert(p.new).inserted {
                dups.insert(p.new)
            }
        }
        duplicateNames = dups
        previewTable.reloadData()

        if !dups.isEmpty {
            let sep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
            let duplicateMessage = String(
                format: GotooL10n.text("batchRename.status.duplicates", defaultValue: "Duplicate target names: %@"),
                dups.prefix(3).joined(separator: sep)
            )
            summaryLabel.setAccessibleStatus(
                duplicateMessage,
                priority: .high,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: announce
            )
            summaryLabel.textColor = theme.danger
            applyButton.isEnabled = false
        } else if rule.mode == .aiSemantic, let result = aiLastRenameResult {
            let engineKind =
                result.isCloudSuggestion
                ? GotooL10n.text("batchRename.engine.cloud", defaultValue: "Cloud Engine")
                : GotooL10n.text("batchRename.engine.local", defaultValue: "Local Engine")
            if let fallback = result.fallbackReason, !fallback.isEmpty {
                let fallbackMessage = String(
                    format: GotooL10n.text("batchRename.status.aiSummaryWithFallback", defaultValue: "Will rename %lld items · %@ %@ (%@)"),
                    changed,
                    engineKind,
                    result.providerName,
                    fallback
                )
                summaryLabel.setAccessibleStatus(
                    fallbackMessage,
                    priority: .low,
                    channel: .batchRename,
                    service: announcementService,
                    element: window,
                    announce: announce
                )
                summaryLabel.textColor = theme.warning.blendedToEnsureContrast(
                    over: theme.windowBackground,
                    minimumRatio: 4.5,
                    target: theme.inkPrimary
                )
            } else {
                let aiSummaryMessage = String(
                    format: GotooL10n.text("batchRename.status.aiSummary", defaultValue: "Will rename %lld of %lld items · %@ %@"),
                    changed,
                    entries.count,
                    engineKind,
                    result.providerName
                )
                summaryLabel.setAccessibleStatus(
                    aiSummaryMessage,
                    priority: .low,
                    channel: .batchRename,
                    service: announcementService,
                    element: window,
                    announce: announce
                )
                summaryLabel.textColor = theme.inkSecondary
            }
            applyButton.isEnabled = changed > 0
        } else {
            let summaryMessage = String(
                format: GotooL10n.text("batchRename.status.summary", defaultValue: "Will rename %lld of %lld items"),
                changed,
                entries.count
            )
            summaryLabel.setAccessibleStatus(
                summaryMessage,
                priority: .low,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: announce
            )
            summaryLabel.textColor = theme.inkSecondary
            applyButton.isEnabled = changed > 0
        }
    }

    @objc private func cancel() {
        announcementService.cancelPending(for: .batchRename)
        window?.close()
    }

    @objc private func performRename() {
        let mappings = entries.enumerated().map { idx, e in
            let newName: String
            if rule.mode == .aiSemantic, let overrideName = aiSuggestedByPath[e.url.standardizedFileURL.path] {
                newName = overrideName
            } else {
                newName = rule.apply(to: e, index: idx)
            }
            return (source: e.url, newName: newName)
        }
        applyButton.isEnabled = false
        let renamingStatus = GotooL10n.text("batchRename.status.renaming", defaultValue: "Renaming files…")
        summaryLabel.setAccessibleStatus(
            renamingStatus,
            priority: .low,
            channel: .batchRename,
            service: announcementService,
            element: window
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = FileService.batchRename(mappings: mappings)
            DispatchQueue.main.async {
                guard let self else { return }
                self.applyButton.isEnabled = true
                switch res {
                case .success(let done):
                    let logLines = done.map { "\($0.from.lastPathComponent) → \($0.to.lastPathComponent)" }
                    RenamePresetStore.writeLog(lines: logLines)
                    self.onComplete?(done)
                    self.window?.close()
                case .failure(let err):
                    self.refreshPreview(announce: false)
                    let failTitle = GotooL10n.text("batchRename.alert.failed", defaultValue: "Batch Rename Failed")
                    let failStatus = String(
                        format: GotooL10n.text("batchRename.status.failedInline", defaultValue: "Batch rename failed: %@"),
                        err.inlineSummary
                    )
                    self.summaryLabel.setAccessibleStatus(
                        failStatus,
                        priority: .high,
                        channel: .batchRename,
                        service: self.announcementService,
                        element: self.window
                    )
                    self.summaryLabel.textColor = AppState.shared.resolvedTheme.danger
                    UserFacingErrorMapper.presentAlert(title: failTitle, error: err, for: self.window)
                }
            }
        }
    }
}

extension BatchRenameWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { previews.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = previews[safe: row] else { return nil }
        let isNew = (tableColumn?.identifier.rawValue == "new")
        let cell = Reuse.cell(tableView, BatchRenamePreviewCell.self)
        let label = cell.previewLabel
        cell.setLeftInset(isNew ? 10 : 4)
        let theme = AppState.shared.resolvedTheme
        let changed = (item.old != item.new)
        label.stringValue = isNew ? (changed ? "→ \(item.new)" : item.new) : item.old
        if isNew && duplicateNames.contains(item.new) {
            label.textColor = theme.danger
            label.font = DesignTokens.fontMedium(12)
        } else if !changed {
            label.textColor = isNew ? theme.inkTertiary : theme.inkSecondary
            label.font = DesignTokens.fontSmall(12)
        } else if isNew {
            label.textColor = theme.accent
            label.font = DesignTokens.fontMedium(12)
        } else {
            label.textColor = theme.inkPrimary
            label.font = DesignTokens.fontSmall(12)
        }
        cell.needsLayout = true
        return cell
    }
}

@MainActor
private final class BatchRenamePreviewCell: NSTableCellView {
    let previewLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(12),
        lineBreakMode: .byTruncatingMiddle
    )
    private var leftInset: CGFloat = 4

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(previewLabel)
        textField = previewLabel
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setLeftInset(_ inset: CGFloat) {
        if leftInset != inset {
            leftInset = inset
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        previewLabel.frame = NSRect(
            x: leftInset,
            y: 0,
            width: max(40, bounds.width - leftInset - 4),
            height: bounds.height
        )
    }
}
