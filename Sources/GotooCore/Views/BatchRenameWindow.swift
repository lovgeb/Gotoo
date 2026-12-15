import AppKit
import GotooAI

/// 批量重命名窗口（上下文动态表单：仅显示当前规则所需参数 + 实时双向预览 + 正则/$n 模板/AI 语义 + 预置 + 撤销 + 日志）。
@MainActor
public final class BatchRenameWindowController: NSWindowController, GotooThemeable {

    private let entries: [FileEntry]
    private var rule = BatchRenameRule()
    private var previews: [(old: String, new: String)] = []
    private var duplicateNames: Set<String> = []
    private var aiSuggestedByPath: [String: String] = [:]
    private var presets: [RenamePresetStore.Preset] = []

    public var onComplete: (([(from: URL, to: URL)]) -> Void)?

    private let presetPopUp = GotooPopUpButton(frame: .zero)
    private let delPresetBtn = GotooPillButton(title: "删除预置", style: .destructive)
    private let modePopUp = GotooPopUpButton(frame: .zero)
    private let extCheck = GotooCheckBox(title: "含扩展名", isChecked: false)

    private let findField = GotooCapsuleTextField(frame: .zero)
    private let replaceField = GotooCapsuleTextField(frame: .zero)
    private let regexCheck = GotooCheckBox(title: "正则", isChecked: false)
    private let addField = GotooCapsuleTextField(frame: .zero)
    private let positionPopUp = GotooPopUpButton(frame: .zero)

    private let rangeStartField = GotooCapsuleTextField(frame: .zero)
    private let rangeLengthField = GotooCapsuleTextField(frame: .zero)
    private let rangeActionPopUp = GotooPopUpButton(frame: .zero)
    private let rangeFromEndCheck = GotooCheckBox(title: "从末尾", isChecked: false)

    private let startField = GotooCapsuleTextField(frame: .zero)
    private let stepField = GotooCapsuleTextField(frame: .zero)
    private let digitsField = GotooCapsuleTextField(frame: .zero)
    private let templateField = GotooCapsuleTextField(frame: .zero)

    private let casePopUp = GotooPopUpButton(frame: .zero)
    private let dateFormatField = GotooCapsuleTextField(frame: .zero)
    private let dateSourcePopUp = GotooPopUpButton(frame: .zero)
    private let aiAnalyzeButton = GotooPillButton(title: "AI 深度语义提取", symbol: "sparkles", style: .accent)

    private let rulesCard = GotooCardView(frame: .zero)
    private let previewCard = GotooCardView(frame: .zero)
    private let previewTable = NSTableView(frame: .zero)
    private let previewScroll = GotooScrollView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let footerDivider = HairlineView(frame: .zero)
    private let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private let applyButton = GotooPillButton(title: "执行重命名", style: .accent)
    private var formLabels: [NSTextField] = []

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

    private let findLbl = NSTextField(labelWithString: "查找")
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
        window.title = "批量重命名 (\(entries.count) 项)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 660, height: 500)
        super.init(window: window)
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        reloadPresets()
        applyModeVisibility()
        refreshPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
            view.needsDisplay = true
        }
        topBar.subviews.forEach { $0.needsDisplay = true }
        previewTable.reloadData()
    }

    private func buildUI() {
        guard let window, let content = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        modePopUp.setItems(BatchRenameRule.Mode.allCases.map(\.rawValue), selectedIndex: 0)
        positionPopUp.setItems(BatchRenameRule.AddPosition.allCases.map(\.rawValue), selectedIndex: 0)
        rangeActionPopUp.setItems(BatchRenameRule.RangeAction.allCases.map(\.rawValue), selectedIndex: 0)
        casePopUp.setItems(BatchRenameRule.CaseStyle.allCases.map(\.rawValue), selectedIndex: 0)
        dateSourcePopUp.setItems(BatchRenameRule.DateSource.allCases.map(\.rawValue), selectedIndex: 0)

        for pop in [modePopUp, positionPopUp, rangeActionPopUp, casePopUp, dateSourcePopUp] {
            pop.onSelect = { [weak self] _, _ in
                self?.ruleChanged()
            }
        }
        extCheck.onToggle = { [weak self] _ in self?.ruleChanged() }
        regexCheck.onToggle = { [weak self] _ in self?.ruleChanged() }
        rangeFromEndCheck.onToggle = { [weak self] _ in self?.ruleChanged() }

        findField.placeholderString = "查找文本 / 正则模式"
        replaceField.placeholderString = "替换为（留空即移除）"
        addField.placeholderString = "或直接在头部/末尾添加文本"
        rangeStartField.stringValue = "0"
        rangeLengthField.stringValue = "3"
        startField.stringValue = "1"
        stepField.stringValue = "1"
        digitsField.stringValue = "2"
        templateField.stringValue = "$name_$nnn"
        templateField.placeholderString = "变量: $name $ext $date $n/$nnn"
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

        let savePresetBtn = GotooPillButton(title: "存为预置…", style: .neutral)
        savePresetBtn.controlSize = .small
        savePresetBtn.target = self
        savePresetBtn.action = #selector(savePreset)

        delPresetBtn.controlSize = .small
        delPresetBtn.target = self
        delPresetBtn.action = #selector(deletePreset)

        let openLogsBtn = GotooPillButton(title: "日志目录", style: .neutral)
        openLogsBtn.controlSize = .small
        openLogsBtn.target = self
        openLogsBtn.action = #selector(openLogsFolder)

        rulesCard.showsShadow = false
        previewCard.showsShadow = false
        content.addSubview(rulesCard)
        let cardW = content.bounds.width - 32
        rulesCard.frame = NSRect(x: 16, y: content.bounds.height - 170, width: cardW, height: 158)
        rulesCard.layoutSubtreeIfNeeded()
        let rc = rulesCard.contentContainer

        func makeLbl(_ t: String, x: CGFloat, y: CGFloat, w: CGFloat = 52, align: NSTextAlignment = .right) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            l.font = DesignTokens.fontSmall(11.5)
            l.textColor = theme.inkSecondary
            l.alignment = align
            l.frame = NSRect(x: x, y: y, width: w, height: 16)
            formLabels.append(l)
            return l
        }

        // 固定行 1（预置） & 固定行 2（方式 + 含扩展名）位于 rulesCard 顶部（动态高度在 layoutContextualCards 中分配）
        topBar.frame = NSRect(x: 0, y: 0, width: cardW, height: 74)
        topBar.autoresizingMask = [.width, .minYMargin]
        let pLbl = makeLbl("预置", x: 10, y: 46)
        presetPopUp.frame = NSRect(x: 70, y: 40, width: 204, height: 26)
        savePresetBtn.frame = NSRect(x: 282, y: 40, width: 88, height: 26)
        delPresetBtn.frame = NSRect(x: 378, y: 40, width: 76, height: 26)
        openLogsBtn.frame = NSRect(x: cardW - 94, y: 40, width: 80, height: 26)
        openLogsBtn.autoresizingMask = [.minXMargin]

        let mLbl = makeLbl("方式", x: 10, y: 12)
        modePopUp.frame = NSRect(x: 70, y: 6, width: 176, height: 26)
        extCheck.frame = NSRect(x: 258, y: 9, width: 96, height: 20)
        for v: NSView in [pLbl, presetPopUp, savePresetBtn, delPresetBtn, openLogsBtn, mLbl, modePopUp, extCheck] {
            topBar.addSubview(v)
        }
        rc.addSubview(topBar)

        // 上下文行：查找/替换 (.addReplace, .remove)
        ctxFindReplaceRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxFindReplaceRow.autoresizingMask = [.width]
        findLbl.font = DesignTokens.fontSmall(11.5)
        findLbl.textColor = theme.inkSecondary
        findLbl.alignment = .right
        findLbl.frame = NSRect(x: 10, y: 8, width: 52, height: 16)
        findField.frame = NSRect(x: 70, y: 3, width: 230, height: 28)
        let repLbl = makeLbl("替换", x: 306, y: 8, w: 38)
        repLbl.tag = 201
        replaceField.frame = NSRect(x: 350, y: 3, width: max(120, cardW - 424), height: 28)
        replaceField.autoresizingMask = [.width]
        regexCheck.frame = NSRect(x: cardW - 64, y: 7, width: 50, height: 20)
        regexCheck.autoresizingMask = [.minXMargin]
        for v: NSView in [findLbl, findField, repLbl, replaceField, regexCheck] { ctxFindReplaceRow.addSubview(v) }
        rc.addSubview(ctxFindReplaceRow)

        // 上下文行：追加文本 & 位置 (.addReplace 次行)
        ctxAddPosRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxAddPosRow.autoresizingMask = [.width]
        let addLbl = makeLbl("追加", x: 10, y: 8)
        addField.frame = NSRect(x: 70, y: 3, width: max(160, cardW - 220), height: 28)
        addField.autoresizingMask = [.width]
        addPosHost.frame = NSRect(x: cardW - 140, y: 4, width: 126, height: 26)
        addPosHost.autoresizingMask = [.minXMargin]
        for v: NSView in [addLbl, addField, addPosHost] { ctxAddPosRow.addSubview(v) }
        rc.addSubview(ctxAddPosRow)

        // 上下文行：区间 (.range)
        ctxRangeRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxRangeRow.autoresizingMask = [.width]
        let rLbl = makeLbl("操作", x: 10, y: 8)
        rangeActionPopUp.frame = NSRect(x: 70, y: 4, width: 132, height: 26)
        let rsLbl = makeLbl("起始", x: 208, y: 8, w: 36)
        rangeStartField.frame = NSRect(x: 250, y: 3, width: 56, height: 28)
        let rlLbl = makeLbl("长度", x: 314, y: 8, w: 36)
        rangeLengthField.frame = NSRect(x: 356, y: 3, width: 56, height: 28)
        rangeFromEndCheck.frame = NSRect(x: 424, y: 7, width: 92, height: 20)
        for v: NSView in [rLbl, rangeActionPopUp, rsLbl, rangeStartField, rlLbl, rangeLengthField, rangeFromEndCheck] { ctxRangeRow.addSubview(v) }
        rc.addSubview(ctxRangeRow)

        // 上下文行：序号 (.sequence)
        ctxSeqRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxSeqRow.autoresizingMask = [.width]
        let sLbl = makeLbl("起始", x: 10, y: 8)
        startField.frame = NSRect(x: 70, y: 3, width: 56, height: 28)
        let stLbl = makeLbl("步长", x: 132, y: 8, w: 36)
        stepField.frame = NSRect(x: 174, y: 3, width: 56, height: 28)
        let dLbl = makeLbl("位数", x: 236, y: 8, w: 36)
        digitsField.frame = NSRect(x: 278, y: 3, width: 56, height: 28)
        seqPosHost.frame = NSRect(x: 344, y: 4, width: 126, height: 26)
        for v: NSView in [sLbl, startField, stLbl, stepField, dLbl, digitsField, seqPosHost] { ctxSeqRow.addSubview(v) }
        rc.addSubview(ctxSeqRow)

        // 上下文行：模板 (.template)
        ctxTemplateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxTemplateRow.autoresizingMask = [.width]
        let tLbl = makeLbl("模板", x: 10, y: 8)
        templateField.frame = NSRect(x: 70, y: 3, width: max(180, cardW - 210), height: 28)
        templateField.autoresizingMask = [.width]
        tplDateHost.frame = NSRect(x: cardW - 134, y: 4, width: 120, height: 26)
        tplDateHost.autoresizingMask = [.minXMargin]
        for v: NSView in [tLbl, templateField, tplDateHost] { ctxTemplateRow.addSubview(v) }
        rc.addSubview(ctxTemplateRow)

        // 上下文行：大小写 (.caseChange)
        ctxCaseRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxCaseRow.autoresizingMask = [.width]
        let cLbl = makeLbl("风格", x: 10, y: 8)
        casePopUp.frame = NSRect(x: 70, y: 4, width: 176, height: 26)
        for v: NSView in [cLbl, casePopUp] { ctxCaseRow.addSubview(v) }
        rc.addSubview(ctxCaseRow)

        // 上下文行：日期 (.date)
        ctxDateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxDateRow.autoresizingMask = [.width]
        let dfLbl = makeLbl("格式", x: 10, y: 8)
        dateFormatField.frame = NSRect(x: 70, y: 3, width: 170, height: 28)
        datePosHost.frame = NSRect(x: 248, y: 4, width: 126, height: 26)
        seqFieldsHost.frame = NSRect(x: 382, y: 4, width: 140, height: 26)
        for v: NSView in [dfLbl, dateFormatField, datePosHost, seqFieldsHost] { ctxDateRow.addSubview(v) }
        rc.addSubview(ctxDateRow)

        // 上下文行：AI 语义重命名 (.aiSemantic)
        ctxAIRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxAIRow.autoresizingMask = [.width]
        aiAnalyzeButton.controlSize = .small
        aiAnalyzeButton.target = self
        aiAnalyzeButton.action = #selector(runAISemanticAnalysis)
        aiAnalyzeButton.frame = NSRect(x: cardW - 166, y: 4, width: 152, height: 26)
        aiAnalyzeButton.autoresizingMask = [.minXMargin]
        let aiHintLbl = makeLbl("模板", x: 10, y: 8)
        ctxAIRow.addSubview(aiHintLbl)
        ctxAIRow.addSubview(aiAnalyzeButton)
        rc.addSubview(ctxAIRow)

        // 实时双向预览表
        previewTable.headerView = GotooTableHeaderView()
        previewTable.backgroundColor = .clear
        previewTable.rowHeight = 25
        previewTable.intercellSpacing = NSSize(width: 0, height: 1)
        previewTable.dataSource = self
        previewTable.delegate = self

        let c1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("old"))
        c1.headerCell = GotooTableHeaderCell(textCell: "原名称")
        c1.title = "原名称"
        c1.width = 310
        c1.resizingMask = .autoresizingMask

        let c2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("new"))
        c2.headerCell = GotooTableHeaderCell(textCell: "重命名预览")
        c2.title = "重命名预览"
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
            templateField.frame = NSRect(x: 70, y: 3, width: max(180, ctxTemplateRow.bounds.width - 210), height: 28)
            ctxTemplateRow.addSubview(templateField)
        case .aiSemantic:
            templateField.frame = NSRect(x: 70, y: 3, width: max(180, ctxAIRow.bounds.width - 246), height: 28)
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
        findLbl.stringValue = (mode == .remove) ? "移除" : "查找"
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
    }

    private func layoutCards() {
        guard let content = window?.contentView else { return }
        let W = content.bounds.width
        let H = content.bounds.height
        let cardW = W - 32
        let extraRows: CGFloat = (rule.mode == .addReplace) ? 2 : 1
        let rulesH: CGFloat = 86 + extraRows * 36

        rulesCard.frame = NSRect(x: 16, y: H - rulesH - 12, width: cardW, height: rulesH)
        rulesCard.autoresizingMask = [.width, .minYMargin]

        topBar.frame = NSRect(x: 0, y: rulesH - 76, width: cardW, height: 74)
        let row1Y = rulesH - 114
        let row2Y = rulesH - 150
        ctxFindReplaceRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxAddPosRow.frame = NSRect(x: 0, y: row2Y, width: cardW, height: 34)
        ctxRangeRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxSeqRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxTemplateRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxCaseRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxDateRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)
        ctxAIRow.frame = NSRect(x: 0, y: row1Y, width: cardW, height: 34)

        let previewBottom: CGFloat = 60
        let previewTop = rulesCard.frame.minY - 10
        previewCard.frame = NSRect(x: 16, y: previewBottom, width: cardW, height: max(120, previewTop - previewBottom))
        previewCard.autoresizingMask = [.width, .height]

        previewScroll.frame = previewCard.contentContainer.bounds.insetBy(dx: 2, dy: 4)
        if let first = previewTable.tableColumns.first {
            let totalW = max(200, previewScroll.contentSize.width)
            first.width = floor(totalW * 0.48)
            previewTable.tableColumns.last?.width = max(120, totalW - first.width - 4)
        }

        summaryLabel.frame = NSRect(x: 16, y: 20, width: W - 230, height: 16)
        summaryLabel.autoresizingMask = [.width, .maxYMargin]
        applyButton.frame = NSRect(x: W - 114, y: 14, width: 98, height: 28)
        applyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.frame = NSRect(x: W - 204, y: 14, width: 82, height: 28)
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    private func reloadPresets() {
        presets = RenamePresetStore.loadAll()
        if presets.isEmpty {
            presetPopUp.setItems(["无已存预置"], selectedIndex: 0)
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
        modePopUp.selectItem(withTitle: rule.mode.rawValue)
        extCheck.isChecked = rule.applyToExtension
        regexCheck.isChecked = rule.useRegex
        findField.stringValue = rule.findText
        replaceField.stringValue = rule.replaceText
        addField.stringValue = rule.addText
        positionPopUp.selectItem(withTitle: rule.addPosition.rawValue)
        rangeStartField.stringValue = "\(rule.rangeStart)"
        rangeLengthField.stringValue = "\(rule.rangeLength)"
        rangeActionPopUp.selectItem(withTitle: rule.rangeAction.rawValue)
        rangeFromEndCheck.isChecked = rule.rangeFromEnd
        startField.stringValue = "\(rule.sequenceStart)"
        stepField.stringValue = "\(rule.sequenceStep)"
        digitsField.stringValue = "\(rule.sequenceDigits)"
        templateField.stringValue = (rule.mode == .aiSemantic && !rule.aiPattern.isEmpty) ? rule.aiPattern : rule.templateText
        casePopUp.selectItem(withTitle: rule.caseStyle.rawValue)
        dateFormatField.stringValue = rule.dateFormat
        dateSourcePopUp.selectItem(withTitle: rule.dateSource.rawValue)
        applyModeVisibility()
        refreshPreview()
    }

    @objc private func savePreset() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: "保存批量重命名预置",
                    message: "输入预置名称",
                    initialValue: "",
                    placeholder: "预置名称",
                    confirmTitle: "保存"
                )
            else { return }
            self.ruleChanged()
            if RenamePresetStore.save(name: name, rule: self.rule) {
                self.reloadPresets()
                self.presetPopUp.selectItem(withTitle: name)
                self.summaryLabel.stringValue = "已保存预置「\(name)」"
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
        let selectedMode = BatchRenameRule.Mode(rawValue: modePopUp.titleOfSelectedItem ?? "") ?? .addReplace
        let modeChanged = (selectedMode != rule.mode)
        applyRuleFromControls(modeChanged: modeChanged)
        if modeChanged {
            applyModeVisibility()
        }
    }

    private func applyRuleFromControls(modeChanged: Bool) {
        rule.mode = BatchRenameRule.Mode(rawValue: modePopUp.titleOfSelectedItem ?? "") ?? .addReplace
        rule.applyToExtension = extCheck.isChecked
        rule.useRegex = regexCheck.isChecked
        rule.findText = findField.stringValue
        rule.replaceText = replaceField.stringValue
        rule.addText = addField.stringValue
        rule.addPosition = BatchRenameRule.AddPosition(rawValue: positionPopUp.titleOfSelectedItem ?? "") ?? .prefix
        addField.isEnabled = (rule.mode == .addReplace && rule.findText.isEmpty)

        rule.rangeStart = max(0, Int(rangeStartField.stringValue) ?? 0)
        rule.rangeLength = max(0, Int(rangeLengthField.stringValue) ?? 0)
        rule.rangeAction = BatchRenameRule.RangeAction(rawValue: rangeActionPopUp.titleOfSelectedItem ?? "") ?? .remove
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
        rule.caseStyle = BatchRenameRule.CaseStyle(rawValue: casePopUp.titleOfSelectedItem ?? "") ?? .lower
        rule.dateFormat = dateFormatField.stringValue.isEmpty ? "yyyy-MM-dd" : dateFormatField.stringValue
        rule.dateSource = BatchRenameRule.DateSource(rawValue: dateSourcePopUp.titleOfSelectedItem ?? "") ?? .current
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
        summaryLabel.stringValue = "正在通过 OCR 与模型分析文件内容…"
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

    private func refreshPreview() {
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
            summaryLabel.stringValue = "存在重复目标名称：\(dups.prefix(3).joined(separator: "、"))"
            summaryLabel.textColor = theme.danger
            applyButton.isEnabled = false
        } else if rule.mode == .aiSemantic, let result = aiLastRenameResult {
            let engineKind = result.isCloudSuggestion ? "云端引擎" : "本地引擎"
            if let fallback = result.fallbackReason, !fallback.isEmpty {
                summaryLabel.stringValue = "将重命名 \(changed) 项 · \(engineKind) \(result.providerName)（\(fallback)）"
                summaryLabel.textColor = theme.warning.blendedToEnsureContrast(
                    over: theme.windowBackground,
                    minimumRatio: 4.5,
                    target: theme.inkPrimary
                )
            } else {
                summaryLabel.stringValue = "将重命名 \(changed) 项（共 \(entries.count) 项）· \(engineKind) \(result.providerName)"
                summaryLabel.textColor = theme.inkSecondary
            }
            applyButton.isEnabled = changed > 0
        } else {
            summaryLabel.stringValue = "将重命名 \(changed) 项（共 \(entries.count) 项）"
            summaryLabel.textColor = theme.inkSecondary
            applyButton.isEnabled = changed > 0
        }
    }

    @objc private func cancel() { window?.close() }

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
        summaryLabel.stringValue = "正在执行批量重命名…"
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
                    self.refreshPreview()
                    self.summaryLabel.stringValue = "批量重命名失败：\(err.inlineSummary)"
                    self.summaryLabel.textColor = AppState.shared.resolvedTheme.danger
                    UserFacingErrorMapper.presentAlert(title: "批量重命名失败", error: err, for: self.window)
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
        let cell = Reuse.cell(tableView, NSTableCellView.self)
        let label: NSTextField
        if let existing = cell.textField {
            label = existing
        } else {
            let tf = NSTextField(labelWithString: "")
            tf.font = DesignTokens.fontSmall(12)
            tf.lineBreakMode = .byTruncatingMiddle
            tf.frame = NSRect(x: isNew ? 10 : 4, y: 4, width: isNew ? 280 : 286, height: 16)
            tf.autoresizingMask = [.width]
            cell.addSubview(tf)
            cell.textField = tf
            label = tf
        }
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
        return cell
    }
}
