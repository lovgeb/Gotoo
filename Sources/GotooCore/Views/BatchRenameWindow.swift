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
    private var localSiblingNamesByParent: [String: Set<String>] = [:]
    private var duplicateRows: Set<Int> = []
    private var collisionRows: Set<Int> = []
    private var invalidRows: Set<Int> = []
    private var stepNumericValidationErrors: [UUID: String] = [:]
    private var aiSuggestedByPath: [String: String] = [:]
    private var exifMetadataByPath: [String: BatchRenameFileMetadata] = [:]
    private var hasLoadedExifMetadata = false
    private var isLoadingExif = false
    private var isAnalyzingAI = false
    private var isExecutingRename = false
    private var exifLoadTask: Task<Void, Never>?
    private var aiAnalysisTask: Task<Void, Never>?
    private var aiAnalysisGeneration: UInt64 = 0
    private var activeExecutionTask: Task<Void, Never>?
    private var presetActionTaskForTesting: Task<Void, Never>?
    private var presets: [RenamePresetStore.Preset] = []
    internal var presetStoreURL: URL = RenamePresetStore.defaultFileURL
    internal var aiSemanticAnalysisHandlerForTesting: (@MainActor @Sendable ([URL], String) async -> AIRenameResult)?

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

    private enum PipelineFocusControl {
        case row
        case enableCheck
        case upButton
        case downButton
        case removeButton
    }

    private struct PipelineFocusTarget {
        let stepIndex: Int
        let control: PipelineFocusControl
    }

    private enum PreviewErrorKind {
        case invalid
        case duplicate
        case collision
    }

    public var currentRuleForTesting: BatchRenameRule { rule }
    public var currentStepsForTesting: [BatchRenameStep] { steps }
    internal var selectedStepIndexForTesting: Int { selectedStepIndex }
    internal var findFieldForTesting: GotooCapsuleTextField { findField }
    internal var regexCheckForTesting: GotooCheckBox { regexCheck }
    internal var rangeStartFieldForTesting: GotooCapsuleTextField { rangeStartField }
    internal var rangeLengthFieldForTesting: GotooCapsuleTextField { rangeLengthField }
    internal var startFieldForTesting: GotooCapsuleTextField { startField }
    internal var stepFieldForTesting: GotooCapsuleTextField { stepField }
    internal var digitsFieldForTesting: GotooCapsuleTextField { digitsField }
    internal var templateFieldForTesting: GotooCapsuleTextField { templateField }
    internal var templateLabelForTesting: NSTextField { templateLbl }
    internal var aiHintLabelForTesting: NSTextField { aiHintLbl }
    internal var aiAnalyzeButtonForTesting: GotooPillButton { aiAnalyzeButton }
    internal var aiSuggestedByPathForTesting: [String: String] { aiSuggestedByPath }
    internal var aiAnalysisGenerationForTesting: UInt64 { aiAnalysisGeneration }
    internal var isAnalyzingAIForTesting: Bool { isAnalyzingAI }
    internal var hasActiveAIAnalysisTaskForTesting: Bool { aiAnalysisTask != nil }
    internal var presetsForTesting: [RenamePresetStore.Preset] { presets }
    internal var formCheckboxesForTesting: [GotooCheckBox] { [extCheck, regexCheck, rangeFromEndCheck] }
    internal var formLabelsForTesting: [NSTextField] { formLabels + [findLbl] }
    internal var previewTableForTesting: NSTableView { previewTable }
    internal var applyButtonForTesting: GotooPillButton { applyButton }
    internal var progressSpinnerForTesting: NSProgressIndicator { progressSpinner }
    internal var summaryLabelForTesting: NSTextField { summaryLabel }
    internal var suppressErrorAlertsForTesting = false

    internal func setPresetStoreURLForTesting(_ url: URL) {
        presetStoreURL = url
        reloadPresets()
    }

    internal func triggerAIAnalysisForTesting() {
        runAISemanticAnalysis()
    }

    internal func waitForAIAnalysisForTesting() async {
        await aiAnalysisTask?.value
    }

    internal func triggerSavePresetForTesting() async {
        savePreset()
        await presetActionTaskForTesting?.value
    }

    internal func triggerDeletePresetForTesting() async {
        deletePreset()
        await presetActionTaskForTesting?.value
    }

    internal func triggerLoadPresetForTesting(at index: Int) {
        presetPopUp.selectItem(at: index)
        loadPreset()
    }

    internal func applyRuleFromControlsForTesting(modeChanged: Bool = false) {
        applyRuleFromControls(modeChanged: modeChanged)
    }

    internal func triggerPerformRenameForTesting() {
        performRename()
    }

    internal func triggerCancelForTesting() {
        cancel()
    }

    internal func waitForExecutionForTesting() async {
        await activeExecutionTask?.value
    }

    internal func stepRowControlsForTesting(
        at index: Int
    ) -> (row: GotooFocusableView, enableCheck: GotooCheckBox, upBtn: GotooPillButton, downBtn: GotooPillButton, removeBtn: GotooPillButton)? {
        guard pipelineRowViews.indices.contains(index) else { return nil }
        let row = pipelineRowViews[index]
        return (row, row.enableCheckControl, row.upButtonControl, row.downButtonControl, row.removeButtonControl)
    }

    internal func triggerAddRuleStepForTesting() {
        addRuleStep()
    }

    internal func selectModeForTesting(_ mode: BatchRenameRule.Mode) {
        modePopUp.selectCase(mode, in: BatchRenameRule.Mode.allCases)
        ruleChanged()
    }

    internal func addStepForTesting(_ newRule: BatchRenameRule = BatchRenameRule()) {
        cancelAIAnalysis()
        if steps.indices.contains(selectedStepIndex) {
            stepNumericValidationErrors.removeValue(forKey: steps[selectedStepIndex].id)
        }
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

    internal func selectStepForTesting(at index: Int) {
        selectStep(at: index, announce: false)
    }

    internal func toggleStepForTesting(at index: Int) {
        guard steps.indices.contains(index) else { return }
        cancelAIAnalysis()
        steps[index].isEnabled.toggle()
        rebuildPipelineRows()
        scheduleExifLoadIfNeeded()
        refreshPreview(announce: false)
    }

    internal func moveStepForTesting(from source: Int, to destination: Int) {
        moveStep(from: source, to: destination)
    }

    private let presetPopUp = GotooPopUpButton(frame: .zero)
    private let savePresetBtn = GotooPillButton(
        title: GotooL10n.text("batchRename.button.savePreset", defaultValue: "Save Preset…"),
        style: .neutral
    )
    private let delPresetBtn = GotooPillButton(
        title: GotooL10n.text("batchRename.button.deletePreset", defaultValue: "Delete Preset"),
        style: .destructive
    )
    private let openLogsBtn = GotooPillButton(
        title: GotooL10n.text("batchRename.button.openLogs", defaultValue: "Logs Folder"),
        style: .neutral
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
    private let previewTable = GotooAccessibleTableView(frame: .zero)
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

    private let presetLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.preset", defaultValue: "Preset"))
    private let modeLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.mode", defaultValue: "Mode"))
    private let findLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.find", defaultValue: "Find"))
    private let replaceLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.replace", defaultValue: "Replace"))
    private let addLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.add", defaultValue: "Add"))
    private let rangeActionLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.action", defaultValue: "Action"))
    private let rangeStartLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.start", defaultValue: "Start"))
    private let rangeLengthLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.length", defaultValue: "Length"))
    private let seqStartLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.start", defaultValue: "Start"))
    private let seqStepLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.step", defaultValue: "Step"))
    private let seqDigitsLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.digits", defaultValue: "Digits"))
    private let templateLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.template", defaultValue: "Template"))
    private let caseLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.caseStyle", defaultValue: "Style"))
    private let dateFormatLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.format", defaultValue: "Format"))
    private let aiHintLbl = NSTextField(labelWithString: GotooL10n.text("batchRename.label.template", defaultValue: "Template"))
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
        reloadLocalSiblingSnapshotIfNeeded()
        refreshPreview(announce: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTextScale() {
        for label in formLabels {
            label.font = DesignTokens.fontSmall(11.5)
        }
        findLbl.font = DesignTokens.fontSmall(11.5)
        summaryLabel.font = DesignTokens.fontSmall(11.5)
        for field in [
            findField, replaceField, addField, rangeStartField, rangeLengthField,
            startField, stepField, digitsField, templateField, dateFormatField,
        ] {
            field.applyTextScale()
        }
        for view: NSView in [
            presetPopUp, savePresetBtn, delPresetBtn, openLogsBtn, modePopUp, extCheck, addRuleBtn,
            regexCheck, positionPopUp, rangeActionPopUp, rangeFromEndCheck, casePopUp, dateSourcePopUp,
            aiAnalyzeButton, cancelBtn, applyButton,
        ] {
            if let responsive = view as? any TextScaleResponsive {
                responsive.applyTextScale()
            } else {
                view.needsDisplay = true
            }
        }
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

        savePresetBtn.controlSize = .small
        savePresetBtn.target = self
        savePresetBtn.action = #selector(savePreset)

        delPresetBtn.controlSize = .small
        delPresetBtn.target = self
        delPresetBtn.action = #selector(deletePreset)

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

        func configureLbl(_ label: NSTextField, align: NSTextAlignment = .right) {
            label.font = DesignTokens.fontSmall(11.5)
            label.textColor = theme.inkSecondary
            label.alignment = align
            formLabels.append(label)
        }

        let minTarget = DesignTokens.minPointerTarget
        let labelColW = computedLeadingLabelColumnWidth()
        let fieldX: CGFloat = 10 + labelColW + 8

        // 固定行 1（预置） & 固定行 2（方式 + 含扩展名 + 添加规则）位于 rulesCard 顶部
        topBar.frame = NSRect(x: 0, y: 0, width: cardW, height: 74)
        topBar.autoresizingMask = [.width, .minYMargin]
        configureLbl(presetLbl)
        presetLbl.frame = NSRect(x: 10, y: 46, width: labelColW, height: 16)
        let saveBtnW = max(88, ceil(savePresetBtn.intrinsicContentSize.width) + 6)
        let delBtnW = max(76, ceil(delPresetBtn.intrinsicContentSize.width) + 6)
        let logsBtnW = max(80, ceil(openLogsBtn.intrinsicContentSize.width) + 6)
        let presetPopW = max(140, cardW - fieldX - saveBtnW - delBtnW - logsBtnW - 42)
        presetPopUp.frame = NSRect(x: fieldX, y: 40, width: presetPopW, height: 26)
        savePresetBtn.frame = NSRect(x: presetPopUp.frame.maxX + 8, y: 40, width: saveBtnW, height: 26)
        delPresetBtn.frame = NSRect(x: savePresetBtn.frame.maxX + 8, y: 40, width: delBtnW, height: 26)
        openLogsBtn.frame = NSRect(x: cardW - logsBtnW - 14, y: 40, width: logsBtnW, height: 26)
        openLogsBtn.autoresizingMask = [.minXMargin]

        configureLbl(modeLbl)
        modeLbl.frame = NSRect(x: 10, y: 12, width: labelColW, height: 16)
        modePopUp.frame = NSRect(x: fieldX, y: 6, width: 176, height: 26)
        let extCheckW = max(96, ceil(extCheck.intrinsicContentSize.width) + 8)
        let extCheckH = max(minTarget, extCheck.intrinsicContentSize.height)
        extCheck.frame = NSRect(x: modePopUp.frame.maxX + 12, y: 7, width: extCheckW, height: extCheckH)
        let addRuleW = max(92, ceil(addRuleBtn.fittingSize.width) + 6)
        addRuleBtn.frame = NSRect(x: cardW - addRuleW - 14, y: 6, width: addRuleW, height: 26)
        addRuleBtn.autoresizingMask = [.minXMargin]
        topBarRow1Views = [presetLbl, presetPopUp, savePresetBtn, delPresetBtn, openLogsBtn]
        topBarRow2Views = [modeLbl, modePopUp, extCheck, addRuleBtn]
        GotooAccessibilityHelpers.associateLabel(presetLbl, with: presetPopUp)
        GotooAccessibilityHelpers.associateLabel(modeLbl, with: modePopUp)
        for v: NSView in topBarRow1Views + topBarRow2Views {
            topBar.addSubview(v)
        }
        rc.addSubview(topBar)

        // 多步骤规则管线列表容器
        pipelineContainer.frame = NSRect(x: 0, y: 0, width: cardW, height: 36)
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
        configureLbl(replaceLbl)
        replaceLbl.frame = NSRect(x: findField.frame.maxX + 8, y: 8, width: measuredLabelWidth(replaceLbl, minimum: 50), height: 16)
        replaceLbl.tag = 201
        let regexW = max(56, ceil(regexCheck.intrinsicContentSize.width) + 8)
        let regexH = max(minTarget, regexCheck.intrinsicContentSize.height)
        let replaceX = replaceLbl.frame.maxX + 6
        replaceField.frame = NSRect(x: replaceX, y: 3, width: max(120, cardW - replaceX - regexW - 22), height: 28)
        replaceField.autoresizingMask = [.width]
        regexCheck.frame = NSRect(x: cardW - regexW - 12, y: 5, width: regexW, height: regexH)
        regexCheck.autoresizingMask = [.minXMargin]
        GotooAccessibilityHelpers.associateLabel(findLbl, with: findField)
        GotooAccessibilityHelpers.associateLabel(replaceLbl, with: replaceField)
        for v: NSView in [findLbl, findField, replaceLbl, replaceField, regexCheck] { ctxFindReplaceRow.addSubview(v) }
        rc.addSubview(ctxFindReplaceRow)

        // 上下文行：追加文本 & 位置 (.addReplace 次行)
        ctxAddPosRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxAddPosRow.autoresizingMask = [.width]
        configureLbl(addLbl)
        addLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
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
        configureLbl(rangeActionLbl)
        rangeActionLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        rangeActionPopUp.frame = NSRect(x: fieldX, y: 4, width: 146, height: 26)
        configureLbl(rangeStartLbl)
        rangeStartLbl.frame = NSRect(x: rangeActionPopUp.frame.maxX + 8, y: 8, width: measuredLabelWidth(rangeStartLbl, minimum: 38), height: 16)
        rangeStartField.frame = NSRect(x: rangeStartLbl.frame.maxX + 6, y: 3, width: 52, height: 28)
        configureLbl(rangeLengthLbl)
        rangeLengthLbl.frame = NSRect(x: rangeStartField.frame.maxX + 8, y: 8, width: measuredLabelWidth(rangeLengthLbl, minimum: 46), height: 16)
        rangeLengthField.frame = NSRect(x: rangeLengthLbl.frame.maxX + 6, y: 3, width: 52, height: 28)
        let fromEndW = max(92, ceil(rangeFromEndCheck.intrinsicContentSize.width) + 8)
        let fromEndH = max(minTarget, rangeFromEndCheck.intrinsicContentSize.height)
        rangeFromEndCheck.frame = NSRect(x: rangeLengthField.frame.maxX + 10, y: 5, width: fromEndW, height: fromEndH)
        GotooAccessibilityHelpers.associateLabel(rangeActionLbl, with: rangeActionPopUp)
        GotooAccessibilityHelpers.associateLabel(rangeStartLbl, with: rangeStartField)
        GotooAccessibilityHelpers.associateLabel(rangeLengthLbl, with: rangeLengthField)
        for v: NSView in [rangeActionLbl, rangeActionPopUp, rangeStartLbl, rangeStartField, rangeLengthLbl, rangeLengthField, rangeFromEndCheck] {
            ctxRangeRow.addSubview(v)
        }
        rc.addSubview(ctxRangeRow)

        // 上下文行：序号 (.sequence)
        ctxSeqRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxSeqRow.autoresizingMask = [.width]
        configureLbl(seqStartLbl)
        seqStartLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        startField.frame = NSRect(x: fieldX, y: 3, width: 56, height: 28)
        configureLbl(seqStepLbl)
        seqStepLbl.frame = NSRect(x: startField.frame.maxX + 8, y: 8, width: measuredLabelWidth(seqStepLbl, minimum: 38), height: 16)
        stepField.frame = NSRect(x: seqStepLbl.frame.maxX + 6, y: 3, width: 56, height: 28)
        configureLbl(seqDigitsLbl)
        seqDigitsLbl.frame = NSRect(x: stepField.frame.maxX + 8, y: 8, width: measuredLabelWidth(seqDigitsLbl, minimum: 44), height: 16)
        digitsField.frame = NSRect(x: seqDigitsLbl.frame.maxX + 6, y: 3, width: 56, height: 28)
        seqPosHost.frame = NSRect(x: digitsField.frame.maxX + 10, y: 4, width: 126, height: 26)
        GotooAccessibilityHelpers.associateLabel(seqStartLbl, with: startField)
        GotooAccessibilityHelpers.associateLabel(seqStepLbl, with: stepField)
        GotooAccessibilityHelpers.associateLabel(seqDigitsLbl, with: digitsField)
        for v: NSView in [seqStartLbl, startField, seqStepLbl, stepField, seqDigitsLbl, digitsField, seqPosHost] { ctxSeqRow.addSubview(v) }
        rc.addSubview(ctxSeqRow)

        // 上下文行：模板 (.template)
        ctxTemplateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxTemplateRow.autoresizingMask = [.width]
        configureLbl(templateLbl)
        templateLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        templateField.frame = NSRect(x: fieldX, y: 3, width: max(180, cardW - fieldX - 160), height: 28)
        templateField.autoresizingMask = [.width]
        tplDateHost.frame = NSRect(x: cardW - 150, y: 4, width: 136, height: 26)
        tplDateHost.autoresizingMask = [.minXMargin]
        GotooAccessibilityHelpers.associateLabel(templateLbl, with: templateField)
        for v: NSView in [templateLbl, templateField, tplDateHost] { ctxTemplateRow.addSubview(v) }
        rc.addSubview(ctxTemplateRow)

        // 上下文行：大小写 (.caseChange)
        ctxCaseRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxCaseRow.autoresizingMask = [.width]
        configureLbl(caseLbl)
        caseLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        casePopUp.frame = NSRect(x: fieldX, y: 4, width: 176, height: 26)
        GotooAccessibilityHelpers.associateLabel(caseLbl, with: casePopUp)
        for v: NSView in [caseLbl, casePopUp] { ctxCaseRow.addSubview(v) }
        rc.addSubview(ctxCaseRow)

        // 上下文行：日期 (.date)
        ctxDateRow.frame = NSRect(x: 0, y: 0, width: cardW, height: 34)
        ctxDateRow.autoresizingMask = [.width]
        configureLbl(dateFormatLbl)
        dateFormatLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
        dateFormatField.frame = NSRect(x: fieldX, y: 3, width: 170, height: 28)
        datePosHost.frame = NSRect(x: dateFormatField.frame.maxX + 8, y: 4, width: 126, height: 26)
        seqFieldsHost.frame = NSRect(x: datePosHost.frame.maxX + 8, y: 4, width: 160, height: 26)
        GotooAccessibilityHelpers.associateLabel(dateFormatLbl, with: dateFormatField)
        for v: NSView in [dateFormatLbl, dateFormatField, datePosHost, seqFieldsHost] { ctxDateRow.addSubview(v) }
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
        configureLbl(aiHintLbl)
        aiHintLbl.frame = NSRect(x: 10, y: 8, width: labelColW, height: 16)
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
            row.onSelect = { [weak self] announceSelection in
                self?.selectStep(at: idx, announce: announceSelection)
            }
            row.onMoveFocus = { [weak self] delta in
                self?.focusPipelineRow(at: idx + delta)
            }
            row.onToggleEnabled = { [weak self] enabled in
                guard let self, self.steps.indices.contains(idx) else { return }
                self.cancelAIAnalysis()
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

    private func capturePipelineFocus() -> PipelineFocusTarget? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        for (idx, row) in pipelineRowViews.enumerated() {
            if responder === row {
                return PipelineFocusTarget(stepIndex: idx, control: .row)
            }
            if responder === row.enableCheckControl {
                return PipelineFocusTarget(stepIndex: idx, control: .enableCheck)
            }
            if responder === row.upButtonControl {
                return PipelineFocusTarget(stepIndex: idx, control: .upButton)
            }
            if responder === row.downButtonControl {
                return PipelineFocusTarget(stepIndex: idx, control: .downButton)
            }
            if responder === row.removeButtonControl {
                return PipelineFocusTarget(stepIndex: idx, control: .removeButton)
            }
        }
        return nil
    }

    private func restorePipelineFocus(_ target: PipelineFocusTarget?) {
        guard let target, let window, pipelineRowViews.indices.contains(target.stepIndex) else { return }
        let row = pipelineRowViews[target.stepIndex]
        let candidate: NSView
        switch target.control {
        case .row:
            candidate = row
        case .enableCheck:
            candidate = row.enableCheckControl.isEnabled ? row.enableCheckControl : row
        case .upButton:
            candidate = row.upButtonControl.isEnabled ? row.upButtonControl : row
        case .downButton:
            candidate = row.downButtonControl.isEnabled ? row.downButtonControl : row
        case .removeButton:
            candidate = row.removeButtonControl.isEnabled ? row.removeButtonControl : row
        }
        if !window.makeFirstResponder(candidate), candidate !== row {
            window.makeFirstResponder(row)
        }
    }

    private func focusPipelineRow(at index: Int) {
        guard pipelineRowViews.indices.contains(index), let window else { return }
        window.makeFirstResponder(pipelineRowViews[index])
    }

    private func announcePipelineChange(_ message: String) {
        announcementService.announce(
            message,
            priority: .medium,
            channel: .batchRename,
            debounceInterval: 0,
            element: window
        )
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
        cancelAIAnalysis()
        if steps.indices.contains(selectedStepIndex) {
            stepNumericValidationErrors.removeValue(forKey: steps[selectedStepIndex].id)
        }
        let priorFocus = capturePipelineFocus()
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
        restorePipelineFocus(priorFocus)
        scheduleExifLoadIfNeeded()
        let message = String(
            format: GotooL10n.text("batchRename.accessibility.stepAdded", defaultValue: "Added rule %lld: %@"),
            Int64(selectedStepIndex + 1),
            newRule.mode.localizedTitle
        )
        announcePipelineChange(message)
        refreshPreview(announce: false, announceErrors: true)
    }

    private func selectStep(at index: Int, announce: Bool = false) {
        guard steps.indices.contains(index), !isExecutingRename else { return }
        if selectedStepIndex != index, steps.indices.contains(selectedStepIndex) {
            stepNumericValidationErrors.removeValue(forKey: steps[selectedStepIndex].id)
        }
        selectedStepIndex = index
        syncControlsFromSelectedStep()
        updatePipelineRowTitles()
        applyModeVisibility()
        refreshPreview(announce: false)
        if announce {
            let message = String(
                format: GotooL10n.text("batchRename.accessibility.stepSelected", defaultValue: "Selected rule %lld: %@"),
                Int64(index + 1),
                steps[index].rule.mode.localizedTitle
            )
            announcePipelineChange(message)
        }
    }

    private func removeStep(at index: Int) {
        guard steps.count > 1, steps.indices.contains(index), !isExecutingRename else { return }
        cancelAIAnalysis()
        if steps.indices.contains(selectedStepIndex) {
            stepNumericValidationErrors.removeValue(forKey: steps[selectedStepIndex].id)
        }
        let priorFocus = capturePipelineFocus()
        let removedStep = steps.remove(at: index)
        stepNumericValidationErrors.removeValue(forKey: removedStep.id)
        if selectedStepIndex >= steps.count {
            selectedStepIndex = steps.count - 1
        } else if selectedStepIndex > index {
            selectedStepIndex -= 1
        }
        let targetFocus: PipelineFocusTarget?
        if let priorFocus {
            let nextIndex: Int
            if priorFocus.stepIndex == index {
                nextIndex = min(index, steps.count - 1)
            } else if priorFocus.stepIndex > index {
                nextIndex = priorFocus.stepIndex - 1
            } else {
                nextIndex = priorFocus.stepIndex
            }
            targetFocus = PipelineFocusTarget(stepIndex: nextIndex, control: priorFocus.control)
        } else {
            targetFocus = nil
        }
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        restorePipelineFocus(targetFocus)
        let message = String(
            format: GotooL10n.text("batchRename.accessibility.stepRemoved", defaultValue: "Removed rule %lld: %@. %lld rules remaining"),
            Int64(index + 1),
            removedStep.rule.mode.localizedTitle,
            Int64(steps.count)
        )
        announcePipelineChange(message)
        refreshPreview(announce: false, announceErrors: true)
    }

    private func moveStep(from source: Int, to destination: Int) {
        guard !isExecutingRename,
            steps.indices.contains(source),
            steps.indices.contains(destination),
            source != destination
        else { return }
        cancelAIAnalysis()
        let priorFocus = capturePipelineFocus()
        let moved = steps.remove(at: source)
        steps.insert(moved, at: destination)
        if selectedStepIndex == source {
            selectedStepIndex = destination
        } else if source < selectedStepIndex && selectedStepIndex <= destination {
            selectedStepIndex -= 1
        } else if destination <= selectedStepIndex && selectedStepIndex < source {
            selectedStepIndex += 1
        }
        let targetFocus: PipelineFocusTarget?
        if let priorFocus {
            let nextIndex: Int
            if priorFocus.stepIndex == source {
                nextIndex = destination
            } else if source < priorFocus.stepIndex && priorFocus.stepIndex <= destination {
                nextIndex = priorFocus.stepIndex - 1
            } else if destination <= priorFocus.stepIndex && priorFocus.stepIndex < source {
                nextIndex = priorFocus.stepIndex + 1
            } else {
                nextIndex = priorFocus.stepIndex
            }
            targetFocus = PipelineFocusTarget(stepIndex: nextIndex, control: priorFocus.control)
        } else {
            targetFocus = nil
        }
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        restorePipelineFocus(targetFocus)
        let message = String(
            format: GotooL10n.text("batchRename.accessibility.stepMoved", defaultValue: "Moved %@ to rule %lld of %lld"),
            moved.rule.mode.localizedTitle,
            Int64(destination + 1),
            Int64(steps.count)
        )
        announcePipelineChange(message)
        refreshPreview(announce: false, announceErrors: true)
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

    private func measuredLabelWidth(_ label: NSTextField, minimum: CGFloat = 36) -> CGFloat {
        max(minimum, ceil(label.intrinsicContentSize.width) + 4)
    }

    private func computedLeadingLabelColumnWidth() -> CGFloat {
        let leadingLabels: [NSTextField] = [
            presetLbl, modeLbl, findLbl, addLbl, rangeActionLbl,
            seqStartLbl, templateLbl, caseLbl, dateFormatLbl, aiHintLbl,
        ]
        return leadingLabels.map { measuredLabelWidth($0, minimum: 64) }.max() ?? 64
    }

    private func attachSharedControlsForMode() {
        let labelColW = computedLeadingLabelColumnWidth()
        let fieldX: CGFloat = 10 + labelColW + 8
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
            let fieldW = max(140, tplDateHost.frame.minX - fieldX - 10)
            templateField.frame = NSRect(x: fieldX, y: fieldY, width: fieldW, height: fieldH)
            ctxTemplateRow.addSubview(templateField)
            GotooAccessibilityHelpers.associateLabel(templateLbl, with: templateField)
        case .aiSemantic:
            let fieldH = DesignTokens.scaledDimension(28)
            let fieldY = floor((ctxAIRow.bounds.height - fieldH) / 2)
            let fieldW = max(140, aiAnalyzeButton.frame.minX - fieldX - 10)
            templateField.frame = NSRect(x: fieldX, y: fieldY, width: fieldW, height: fieldH)
            ctxAIRow.addSubview(templateField)
            GotooAccessibilityHelpers.associateLabel(aiHintLbl, with: templateField)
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
        let baseLblH = DesignTokens.scaledDimension(16)
        for sub in row.subviews {
            let targetH: CGFloat
            if sub is GotooCapsuleTextField {
                targetH = fieldH
            } else if let check = sub as? GotooCheckBox {
                targetH = max(DesignTokens.minPointerTarget, check.intrinsicContentSize.height)
            } else if sub is GotooPopUpButton || sub is GotooPillButton {
                targetH = popH
            } else if let label = sub as? NSTextField {
                targetH = max(baseLblH, ceil(label.intrinsicContentSize.height) + 2)
            } else {
                targetH = popH
            }
            var f = sub.frame
            f.size.height = targetH
            f.origin.y = floor((rowHeight - targetH) / 2)
            sub.frame = f
        }
    }

    private func layoutContextRowsHorizontally(docW: CGFloat, labelColW: CGFloat, fieldX: CGFloat) {
        let minTarget = DesignTokens.minPointerTarget
        let leadingX: CGFloat = 10

        // ctxFindReplaceRow
        findLbl.frame.origin.x = leadingX
        findLbl.frame.size.width = labelColW
        let regexW = max(minTarget, ceil(regexCheck.intrinsicContentSize.width) + 8)
        if rule.mode == .remove {
            let findW = max(120, docW - fieldX - regexW - 22)
            findField.frame.origin.x = fieldX
            findField.frame.size.width = findW
            regexCheck.frame.origin.x = max(findField.frame.maxX + 10, docW - regexW - 12)
            regexCheck.frame.size.width = regexW
        } else {
            let repLblW = measuredLabelWidth(replaceLbl, minimum: 50)
            let availFieldsW = docW - fieldX - repLblW - regexW - 36
            let findW = max(90, min(200, floor(availFieldsW * 0.48)))
            findField.frame.origin.x = fieldX
            findField.frame.size.width = findW
            replaceLbl.frame.origin.x = findField.frame.maxX + 8
            replaceLbl.frame.size.width = repLblW
            let replaceX = replaceLbl.frame.maxX + 6
            let replaceW = max(90, docW - replaceX - regexW - 22)
            replaceField.frame.origin.x = replaceX
            replaceField.frame.size.width = replaceW
            regexCheck.frame.origin.x = max(replaceField.frame.maxX + 10, docW - regexW - 12)
            regexCheck.frame.size.width = regexW
        }

        // ctxAddPosRow
        addLbl.frame.origin.x = leadingX
        addLbl.frame.size.width = labelColW
        let addPosW = max(126, min(180, ceil(positionPopUp.intrinsicContentSize.width) + 12))
        let addFieldW = max(120, docW - fieldX - addPosW - 24)
        addField.frame.origin.x = fieldX
        addField.frame.size.width = addFieldW
        addPosHost.frame.origin.x = max(addField.frame.maxX + 10, docW - addPosW - 14)
        addPosHost.frame.size.width = addPosW

        // ctxRangeRow
        rangeActionLbl.frame.origin.x = leadingX
        rangeActionLbl.frame.size.width = labelColW
        let rsLblW = measuredLabelWidth(rangeStartLbl, minimum: 38)
        let rlLblW = measuredLabelWidth(rangeLengthLbl, minimum: 46)
        let fromEndW = max(minTarget, ceil(rangeFromEndCheck.intrinsicContentSize.width) + 8)
        let rangeFixedW = rsLblW + rlLblW + fromEndW + 38
        let availRangeW = docW - fieldX - rangeFixedW - 14
        let rangeNumW: CGFloat = availRangeW < 210 ? 44 : 52
        let actionPopW = max(100, min(146, availRangeW - rangeNumW * 2))
        rangeActionPopUp.frame.origin.x = fieldX
        rangeActionPopUp.frame.size.width = actionPopW
        rangeStartLbl.frame.origin.x = rangeActionPopUp.frame.maxX + 8
        rangeStartLbl.frame.size.width = rsLblW
        rangeStartField.frame.origin.x = rangeStartLbl.frame.maxX + 6
        rangeStartField.frame.size.width = rangeNumW
        rangeLengthLbl.frame.origin.x = rangeStartField.frame.maxX + 8
        rangeLengthLbl.frame.size.width = rlLblW
        rangeLengthField.frame.origin.x = rangeLengthLbl.frame.maxX + 6
        rangeLengthField.frame.size.width = rangeNumW
        rangeFromEndCheck.frame.origin.x = rangeLengthField.frame.maxX + 10
        rangeFromEndCheck.frame.size.width = fromEndW

        // ctxSeqRow
        seqStartLbl.frame.origin.x = leadingX
        seqStartLbl.frame.size.width = labelColW
        let stLblW = measuredLabelWidth(seqStepLbl, minimum: 38)
        let dLblW = measuredLabelWidth(seqDigitsLbl, minimum: 44)
        let seqPosW = max(110, min(146, ceil(positionPopUp.intrinsicContentSize.width) + 12))
        let availSeqNumW = docW - fieldX - stLblW - dLblW - seqPosW - 44
        let seqNumW = max(44, min(56, floor(availSeqNumW / 3)))
        startField.frame.origin.x = fieldX
        startField.frame.size.width = seqNumW
        seqStepLbl.frame.origin.x = startField.frame.maxX + 8
        seqStepLbl.frame.size.width = stLblW
        stepField.frame.origin.x = seqStepLbl.frame.maxX + 6
        stepField.frame.size.width = seqNumW
        seqDigitsLbl.frame.origin.x = stepField.frame.maxX + 8
        seqDigitsLbl.frame.size.width = dLblW
        digitsField.frame.origin.x = seqDigitsLbl.frame.maxX + 6
        digitsField.frame.size.width = seqNumW
        seqPosHost.frame.origin.x = digitsField.frame.maxX + 10
        seqPosHost.frame.size.width = seqPosW

        // ctxTemplateRow
        templateLbl.frame.origin.x = leadingX
        templateLbl.frame.size.width = labelColW
        let tplDateW = max(136, min(180, ceil(dateSourcePopUp.intrinsicContentSize.width) + 12))
        tplDateHost.frame.origin.x = max(fieldX + 150, docW - tplDateW - 14)
        tplDateHost.frame.size.width = tplDateW

        // ctxCaseRow
        caseLbl.frame.origin.x = leadingX
        caseLbl.frame.size.width = labelColW
        casePopUp.frame.origin.x = fieldX
        casePopUp.frame.size.width = max(160, min(DesignTokens.scaledDimension(176), docW - fieldX - 14))

        // ctxDateRow
        dateFormatLbl.frame.origin.x = leadingX
        dateFormatLbl.frame.size.width = labelColW
        let datePosW = max(116, min(146, ceil(positionPopUp.intrinsicContentSize.width) + 12))
        let dateSrcW = max(136, min(176, ceil(dateSourcePopUp.intrinsicContentSize.width) + 12))
        let dateFmtW = max(110, min(170, docW - fieldX - datePosW - dateSrcW - 30))
        dateFormatField.frame.origin.x = fieldX
        dateFormatField.frame.size.width = dateFmtW
        datePosHost.frame.origin.x = dateFormatField.frame.maxX + 8
        datePosHost.frame.size.width = datePosW
        seqFieldsHost.frame.origin.x = datePosHost.frame.maxX + 8
        seqFieldsHost.frame.size.width = dateSrcW

        // ctxAIRow
        aiHintLbl.frame.origin.x = leadingX
        aiHintLbl.frame.size.width = labelColW
        let aiBtnW = max(152, ceil(max(aiAnalyzeButton.intrinsicContentSize.width, aiAnalyzeButton.fittingSize.width)) + 10)
        aiAnalyzeButton.frame.origin.x = max(fieldX + 150, docW - aiBtnW - 14)
        aiAnalyzeButton.frame.size.width = aiBtnW
    }

    private func layoutCards() {
        guard let content = window?.contentView else { return }
        let W = content.bounds.width
        let H = content.bounds.height
        let cardW = W - 32
        let extraRows: CGFloat = (rule.mode == .addReplace) ? 2 : 1
        let topBarH = DesignTokens.scaledDimension(74)
        let stepRowH = DesignTokens.scaledDimension(32)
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

        let labelColW = computedLeadingLabelColumnWidth()
        let fieldX: CGFloat = 10 + labelColW + 8

        topBar.frame = NSRect(x: 0, y: docH - topBarH - 2, width: docW, height: topBarH)
        let popH = DesignTokens.scaledDimension(26)
        let baseLblH = DesignTokens.scaledDimension(16)
        let checkH = max(DesignTokens.minPointerTarget, extCheck.intrinsicContentSize.height)
        let topRow1Y: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 40 : (topBarH - popH - 6)
        let topRow2Y: CGFloat = 6

        presetLbl.frame.origin.x = 10
        presetLbl.frame.size.width = labelColW
        let saveBtnW = max(88, ceil(max(savePresetBtn.intrinsicContentSize.width, savePresetBtn.fittingSize.width)) + 6)
        let delBtnW = max(76, ceil(max(delPresetBtn.intrinsicContentSize.width, delPresetBtn.fittingSize.width)) + 6)
        let logsBtnW = max(80, ceil(max(openLogsBtn.intrinsicContentSize.width, openLogsBtn.fittingSize.width)) + 6)
        let presetPopW = max(100, docW - fieldX - saveBtnW - delBtnW - logsBtnW - 38)
        presetPopUp.frame = NSRect(x: fieldX, y: topRow1Y, width: presetPopW, height: popH)
        savePresetBtn.frame = NSRect(x: presetPopUp.frame.maxX + 8, y: topRow1Y, width: saveBtnW, height: popH)
        delPresetBtn.frame = NSRect(x: savePresetBtn.frame.maxX + 8, y: topRow1Y, width: delBtnW, height: popH)
        openLogsBtn.frame = NSRect(x: max(delPresetBtn.frame.maxX + 8, docW - logsBtnW - 14), y: topRow1Y, width: logsBtnW, height: popH)

        modeLbl.frame.origin.x = 10
        modeLbl.frame.size.width = labelColW
        let addRuleW = max(92, ceil(max(addRuleBtn.intrinsicContentSize.width, addRuleBtn.fittingSize.width)) + 6)
        let extCheckW = max(DesignTokens.minPointerTarget, ceil(extCheck.intrinsicContentSize.width) + 8)
        let modePopW = max(120, min(DesignTokens.scaledDimension(176), docW - fieldX - extCheckW - addRuleW - 40))
        modePopUp.frame = NSRect(x: fieldX, y: topRow2Y, width: modePopW, height: popH)
        extCheck.frame = NSRect(x: modePopUp.frame.maxX + 12, y: topRow2Y, width: extCheckW, height: checkH)
        addRuleBtn.frame = NSRect(x: max(extCheck.frame.maxX + 8, docW - addRuleW - 14), y: topRow2Y, width: addRuleW, height: popH)
        for (views, baseY) in [(topBarRow1Views, topRow1Y), (topBarRow2Views, topRow2Y)] {
            for sub in views {
                var f = sub.frame
                if sub is GotooCheckBox {
                    f.size.height = checkH
                    f.origin.y = baseY + floor((popH - checkH) / 2)
                } else if let label = sub as? NSTextField {
                    let lblH = max(baseLblH, ceil(label.intrinsicContentSize.height) + 2)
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
        }
        layoutContextRowsHorizontally(docW: docW, labelColW: labelColW, fieldX: fieldX)
        for row in ctxRows {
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
        cancelAIAnalysis()
        exifLoadTask?.cancel()
        activeExecutionTask?.cancel()
        announcementService.cancelPending(for: .batchRename)
    }

    public override func cancelOperation(_ sender: Any?) {
        if isExecutingRename {
            activeExecutionTask?.cancel()
            return
        }
        cancelAIAnalysis()
        exifLoadTask?.cancel()
        announcementService.cancelPending(for: .batchRename)
        close()
    }

    private func reloadPresets() {
        presets = RenamePresetStore.loadAll(from: presetStoreURL)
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
        cancelAIAnalysis(clearSuggestions: true)
        stepNumericValidationErrors.removeAll()
        steps = p.resolvedSteps
        selectedStepIndex = 0
        syncControlsFromSelectedStep()
        rebuildPipelineRows()
        applyModeVisibility()
        scheduleExifLoadIfNeeded()
        refreshPreview()
    }

    @objc private func savePreset() {
        guard !isExecutingRename else { return }
        let task = Task { @MainActor [weak self] in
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
            if RenamePresetStore.save(name: name, steps: self.steps, to: self.presetStoreURL) {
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
        presetActionTaskForTesting = task
    }

    @objc private func deletePreset() {
        guard !presets.isEmpty, !isExecutingRename else { return }
        let idx = presetPopUp.indexOfSelectedItem
        guard idx >= 0, let preset = presets[safe: idx] else { return }
        let presetID = preset.id
        let presetName = preset.name
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: GotooL10n.text("batchRename.button.deletePreset", defaultValue: "Delete Preset"),
                message: "Delete preset \"\(presetName)\"? This action cannot be undone.",
                confirmTitle: GotooL10n.text("batchRename.button.deletePreset", defaultValue: "Delete Preset"),
                cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                style: .warning,
                isDestructive: true
            )
            guard confirmed, !self.isExecutingRename else { return }
            RenamePresetStore.delete(id: presetID, from: self.presetStoreURL)
            self.reloadPresets()
            let deletedStatus = "Deleted preset \"\(presetName)\""
            self.summaryLabel.setAccessibleStatus(
                deletedStatus,
                priority: .medium,
                channel: .batchRename,
                service: self.announcementService,
                element: self.window
            )
            self.summaryLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
        }
        presetActionTaskForTesting = task
    }

    @objc private func openLogsFolder() {
        try? FileManager.default.createDirectory(at: RenamePresetStore.logsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(RenamePresetStore.logsDirectory)
    }

    private enum NumericFieldValidation {
        case valid(Int)
        case invalid(String)
    }

    private func validateNumericField(
        _ raw: String,
        fieldName: String,
        min: Int,
        max: Int? = nil
    ) -> NumericFieldValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else {
            return .invalid("Invalid \(fieldName): enter a whole number")
        }
        if let max {
            guard value >= min && value <= max else {
                return .invalid("\(fieldName) must be between \(min) and \(max)")
            }
        } else {
            guard value >= min else {
                return .invalid("\(fieldName) must be \(min) or greater")
            }
        }
        return .valid(value)
    }

    private func firstValidationError() -> String? {
        for step in steps where step.isEnabled {
            if (step.rule.mode == .addReplace || step.rule.mode == .remove) && step.rule.useRegex && !step.rule.findText.isEmpty,
                let regexError = RenamePresetStore.validateRegex(pattern: step.rule.findText)
            {
                return "Invalid regular expression: \(regexError)"
            }
            if let numericError = stepNumericValidationErrors[step.id] {
                return numericError
            }
        }
        return nil
    }

    private func cancelAIAnalysis(clearSuggestions: Bool = false) {
        aiAnalysisGeneration &+= 1
        aiAnalysisTask?.cancel()
        aiAnalysisTask = nil
        let wasAnalyzing = isAnalyzingAI
        isAnalyzingAI = false
        aiAnalyzeButton.isEnabled = true
        if clearSuggestions {
            aiSuggestedByPath.removeAll()
            aiLastRenameResult = nil
        }
        if wasAnalyzing && !isExecutingRename {
            progressSpinner.stopAnimation(nil)
            progressSpinner.isHidden = true
            layoutCards()
        }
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
        let previousRule = rule
        var edited = previousRule
        edited.mode = modePopUp.selectedCase(from: BatchRenameRule.Mode.allCases) ?? .addReplace
        edited.applyToExtension = extCheck.isChecked
        edited.useRegex = regexCheck.isChecked
        edited.findText = findField.stringValue
        edited.replaceText = replaceField.stringValue
        edited.addText = addField.stringValue
        edited.addPosition = positionPopUp.selectedCase(from: BatchRenameRule.AddPosition.allCases) ?? .prefix
        addField.isEnabled = (edited.mode == .addReplace && edited.findText.isEmpty)

        var numericError: String?
        if edited.mode == .range {
            switch validateNumericField(
                rangeStartField.stringValue,
                fieldName: rangeStartLbl.stringValue,
                min: 0
            ) {
            case .valid(let value):
                edited.rangeStart = value
            case .invalid(let message):
                numericError = numericError ?? message
            }
            switch validateNumericField(
                rangeLengthField.stringValue,
                fieldName: rangeLengthLbl.stringValue,
                min: 0
            ) {
            case .valid(let value):
                edited.rangeLength = value
            case .invalid(let message):
                numericError = numericError ?? message
            }
        }
        edited.rangeAction = rangeActionPopUp.selectedCase(from: BatchRenameRule.RangeAction.allCases) ?? .remove
        edited.rangeFromEnd = rangeFromEndCheck.isChecked

        if edited.mode == .sequence {
            switch validateNumericField(
                startField.stringValue,
                fieldName: seqStartLbl.stringValue,
                min: 0
            ) {
            case .valid(let value):
                edited.sequenceStart = value
            case .invalid(let message):
                numericError = numericError ?? message
            }
            switch validateNumericField(
                stepField.stringValue,
                fieldName: seqStepLbl.stringValue,
                min: 1
            ) {
            case .valid(let value):
                edited.sequenceStep = value
            case .invalid(let message):
                numericError = numericError ?? message
            }
            switch validateNumericField(
                digitsField.stringValue,
                fieldName: seqDigitsLbl.stringValue,
                min: 1,
                max: 12
            ) {
            case .valid(let value):
                edited.sequenceDigits = value
            case .invalid(let message):
                numericError = numericError ?? message
            }
        }
        edited.templateText = templateField.stringValue
        let templateChanged = (edited.templateText != previousRule.templateText)
        if edited.mode == .aiSemantic {
            if modeChanged {
                let initial = edited.aiPattern.isEmpty ? "{date}_{kind}_{topic}" : edited.aiPattern
                edited.aiPattern = initial
                templateField.stringValue = initial
            } else {
                edited.aiPattern = templateField.stringValue
            }
            cancelAIAnalysis(clearSuggestions: true)
        } else if modeChanged {
            cancelAIAnalysis(clearSuggestions: true)
        } else if templateChanged {
            cancelAIAnalysis()
        }
        edited.caseStyle = casePopUp.selectedCase(from: BatchRenameRule.CaseStyle.allCases) ?? .lower
        edited.dateFormat = dateFormatField.stringValue.isEmpty ? "yyyy-MM-dd" : dateFormatField.stringValue
        edited.dateSource = dateSourcePopUp.selectedCase(from: BatchRenameRule.DateSource.allCases) ?? .current
        rule = edited
        if steps.indices.contains(selectedStepIndex) {
            let stepID = steps[selectedStepIndex].id
            if let numericError {
                stepNumericValidationErrors[stepID] = numericError
            } else {
                stepNumericValidationErrors.removeValue(forKey: stepID)
            }
        }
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
        guard !isExecutingRename else { return }
        let urls = entries.map(\.url)
        let pattern = rule.aiPattern
        aiAnalysisTask?.cancel()
        aiAnalysisGeneration &+= 1
        let generation = aiAnalysisGeneration
        isAnalyzingAI = true
        aiAnalyzeButton.isEnabled = false
        applyButton.isEnabled = false
        aiLastRenameResult = nil
        progressSpinner.isHidden = false
        progressSpinner.startAnimation(nil)
        layoutCards()
        summaryLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
        let analyzingStatus = GotooL10n.text("batchRename.status.aiAnalyzing", defaultValue: "Analyzing file contents with OCR and model…")
        summaryLabel.setAccessibleStatus(
            analyzingStatus,
            priority: .low,
            channel: .batchRename,
            service: announcementService,
            element: window
        )
        let testHandler = aiSemanticAnalysisHandlerForTesting
        aiAnalysisTask = Task { @MainActor [weak self] in
            let result: AIRenameResult
            if let testHandler {
                result = await testHandler(urls, pattern)
            } else {
                let state = AppState.shared
                result = await state.aiCoordinator.suggestSemanticRenames(
                    urls: urls,
                    pattern: pattern,
                    settings: state.settings.ai
                )
            }
            guard let self else { return }
            guard !Task.isCancelled, self.aiAnalysisGeneration == generation else {
                if self.aiAnalysisGeneration == generation {
                    self.isAnalyzingAI = false
                    self.aiAnalysisTask = nil
                    self.aiAnalyzeButton.isEnabled = true
                    if !self.isExecutingRename {
                        self.progressSpinner.stopAnimation(nil)
                        self.progressSpinner.isHidden = true
                        self.layoutCards()
                    }
                }
                return
            }
            self.isAnalyzingAI = false
            self.aiAnalysisTask = nil
            self.aiAnalyzeButton.isEnabled = true
            if !self.isExecutingRename {
                self.progressSpinner.stopAnimation(nil)
                self.progressSpinner.isHidden = true
                self.layoutCards()
            }
            self.aiLastRenameResult = result
            for item in result.suggestions {
                self.aiSuggestedByPath[item.sourceURL.standardizedFileURL.path] = item.suggestedName
            }
            self.refreshPreview()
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

    private func reloadLocalSiblingSnapshotIfNeeded() {
        guard case .local(let existingNames) = targetContext else {
            localSiblingNamesByParent = [:]
            return
        }
        localSiblingNamesByParent = BatchRenameService.loadLocalSiblingNamesByParent(
            for: entries,
            existingNames: existingNames
        )
    }

    private func refreshPreview(announce: Bool = true, announceErrors: Bool? = nil) {
        let shouldAnnounceErrors = announceErrors ?? announce
        let theme = AppState.shared.resolvedTheme
        let targets = computeTargetNames()
        previews = zip(entries, targets).map { ($0.name, $1) }

        let changed = previews.reduce(into: 0) { count, item in
            if item.old != item.new {
                count += 1
            }
        }
        let isLocal = !targetContext.isRemoteOrCloud
        func norm(_ name: String) -> String { isLocal ? name.lowercased() : name }

        var movingOriginalsByScope: [String: Set<String>] = [:]
        for (entry, preview) in zip(entries, previews) where preview.old != preview.new {
            let scopeKey = isLocal ? BatchRenameService.localParentDirectoryKey(for: entry.url) : ""
            movingOriginalsByScope[scopeKey, default: []].insert(norm(preview.old))
        }

        let existingNormalizedByScope: [String: Set<String>]
        if isLocal {
            existingNormalizedByScope = localSiblingNamesByParent.mapValues { names in
                Set(names.map { norm($0) })
            }
        } else {
            existingNormalizedByScope = [
                "": Set(targetContext.existingSiblingNames.map { norm($0) })
            ]
        }

        var seenFirstRowByScope: [String: [String: Int]] = [:]
        var dups = Set<String>()
        var invalids = Set<String>()
        var collisions = Set<String>()
        var dupRowIndices = Set<Int>()
        var invalidRowIndices = Set<Int>()
        var collisionRowIndices = Set<Int>()

        for (row, (entry, preview)) in zip(entries, previews).enumerated() {
            let trimmed = preview.new.trimmingCharacters(in: .whitespacesAndNewlines)
            if preview.old != preview.new && !FileService.isValidItemName(trimmed) {
                invalids.insert(preview.new)
                invalidRowIndices.insert(row)
            }
            let scopeKey = isLocal ? BatchRenameService.localParentDirectoryKey(for: entry.url) : ""
            let key = norm(trimmed)
            if let firstRow = seenFirstRowByScope[scopeKey, default: [:]][key] {
                dups.insert(preview.new)
                dupRowIndices.insert(firstRow)
                dupRowIndices.insert(row)
            } else {
                seenFirstRowByScope[scopeKey, default: [:]][key] = row
            }
            let existingForScope = existingNormalizedByScope[scopeKey] ?? []
            let movingForScope = movingOriginalsByScope[scopeKey] ?? []
            if preview.old != preview.new && existingForScope.contains(key) && !movingForScope.contains(key) {
                collisions.insert(preview.new)
                collisionRowIndices.insert(row)
            }
        }
        duplicateRows = dupRowIndices
        invalidRows = invalidRowIndices
        collisionRows = collisionRowIndices
        previewTable.reloadData()

        let remoteNoticeSuffix =
            targetContext.isRemoteOrCloud
            ? GotooL10n.text("batchRename.status.noUndoSuffix", defaultValue: " · Not undoable with ⌘Z")
            : ""
        let exifLoadingSuffix =
            isLoadingExif
            ? GotooL10n.text("batchRename.status.loadingExifSuffix", defaultValue: " · Loading EXIF…")
            : ""

        if let validationError = firstValidationError() {
            summaryLabel.setAccessibleStatus(
                validationError,
                priority: .high,
                channel: .batchRename,
                service: announcementService,
                element: window,
                announce: shouldAnnounceErrors
            )
            summaryLabel.textColor = theme.danger
            applyButton.isEnabled = false
        } else if !invalids.isEmpty {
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
                announce: shouldAnnounceErrors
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
                announce: shouldAnnounceErrors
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
                announce: shouldAnnounceErrors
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
            applyButton.isEnabled = changed > 0 && !isExecutingRename && !isAnalyzingAI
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
            applyButton.isEnabled = changed > 0 && !isExecutingRename && !isAnalyzingAI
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
        if enabled {
            updatePipelineRowTitles()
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
        cancelAIAnalysis()
        exifLoadTask?.cancel()
        announcementService.cancelPending(for: .batchRename)
        window?.close()
    }

    @objc private func performRename() {
        guard !isExecutingRename, !isAnalyzingAI, firstValidationError() == nil else { return }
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
                onProgress: { [weak self] progress in
                    Task { @MainActor in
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
                self.reloadLocalSiblingSnapshotIfNeeded()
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
                if !wasCancelled && !self.suppressErrorAlertsForTesting {
                    UserFacingErrorMapper.presentAlert(title: failTitle, error: err, for: self.window)
                }
            }
        }
    }
}

extension BatchRenameWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { previews.count }

    private func previewErrorKind(forRow row: Int) -> PreviewErrorKind? {
        if invalidRows.contains(row) {
            return .invalid
        }
        if duplicateRows.contains(row) {
            return .duplicate
        }
        if collisionRows.contains(row) {
            return .collision
        }
        return nil
    }

    private func localizedPrefix(for errorKind: PreviewErrorKind) -> String {
        switch errorKind {
        case .invalid:
            return GotooL10n.text("batchRename.preview.error.invalid", defaultValue: "Invalid")
        case .duplicate:
            return GotooL10n.text("batchRename.preview.error.duplicate", defaultValue: "Duplicate")
        case .collision:
            return GotooL10n.text("batchRename.preview.error.collision", defaultValue: "Conflict")
        }
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = previews[safe: row] else { return nil }
        let isNew = (tableColumn?.identifier.rawValue == "new")
        let cell = Reuse.cell(tableView, BatchRenamePreviewCell.self)
        let label = cell.previewLabel
        cell.setLeftInset(isNew ? 10 : 4)
        let theme = AppState.shared.resolvedTheme
        let changed = (item.old != item.new)
        let errorKind = isNew ? previewErrorKind(forRow: row) : nil
        if let errorKind {
            let prefix = localizedPrefix(for: errorKind)
            let displayTarget = changed ? "→ \(item.new)" : item.new
            label.stringValue = "\(prefix): \(displayTarget)"
            label.textColor = theme.danger
            label.font = DesignTokens.fontMedium(12)
            let errorAccessibilityLabel = String(
                format: GotooL10n.text("batchRename.accessibility.previewError", defaultValue: "%@: %@"),
                prefix,
                item.new
            )
            cell.configureErrorIndicator(visible: true, tint: theme.danger, accessibilityLabel: errorAccessibilityLabel)
        } else {
            label.stringValue = isNew ? (changed ? "→ \(item.new)" : item.new) : item.old
            cell.configureErrorIndicator(visible: false, tint: theme.danger, accessibilityLabel: nil)
            if !changed {
                label.textColor = isNew ? theme.inkTertiary : theme.inkSecondary
                label.font = DesignTokens.fontSmall(12)
            } else if isNew {
                label.textColor = theme.accent
                label.font = DesignTokens.fontMedium(12)
            } else {
                label.textColor = theme.inkPrimary
                label.font = DesignTokens.fontSmall(12)
            }
        }
        cell.needsLayout = true
        return cell
    }
}

@MainActor
private final class BatchRenameStepRowView: GotooFocusableView {
    private let enableCheck = GotooCheckBox(title: "", isChecked: true)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let upBtn = GotooPillButton(title: "", symbol: "chevron.up", style: .ghost)
    private let downBtn = GotooPillButton(title: "", symbol: "chevron.down", style: .ghost)
    private let removeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost)

    private var stepIndex = 0
    private var stepModeTitle = ""
    private var isSelected = false
    private var canMoveUp = false
    private var canMoveDown = false
    private var canRemove = false
    private var isEditingEnabled = true

    var enableCheckControl: GotooCheckBox { enableCheck }
    var upButtonControl: GotooPillButton { upBtn }
    var downButtonControl: GotooPillButton { downBtn }
    var removeButtonControl: GotooPillButton { removeBtn }

    var onSelect: ((Bool) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var onToggleEnabled: ((Bool) -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onRemove: (() -> Void)?

    override var requiresFullKeyboardAccess: Bool { false }
    override var isKeyboardFocusable: Bool { isEditingEnabled }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    init(index: Int, totalCount: Int, step: BatchRenameStep, isSelected: Bool, canRemove: Bool) {
        self.stepIndex = index
        self.stepModeTitle = step.rule.mode.localizedTitle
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

        updateDisplay(index: index, totalCount: totalCount, step: step, isSelected: isSelected, canRemove: canRemove)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateDisplay(index: Int, totalCount: Int, step: BatchRenameStep, isSelected: Bool, canRemove: Bool) {
        self.stepIndex = index
        self.stepModeTitle = step.rule.mode.localizedTitle
        self.isSelected = isSelected
        let stepNumber = Int64(index + 1)
        enableCheck.isChecked = step.isEnabled
        enableCheck.setAccessibilityLabel(
            String(
                format: GotooL10n.text("batchRename.accessibility.toggleStepWithMode", defaultValue: "Enable rule %lld: %@"),
                stepNumber,
                stepModeTitle
            )
        )
        upBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("batchRename.accessibility.moveStepUpWithMode", defaultValue: "Move rule %lld (%@) up"),
                stepNumber,
                stepModeTitle
            )
        )
        downBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("batchRename.accessibility.moveStepDownWithMode", defaultValue: "Move rule %lld (%@) down"),
                stepNumber,
                stepModeTitle
            )
        )
        removeBtn.setAccessibilityLabel(
            String(
                format: GotooL10n.text("batchRename.accessibility.removeStepWithMode", defaultValue: "Remove rule %lld (%@)"),
                stepNumber,
                stepModeTitle
            )
        )
        titleLabel.stringValue = "\(index + 1). \(stepModeTitle)"
        self.canMoveUp = index > 0
        self.canMoveDown = index + 1 < totalCount
        self.canRemove = canRemove
        applyControlStates()
        applyTheme()
    }

    func setControlsEnabled(_ enabled: Bool) {
        isEditingEnabled = enabled
        applyControlStates()
    }

    private func applyControlStates() {
        enableCheck.isEnabled = isEditingEnabled
        upBtn.isEnabled = isEditingEnabled && canMoveUp
        downBtn.isEnabled = isEditingEnabled && canMoveDown
        removeBtn.isEnabled = isEditingEnabled && canRemove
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

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard isEditingEnabled else { return false }
        onSelect?(true)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 126 {
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 125 {
            onMoveFocus?(1)
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard isEditingEnabled else { return }
        onSelect?(false)
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityLabel() -> String? {
        let stepNumber = Int64(stepIndex + 1)
        if isSelected {
            return String(
                format: GotooL10n.text("batchRename.accessibility.stepRowSelected", defaultValue: "Rule %lld: %@, selected"),
                stepNumber,
                stepModeTitle
            )
        }
        return String(
            format: GotooL10n.text("batchRename.accessibility.stepRow", defaultValue: "Rule %lld: %@"),
            stepNumber,
            stepModeTitle
        )
    }

    override func accessibilityChildren() -> [Any]? {
        [enableCheck, upBtn, downBtn, removeBtn]
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let minTarget = DesignTokens.minPointerTarget
        let checkW = max(minTarget, enableCheck.intrinsicContentSize.width)
        let checkH = min(h, max(minTarget, enableCheck.intrinsicContentSize.height))
        enableCheck.frame = NSRect(x: 6, y: floor((h - checkH) / 2), width: checkW, height: checkH)

        let btnH = min(h - 4, max(minTarget, DesignTokens.scaledDimension(24)))
        let btnY = floor((h - btnH) / 2)
        let btnGap: CGFloat = 4
        let removeW = max(minTarget, ceil(removeBtn.fittingSize.width) + 2)
        let downW = max(minTarget, ceil(downBtn.fittingSize.width) + 2)
        let upW = max(minTarget, ceil(upBtn.fittingSize.width) + 2)

        removeBtn.frame = NSRect(x: bounds.width - removeW - 4, y: btnY, width: removeW, height: btnH)
        downBtn.frame = NSRect(x: removeBtn.frame.minX - downW - btnGap, y: btnY, width: downW, height: btnH)
        upBtn.frame = NSRect(x: downBtn.frame.minX - upW - btnGap, y: btnY, width: upW, height: btnH)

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
    let errorIconView = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 11.5,
        weight: .semibold
    )
    let previewLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(12),
        lineBreakMode: .byTruncatingMiddle
    )
    private var leftInset: CGFloat = 4

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        errorIconView.isHidden = true
        addSubview(errorIconView)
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

    func configureErrorIndicator(visible: Bool, tint: NSColor, accessibilityLabel: String?) {
        errorIconView.isHidden = !visible
        errorIconView.tintColor = tint
        errorIconView.pointSize = DesignTokens.scaledDimension(11.5)
        errorIconView.accessibilityLabel = accessibilityLabel
        previewLabel.setAccessibilityLabel(accessibilityLabel)
        setAccessibilityLabel(accessibilityLabel)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if !errorIconView.isHidden {
            let iconW = DesignTokens.scaledDimension(14)
            errorIconView.frame = NSRect(x: leftInset, y: 0, width: iconW, height: bounds.height)
            let labelX = errorIconView.frame.maxX + 4
            previewLabel.frame = NSRect(
                x: labelX,
                y: 0,
                width: max(40, bounds.width - labelX - 4),
                height: bounds.height
            )
        } else {
            previewLabel.frame = NSRect(
                x: leftInset,
                y: 0,
                width: max(40, bounds.width - leftInset - 4),
                height: bounds.height
            )
        }
    }
}
