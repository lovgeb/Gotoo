import AppKit
import GotooAI

/// 批量重命名窗口（多规则可堆叠管线 + 上下文动态表单 + 实时双向预览 + EXIF/正则/$n/AI 语义 + 远程/云端协议调度 + 预置 + 日志）。
@MainActor
public final class BatchRenameWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let entries: [FileEntry]
    private let targetContext: BatchRenameTargetContext
    private var steps: [BatchRenameStep] = [BatchRenameStep()]
    private var selectedStepIndex: Int = 0
    private var previews: [(old: String, new: String)] = []
    private var duplicateNames: Set<String> = []
    private var collisionNames: Set<String> = []
    private var invalidNames: Set<String> = []
    private var aiSuggestedByPath: [String: String] = [:]
    private var exifMetadataByPath: [String: BatchRenameFileMetadata] = [:]
    private var hasLoadedExifMetadata = false
    private var isLoadingExif = false
    private var isExecutingRename = false
    private var exifLoadTask: Task<Void, Never>?
    private var activeExecutionTask: Task<Void, Never>?
    private var presets: [RenamePresetStore.Preset] = []

    public var onComplete: (([(from: URL, to: URL)]) -> Void)?
    public var onBatchComplete: ((BatchRenameExecutionResult) -> Void)?
    public var executorHooks = BatchRenameExecutorHooks()
    public var announcementService: AccessibilityAnnouncementService = .shared

    private var rule: BatchRenameRule {
        get {
            guard steps.indices.contains(selectedStepIndex) else { return BatchRenameRule() }
            return steps[selectedStepIndex].rule
        }
        set {
            if steps.isEmpty {
                steps = [BatchRenameStep(rule: newValue)]
                selectedStepIndex = 0
            } else {
                let idx = max(0, min(selectedStepIndex, steps.count - 1))
                selectedStepIndex = idx
                steps[idx].rule = newValue
            }
        }
    }

    public var currentRuleForTesting: BatchRenameRule { rule }
    public var currentStepsForTesting: [BatchRenameStep] { steps }

    internal func selectModeForTesting(_ mode: BatchRenameRule.Mode) {
        modePopUp.selectCase(mode, in: BatchRenameRule.Mode.allCases)
        ruleChanged()
    }

    internal func addStepForTesting(_ newRule: BatchRenameRule = BatchRenameRule()) {
        steps.append(BatchRenameStep(rule: newRule))
        selectedStepIndex = steps.count - 1
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        refreshPreview(announce: false)
    }

    internal func removeStepForTesting(at index: Int) {
        removeStep(at: index)
    }

    internal func toggleStepForTesting(at index: Int) {
        guard steps.indices.contains(index) else { return }
        steps[index].isEnabled.toggle()
        rebuildPipelineRows()
        scheduleExifLoadIfNeeded()
        refreshPreview(announce: false)
    }

    internal func moveStepForTesting(from source: Int, to destination: Int) {
        moveStep(from: source, to: destination)
    }

    internal func selectStepForTesting(at index: Int) {
        selectStep(at: index)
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
    private let addRuleBtn = GotooPillButton(
        title: GotooL10n.text("batchRename.button.addRule", defaultValue: "Add Rule"),
        symbol: "plus",
        style: .neutral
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
    private let pipelineContainer = NSView(frame: .zero)
    private var pipelineRowViews: [BatchRenameStepRowView] = []
    private let previewCard = GotooCardView(frame: .zero)
    private let previewTable = NSTableView(frame: .zero)
    private let previewScroll = GotooScrollView(frame: .zero)
    private let progressSpinner = NSProgressIndicator(frame: .zero)
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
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

    // 上下文参数容器，按当前选中步骤的 rule.mode 显示对应分组并动态收缩卡片高度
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

    public init(entries: [FileEntry], context: BatchRenameTargetContext = .local) {
        self.entries = entries
        self.targetContext = context
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(
            format: GotooL10n.text("batchRename.window.title", defaultValue: "Batch Rename (%lld items)"),
            entries.count
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 660, height: 530)
        super.init(window: window)
        window.delegate = self
        buildUI()
        rebuildPipelineRows()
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
        for row in pipelineRowViews {
            row.applyTextScale()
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
        for row in pipelineRowViews {
            row.applyTheme()
        }
        rulesCard.needsDisplay = true
        previewCard.needsDisplay = true
        for view: NSView in [
            presetPopUp, delPresetBtn, modePopUp, extCheck, addRuleBtn, regexCheck, positionPopUp,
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

        addRuleBtn.controlSize = .small
        addRuleBtn.target = self
        addRuleBtn.action = #selector(addRuleStep)

        findField.placeholderString = GotooL10n.text("batchRename.placeholder.find", defaultValue: "Find text / regex pattern")
        replaceField.placeholderString = GotooL10n.text("batchRename.placeholder.replace", defaultValue: "Replace with (leave empty to remove)")
        addField.placeholderString = GotooL10n.text("batchRename.placeholder.add", defaultValue: "Or add text as prefix / suffix")
        rangeStartField.stringValue = "0"
        rangeLengthField.stringValue = "3"
        startField.stringValue = "1"
        stepField.stringValue = "1"
        digitsField.stringValue = "2"
        templateField.stringValue = "$name_$nnn"
        templateField.placeholderString = GotooL10n.text(
            "batchRename.placeholder.templateWithExif",
            defaultValue: "Variables: $name $ext $date $exifDate $camera $width $height $n/$nnn"
        )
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
        rulesCard.frame = NSRect(x: 16, y: content.bounds.height - 220, width: cardW, height: 208)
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

        // 固定行 1（预置） & 固定行 2（方式 + 含扩展名 + 添加规则）位于 rulesCard 顶部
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
        let addRuleW = max(92, ceil(addRuleBtn.fittingSize.width) + 6)
        addRuleBtn.frame = NSRect(x: cardW - addRuleW - 14, y: 6, width: addRuleW, height: 26)
        addRuleBtn.autoresizingMask = [.minXMargin]
        topBarRow1Views = [pLbl, presetPopUp, savePresetBtn, delPresetBtn, openLogsBtn]
        topBarRow2Views = [mLbl, modePopUp, extCheck, addRuleBtn]
        GotooAccessibilityHelpers.associateLabel(pLbl, with: presetPopUp)
        GotooAccessibilityHelpers.associateLabel(mLbl, with: modePopUp)
        for v: NSView in topBarRow1Views + topBarRow2Views {
            topBar.addSubview(v)
        }
        rc.addSubview(topBar)

        // 多步骤规则管线列表容器
        pipelineContainer.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        pipelineContainer.autoresizingMask = [.width]
        rc.addSubview(pipelineContainer)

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
        templateField.frame = NSRect(x: fieldX, y: 3, width: max(180, cardW - fieldX - 160), height: 28)
        templateField.autoresizingMask = [.width]
        tplDateHost.frame = NSRect(x: cardW - 150, y: 4, width: 136, height: 26)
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
        seqFieldsHost.frame = NSRect(x: datePosHost.frame.maxX + 8, y: 4, width: 160, height: 26)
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

        progressSpinner.style = .spinning
        progressSpinner.controlSize = .small
        progressSpinner.isDisplayedWhenStopped = false
        progressSpinner.isHidden = true
        content.addSubview(progressSpinner)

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

    private func rebuildPipelineRows() {
        for view in pipelineRowViews {
            view.removeFromSuperview()
        }
        pipelineRowViews.removeAll()

        let canRemove = steps.count > 1
        for (idx, step) in steps.enumerated() {
            let row = BatchRenameStepRowView(
                index: idx,
                totalCount: steps.count,
                step: step,
                isSelected: idx == selectedStepIndex,
                canRemove: canRemove
            )
            row.onSelect = { [weak self] in
                self?.selectStep(at: idx)
            }
            row.onToggleEnabled = { [weak self] enabled in
                guard let self, self.steps.indices.contains(idx) else { return }
                self.steps[idx].isEnabled = enabled
                self.scheduleExifLoadIfNeeded()
                self.refreshPreview()
            }
            row.onMoveUp = { [weak self] in
                self?.moveStep(from: idx, to: idx - 1)
            }
            row.onMoveDown = { [weak self] in
                self?.moveStep(from: idx, to: idx + 1)
            }
            row.onRemove = { [weak self] in
                self?.removeStep(at: idx)
            }
            pipelineContainer.addSubview(row)
            pipelineRowViews.append(row)
        }
        layoutCards()
        rebuildKeyViewLoop()
    }

    private func updatePipelineRowTitles() {
        for (idx, row) in pipelineRowViews.enumerated() where steps.indices.contains(idx) {
            row.updateDisplay(
                index: idx,
                totalCount: steps.count,
                step: steps[idx],
                isSelected: idx == selectedStepIndex,
                canRemove: steps.count > 1
            )
        }
    }

    @objc private func addRuleStep() {
        guard !isExecutingRename else { return }
        var newRule = BatchRenameRule()
        if steps.count == 1 && steps[0].rule.mode == .addReplace {
            newRule.mode = .caseChange
        } else if steps.count == 2 {
            newRule.mode = .sequence
        }
        steps.append(BatchRenameStep(rule: newRule))
        selectedStepIndex = steps.count - 1
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        scheduleExifLoadIfNeeded()
        refreshPreview()
    }

    private func selectStep(at index: Int) {
        guard steps.indices.contains(index), !isExecutingRename else { return }
        selectedStepIndex = index
        syncControlsFromSelectedStep()
        updatePipelineRowTitles()
        applyModeVisibility()
        refreshPreview(announce: false)
    }

    private func removeStep(at index: Int) {
        guard steps.count > 1, steps.indices.contains(index), !isExecutingRename else { return }
        steps.remove(at: index)
        if selectedStepIndex >= steps.count {
            selectedStepIndex = steps.count - 1
        } else if selectedStepIndex > index {
            selectedStepIndex -= 1
        }
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        refreshPreview()
    }

    private func moveStep(from source: Int, to destination: Int) {
        guard !isExecutingRename,
            steps.indices.contains(source),
            steps.indices.contains(destination),
            source != destination
        else { return }
        let moved = steps.remove(at: source)
        steps.insert(moved, at: destination)
        if selectedStepIndex == source {
            selectedStepIndex = destination
        } else if source < selectedStepIndex && selectedStepIndex <= destination {
            selectedStepIndex -= 1
        } else if destination <= selectedStepIndex && selectedStepIndex < source {
            selectedStepIndex += 1
        }
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        refreshPreview()
    }

    private func syncControlsFromSelectedStep() {
        let current = rule
        modePopUp.selectCase(current.mode, in: BatchRenameRule.Mode.allCases)
        extCheck.isChecked = current.applyToExtension
        regexCheck.isChecked = current.useRegex
        findField.stringValue = current.findText
        replaceField.stringValue = current.replaceText
        addField.stringValue = current.addText
        addField.isEnabled = (current.mode == .addReplace && current.findText.isEmpty)
        positionPopUp.selectCase(current.addPosition, in: BatchRenameRule.AddPosition.allCases)
        rangeStartField.stringValue = "\(current.rangeStart)"
        rangeLengthField.stringValue = "\(current.rangeLength)"
        rangeActionPopUp.selectCase(current.rangeAction, in: BatchRenameRule.RangeAction.allCases)
        rangeFromEndCheck.isChecked = current.rangeFromEnd
        startField.stringValue = "\(current.sequenceStart)"
        stepField.stringValue = "\(current.sequenceStep)"
        digitsField.stringValue = "\(current.sequenceDigits)"
        templateField.stringValue = (current.mode == .aiSemantic && !current.aiPattern.isEmpty) ? current.aiPattern : current.templateText
        casePopUp.selectCase(current.caseStyle, in: BatchRenameRule.CaseStyle.allCases)
        dateFormatField.stringValue = current.dateFormat
        dateSourcePopUp.selectCase(current.dateSource, in: BatchRenameRule.DateSource.allCases)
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
            templateField.frame = NSRect(x: fieldX, y: fieldY, width: max(180, ctxTemplateRow.bounds.width - fieldX - 160), height: fieldH)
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
        let stepRowH = DesignTokens.scaledDimension(28)
        let stepSpacing: CGFloat = 4
        let pipelineH = CGFloat(max(1, pipelineRowViews.count)) * (stepRowH + stepSpacing) + 4
        let ctxRowH = DesignTokens.scaledDimension(34)
        let ctxRowStep = DesignTokens.scaledDimension(36)
        let rulesContentH = DesignTokens.scaledDimension(86) + pipelineH + extraRows * ctxRowStep
        let maxRulesH = max(196, H - 240)
        let rulesH = min(rulesContentH, maxRulesH)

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
        let addRuleW = max(92, ceil(addRuleBtn.fittingSize.width) + 6)
        addRuleBtn.frame = NSRect(x: docW - addRuleW - 14, y: topRow2Y, width: addRuleW, height: popH)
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

        let pipelineY = docH - topBarH - pipelineH - 4
        pipelineContainer.frame = NSRect(x: 12, y: pipelineY, width: max(200, docW - 24), height: pipelineH)
        var cursorY = pipelineH - stepRowH - 2
        for row in pipelineRowViews {
            row.frame = NSRect(x: 0, y: cursorY, width: pipelineContainer.bounds.width, height: stepRowH)
            row.layoutSubtreeIfNeeded()
            cursorY -= (stepRowH + stepSpacing)
        }

        let row1Y = pipelineY - ctxRowStep - 2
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

        let spinnerSize: CGFloat = 16
        let spinnerY = floor((footerH - spinnerSize) / 2)
        progressSpinner.frame = NSRect(x: 16, y: spinnerY, width: spinnerSize, height: spinnerSize)
        progressSpinner.autoresizingMask = [.maxYMargin]

        let sumX: CGFloat = progressSpinner.isHidden ? 16 : 38
        summaryLabel.frame = NSRect(x: sumX, y: 0, width: max(120, cancelBtn.frame.minX - sumX - 12), height: footerH)
        summaryLabel.autoresizingMask = [.width, .maxYMargin]
    }

    public func windowWillClose(_ notification: Notification) {
        exifLoadTask?.cancel()
        activeExecutionTask?.cancel()
        announcementService.cancelPending(for: .batchRename)
    }

    public override func cancelOperation(_ sender: Any?) {
        if isExecutingRename {
            activeExecutionTask?.cancel()
            return
        }
        exifLoadTask?.cancel()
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
        guard !presets.isEmpty, !isExecutingRename else { return }
        let idx = presetPopUp.indexOfSelectedItem
        guard idx >= 0, let p = presets[safe: idx] else { return }
        let loadedRules = p.rules.isEmpty ? [p.rule] : p.rules
        steps = loadedRules.map { BatchRenameStep(rule: $0) }
        selectedStepIndex = 0
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        scheduleExifLoadIfNeeded()
        refreshPreview()
    }

    @objc private func savePreset() {
        guard !isExecutingRename else { return }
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
            let rulesToSave = self.steps.map(\.rule)
            if RenamePresetStore.save(name: name, rules: rulesToSave) {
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
        guard !presets.isEmpty, !isExecutingRename else { return }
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
        var edited = rule
        edited.mode = modePopUp.selectedCase(from: BatchRenameRule.Mode.allCases) ?? .addReplace
        edited.applyToExtension = extCheck.isChecked
        edited.useRegex = regexCheck.isChecked
        edited.findText = findField.stringValue
        edited.replaceText = replaceField.stringValue
        edited.addText = addField.stringValue
        edited.addPosition = positionPopUp.selectedCase(from: BatchRenameRule.AddPosition.allCases) ?? .prefix
        addField.isEnabled = (edited.mode == .addReplace && edited.findText.isEmpty)

        edited.rangeStart = max(0, Int(rangeStartField.stringValue) ?? 0)
        edited.rangeLength = max(0, Int(rangeLengthField.stringValue) ?? 0)
        edited.rangeAction = rangeActionPopUp.selectedCase(from: BatchRenameRule.RangeAction.allCases) ?? .remove
        edited.rangeFromEnd = rangeFromEndCheck.isChecked

        edited.sequenceStart = Int(startField.stringValue) ?? 1
        edited.sequenceStep = Int(stepField.stringValue) ?? 1
        edited.sequenceDigits = max(1, Int(digitsField.stringValue) ?? 2)
        edited.templateText = templateField.stringValue
        if edited.mode == .aiSemantic {
            if modeChanged {
                let initial = edited.aiPattern.isEmpty ? "{date}_{kind}_{topic}" : edited.aiPattern
                edited.aiPattern = initial
                templateField.stringValue = initial
            } else {
                edited.aiPattern = templateField.stringValue
            }
            aiSuggestedByPath.removeAll()
        }
        edited.caseStyle = casePopUp.selectedCase(from: BatchRenameRule.CaseStyle.allCases) ?? .lower
        edited.dateFormat = dateFormatField.stringValue.isEmpty ? "yyyy-MM-dd" : dateFormatField.stringValue
        edited.dateSource = dateSourcePopUp.selectedCase(from: BatchRenameRule.DateSource.allCases) ?? .current
        rule = edited
        updatePipelineRowTitles()
        scheduleExifLoadIfNeeded()
        refreshPreview()
    }

    private func scheduleExifLoadIfNeeded() {
        guard !targetContext.isRemoteOrCloud,
            BatchRenamePipeline.anyStepUsesExif(steps),
            !hasLoadedExifMetadata,
            !isLoadingExif
        else { return }

        let localURLs = entries.filter { !$0.isDirectory && !$0.isRemote && $0.url.isFileURL }.map(\.url)
        guard !localURLs.isEmpty else {
            hasLoadedExifMetadata = true
            return
        }

        isLoadingExif = true
        exifLoadTask?.cancel()
        exifLoadTask = Task { @MainActor [weak self] in
            let loaded: [String: BatchRenameFileMetadata] = await Task.detached(priority: .userInitiated) {
                var result: [String: BatchRenameFileMetadata] = [:]
                for url in localURLs {
                    if Task.isCancelled { return [:] }
                    if let meta = ImageToolsService.metadata(for: url) {
                        result[url.standardizedFileURL.path] = BatchRenameFileMetadata.from(meta)
                    }
                }
                return result
            }.value
            guard let self, !Task.isCancelled else { return }
            self.exifMetadataByPath = loaded
            self.isLoadingExif = false
            self.hasLoadedExifMetadata = true
            self.refreshPreview(announce: false)
        }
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

    private func computeTargetNames() -> [String] {
        entries.enumerated().map { idx, entry in
            let key = entry.url.standardizedFileURL.path
            return BatchRenamePipeline.apply(
                steps: steps,
                to: entry,
                index: idx,
                metadata: exifMetadataByPath[key],
                aiOverrideName: aiSuggestedByPath[key]
            )
        }
    }

    private func refreshPreview(announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        let targets = computeTargetNames()
        previews = zip(entries, targets).map { ($0.name, $1) }

        let changedItems = previews.filter { $0.old != $0.new }
        let changed = changedItems.count
        let caseInsensitive = !targetContext.isRemoteOrCloud
        func norm(_ name: String) -> String { caseInsensitive ? name.lowercased() : name }

        var seen = Set<String>()
        var dups = Set<String>()
        var invalids = Set<String>()
        var collisions = Set<String>()
        let movingOriginals = Set(changedItems.map { norm($0.old) })
        let existingNormalized = Set(targetContext.existingSiblingNames.map { norm($0) })

        for p in previews {
            let trimmed = p.new.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.old != p.new && !FileService.isValidItemName(trimmed) {
                invalids.insert(p.new)
            }
            let key = norm(trimmed)
            if !seen.insert(key).inserted {
                dups.insert(p.new)
            }
            if p.old != p.new && existingNormalized.contains(key) && !movingOriginals.contains(key) {
                collisions.insert(p.new)
            }
        }
        duplicateNames = dups
        invalidNames = invalids
        collisionNames = collisions
        previewTable.reloadData()

        let remoteNoticeSuffix =
            targetContext.isRemoteOrCloud
            ? GotooL10n.text("batchRename.status.noUndoSuffix", defaultValue: " · Not undoable with ⌘Z")
            : ""
        let exifLoadingSuffix =
            isLoadingExif
            ? GotooL10n.text("batchRename.status.loadingExifSuffix", defaultValue: " · Loading EXIF…")
            : ""

        if !invalids.isEmpty {
            let sep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
            let invalidMessage = String(
                format: GotooL10n.text("batchRename.status.invalidNames", defaultValue: "Invalid target names: %@"),
                invalids.prefix(3).joined(separator: sep)
            )
            summaryLabel.setAccessibleStatus(
                invalidMessage,
                priority: .high,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: announce
            )
            summaryLabel.textColor = theme.danger
            applyButton.isEnabled = false
        } else if !dups.isEmpty {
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
        } else if !collisions.isEmpty {
            let sep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
            let collisionMessage = String(
                format: GotooL10n.text("batchRename.status.existingCollisions", defaultValue: "Conflicts with existing items: %@"),
                collisions.prefix(3).joined(separator: sep)
            )
            summaryLabel.setAccessibleStatus(
                collisionMessage,
                priority: .high,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: announce
            )
            summaryLabel.textColor = theme.danger
            applyButton.isEnabled = false
        } else if steps.contains(where: { $0.isEnabled && $0.rule.mode == .aiSemantic }), let result = aiLastRenameResult {
            let engineKind =
                result.isCloudSuggestion
                ? GotooL10n.text("batchRename.engine.cloud", defaultValue: "Cloud Engine")
                : GotooL10n.text("batchRename.engine.local", defaultValue: "Local Engine")
            if let fallback = result.fallbackReason, !fallback.isEmpty {
                let fallbackMessage =
                    String(
                        format: GotooL10n.text("batchRename.status.aiSummaryWithFallback", defaultValue: "Will rename %lld items · %@ %@ (%@)"),
                        changed,
                        engineKind,
                        result.providerName,
                        fallback
                    ) + remoteNoticeSuffix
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
                let aiSummaryMessage =
                    String(
                        format: GotooL10n.text("batchRename.status.aiSummary", defaultValue: "Will rename %lld of %lld items · %@ %@"),
                        changed,
                        entries.count,
                        engineKind,
                        result.providerName
                    ) + remoteNoticeSuffix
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
            applyButton.isEnabled = changed > 0 && !isExecutingRename
        } else {
            let summaryMessage =
                String(
                    format: GotooL10n.text("batchRename.status.summary", defaultValue: "Will rename %lld of %lld items"),
                    changed,
                    entries.count
                ) + exifLoadingSuffix + remoteNoticeSuffix
            summaryLabel.setAccessibleStatus(
                summaryMessage,
                priority: .low,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: announce
            )
            summaryLabel.textColor = theme.inkSecondary
            applyButton.isEnabled = changed > 0 && !isExecutingRename
        }
    }

    private func setEditingEnabled(_ enabled: Bool) {
        addRuleBtn.isEnabled = enabled
        presetPopUp.isEnabled = enabled
        delPresetBtn.isEnabled = enabled && !presets.isEmpty
        modePopUp.isEnabled = enabled
        extCheck.isEnabled = enabled
        for row in pipelineRowViews {
            row.setControlsEnabled(enabled)
        }
    }

    @objc private func cancel() {
        if isExecutingRename {
            activeExecutionTask?.cancel()
            let cancellingStatus = GotooL10n.text("batchRename.status.cancelling", defaultValue: "Cancelling batch rename…")
            summaryLabel.setAccessibleStatus(
                cancellingStatus,
                priority: .medium,
                channel: .batchRename,
                service: announcementService,
                element: window
            )
            return
        }
        exifLoadTask?.cancel()
        announcementService.cancelPending(for: .batchRename)
        window?.close()
    }

    @objc private func performRename() {
        guard !isExecutingRename else { return }
        let targetNames = computeTargetNames()
        isExecutingRename = true
        applyButton.isEnabled = false
        setEditingEnabled(false)
        progressSpinner.isHidden = false
        progressSpinner.startAnimation(nil)
        layoutCards()

        let renamingStatus = GotooL10n.text("batchRename.status.renaming", defaultValue: "Renaming files…")
        summaryLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
        summaryLabel.setAccessibleStatus(
            renamingStatus,
            priority: .low,
            channel: .batchRename,
            service: announcementService,
            element: window
        )

        let entriesSnapshot = entries
        let contextSnapshot = targetContext
        let hooksSnapshot = executorHooks

        activeExecutionTask = Task { @MainActor [weak self] in
            let res = await BatchRenameService.execute(
                entries: entriesSnapshot,
                targetNames: targetNames,
                context: contextSnapshot,
                hooks: hooksSnapshot,
                onProgress: { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.isExecutingRename else { return }
                        let msg: String
                        if progress.isIndeterminate || progress.total <= 0 {
                            msg = GotooL10n.text("batchRename.status.renamingRemote", defaultValue: "Renaming remote items…")
                        } else {
                            msg = String(
                                format: GotooL10n.text(
                                    "batchRename.status.renamingProgress",
                                    defaultValue: "Renaming items (%lld/%lld)…"
                                ),
                                Int64(min(progress.completed + 1, progress.total)),
                                Int64(progress.total)
                            )
                        }
                        self.summaryLabel.stringValue = msg
                    }
                }
            )
            guard let self else { return }
            let wasCancelled = Task.isCancelled
            self.isExecutingRename = false
            self.activeExecutionTask = nil
            self.progressSpinner.stopAnimation(nil)
            self.progressSpinner.isHidden = true
            self.setEditingEnabled(true)
            self.layoutCards()

            switch res {
            case .success(let executionResult):
                self.onBatchComplete?(executionResult)
                self.onComplete?(executionResult.urlPairs)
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
                if !wasCancelled {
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
        let hasError = isNew && (duplicateNames.contains(item.new) || collisionNames.contains(item.new) || invalidNames.contains(item.new))
        if hasError {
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
private final class BatchRenameStepRowView: NSView {
    private let enableCheck = GotooCheckBox(title: "", isChecked: true)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let upBtn = GotooPillButton(title: "", symbol: "chevron.up", style: .ghost)
    private let downBtn = GotooPillButton(title: "", symbol: "chevron.down", style: .ghost)
    private let removeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost)

    private var isSelected = false

    var onSelect: (() -> Void)?
    var onToggleEnabled: ((Bool) -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onRemove: (() -> Void)?

    init(index: Int, totalCount: Int, step: BatchRenameStep, isSelected: Bool, canRemove: Bool) {
        self.isSelected = isSelected
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusControl

        enableCheck.onToggle = { [weak self] checked in
            self?.onToggleEnabled?(checked)
        }
        addSubview(enableCheck)
        addSubview(titleLabel)

        for btn in [upBtn, downBtn, removeBtn] {
            btn.controlSize = .small
            btn.horizontalPadding = 4
            btn.symbolPointSize = 10.5
            btn.target = self
            addSubview(btn)
        }
        upBtn.action = #selector(handleMoveUp)
        downBtn.action = #selector(handleMoveDown)
        removeBtn.action = #selector(handleRemove)

        upBtn.setAccessibilityLabel(
            GotooL10n.text("batchRename.accessibility.moveStepUp", defaultValue: "Move Rule Up")
        )
        downBtn.setAccessibilityLabel(
            GotooL10n.text("batchRename.accessibility.moveStepDown", defaultValue: "Move Rule Down")
        )
        removeBtn.setAccessibilityLabel(
            GotooL10n.text("batchRename.accessibility.removeStep", defaultValue: "Remove Rule")
        )

        updateDisplay(index: index, totalCount: totalCount, step: step, isSelected: isSelected, canRemove: canRemove)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateDisplay(index: Int, totalCount: Int, step: BatchRenameStep, isSelected: Bool, canRemove: Bool) {
        self.isSelected = isSelected
        enableCheck.isChecked = step.isEnabled
        enableCheck.setAccessibilityLabel(
            String(
                format: GotooL10n.text("batchRename.accessibility.toggleStep", defaultValue: "Enable Rule %lld"),
                Int64(index + 1)
            )
        )
        titleLabel.stringValue = "\(index + 1). \(step.rule.mode.localizedTitle)"
        upBtn.isEnabled = index > 0
        downBtn.isEnabled = index + 1 < totalCount
        removeBtn.isEnabled = canRemove
        applyTheme()
    }

    func setControlsEnabled(_ enabled: Bool) {
        enableCheck.isEnabled = enabled
        if !enabled {
            upBtn.isEnabled = false
            downBtn.isEnabled = false
            removeBtn.isEnabled = false
        }
    }

    func applyTextScale() {
        titleLabel.font = isSelected ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.5)
        for btn in [upBtn, downBtn, removeBtn] {
            btn.needsDisplay = true
        }
        enableCheck.applyTextScale()
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor =
            isSelected
            ? theme.accentSoft.cgColor
            : theme.controlBg.scalingAlpha(by: 0.45).cgColor
        layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        layer?.borderColor =
            isSelected
            ? theme.accent.scalingAlpha(by: theme.isIncreasedContrast ? 0.9 : 0.45).cgColor
            : theme.hairline.scalingAlpha(by: theme.isIncreasedContrast ? 0.9 : 0.6).cgColor
        titleLabel.textColor = isSelected ? theme.inkPrimary : theme.inkSecondary
        titleLabel.font = isSelected ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.5)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onSelect?()
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let checkW: CGFloat = 22
        let checkH: CGFloat = min(h, DesignTokens.activeTextScale <= 1.0 ? 20 : DesignTokens.minPointerTarget)
        enableCheck.frame = NSRect(x: 6, y: floor((h - checkH) / 2), width: checkW, height: checkH)

        let btnH: CGFloat = min(h - 4, DesignTokens.scaledDimension(22))
        let btnY = floor((h - btnH) / 2)
        let removeW = max(24, ceil(removeBtn.fittingSize.width) + 2)
        let downW = max(24, ceil(downBtn.fittingSize.width) + 2)
        let upW = max(24, ceil(upBtn.fittingSize.width) + 2)

        removeBtn.frame = NSRect(x: bounds.width - removeW - 4, y: btnY, width: removeW, height: btnH)
        downBtn.frame = NSRect(x: removeBtn.frame.minX - downW - 2, y: btnY, width: downW, height: btnH)
        upBtn.frame = NSRect(x: downBtn.frame.minX - upW - 2, y: btnY, width: upW, height: btnH)

        let titleX = enableCheck.frame.maxX + 4
        let titleW = max(60, upBtn.frame.minX - titleX - 6)
        titleLabel.frame = NSRect(x: titleX, y: 0, width: titleW, height: h)
    }

    @objc private func handleMoveUp() { onMoveUp?() }
    @objc private func handleMoveDown() { onMoveDown?() }
    @objc private func handleRemove() { onRemove?() }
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
