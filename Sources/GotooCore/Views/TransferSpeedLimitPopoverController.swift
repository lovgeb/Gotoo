import AppKit
import Foundation

/// Standard quick presets offered in the Transfer Queue speed limit popover.
public enum TransferSpeedLimitPreset: Int, CaseIterable, Sendable {
    case unlimited = 0
    case kbps512 = 512
    case mbps1 = 1024
    case mbps5 = 5120
    case mbps10 = 10240

    public var title: String {
        switch self {
        case .unlimited:
            return GotooL10n.text("taskQueue.speedLimit.preset.unlimited", defaultValue: "Unlimited")
        case .kbps512:
            return GotooL10n.text("taskQueue.speedLimit.preset.512k", defaultValue: "512 KB/s")
        case .mbps1:
            return GotooL10n.text("taskQueue.speedLimit.preset.1m", defaultValue: "1 MB/s")
        case .mbps5:
            return GotooL10n.text("taskQueue.speedLimit.preset.5m", defaultValue: "5 MB/s")
        case .mbps10:
            return GotooL10n.text("taskQueue.speedLimit.preset.10m", defaultValue: "10 MB/s")
        }
    }
}

/// Formatting and parsing helpers shared between the Transfer Queue footer button and speed limit popover.
public enum TransferSpeedLimitFormatter: Sendable {

    public static func parsedLimitKBps(from rawText: String) -> Int {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int(trimmed) else { return 0 }
        return max(0, parsed)
    }

    public static func formattedRate(kbps: Int) -> String {
        let clamped = max(0, kbps)
        guard clamped > 0 else {
            return GotooL10n.text("taskQueue.speedLimit.preset.unlimited", defaultValue: "Unlimited")
        }
        if clamped >= 1024, clamped % 1024 == 0 {
            return "\(clamped / 1024) MB/s"
        }
        return "\(clamped) KB/s"
    }

    public static func compactButtonLabel(uploadKBps: Int, downloadKBps: Int) -> String {
        let up = max(0, uploadKBps)
        let down = max(0, downloadKBps)
        if up == 0 && down == 0 {
            return GotooL10n.text("taskQueue.speedLimit.buttonUnlimited", defaultValue: "Speed")
        }
        if up == down {
            return formattedRate(kbps: up)
        }
        if up > 0 && down == 0 {
            return "↑ \(formattedRate(kbps: up))"
        }
        if down > 0 && up == 0 {
            return "↓ \(formattedRate(kbps: down))"
        }
        return "↑\(compactShortRate(kbps: up)) ↓\(compactShortRate(kbps: down))"
    }

    public static func tooltipText(uploadKBps: Int, downloadKBps: Int) -> String {
        String(
            format: GotooL10n.text(
                "taskQueue.speedLimit.buttonTooltipFormat",
                defaultValue: "Transfer Speed Limit · Upload: %@ · Download: %@"
            ),
            formattedRate(kbps: uploadKBps),
            formattedRate(kbps: downloadKBps)
        )
    }

    private static func compactShortRate(kbps: Int) -> String {
        if kbps >= 1024, kbps % 1024 == 0 {
            return "\(kbps / 1024)M"
        }
        return "\(kbps)K"
    }
}

/// Manages presentation and dismissal of the Transfer Queue speed limit `NSPopover`.
@MainActor
public final class TransferSpeedLimitPopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: TransferSpeedLimitPopoverController?
    public var animatesForTesting: Bool = true
    private weak var lastAnchorView: NSView?

    public func toggle(
        uploadKBps: Int,
        downloadKBps: Int,
        hasActiveSubprocessTransfers: Bool,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge = .minY,
        onLimitsChanged: @escaping (Int, Int) -> Void
    ) {
        if let existing = activePopover, existing.isShown {
            close()
            return
        }
        present(
            uploadKBps: uploadKBps,
            downloadKBps: downloadKBps,
            hasActiveSubprocessTransfers: hasActiveSubprocessTransfers,
            relativeTo: anchorView,
            preferredEdge: preferredEdge,
            onLimitsChanged: onLimitsChanged
        )
    }

    public func present(
        uploadKBps: Int,
        downloadKBps: Int,
        hasActiveSubprocessTransfers: Bool,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge = .minY,
        onLimitsChanged: @escaping (Int, Int) -> Void
    ) {
        close(restoreFocus: false)
        lastAnchorView = anchorView

        let controller = TransferSpeedLimitPopoverController(
            uploadKBps: uploadKBps,
            downloadKBps: downloadKBps,
            hasActiveSubprocessTransfers: hasActiveSubprocessTransfers
        )
        controller.onLimitsChanged = onLimitsChanged

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = animatesForTesting
        popover.delegate = self
        popover.contentViewController = controller
        controller.onPreferredSizeChanged = { [weak self, weak popover] size in
            guard let self, let popover, self.activePopover === popover else { return }
            popover.contentSize = size
        }

        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        } else {
            _ = controller.view
        }

        activePopover = popover
        activeController = controller
    }

    public func update(uploadKBps: Int, downloadKBps: Int, hasActiveSubprocessTransfers: Bool) {
        activeController?.syncState(
            uploadKBps: uploadKBps,
            downloadKBps: downloadKBps,
            hasActiveSubprocessTransfers: hasActiveSubprocessTransfers
        )
    }

    public func close() {
        close(restoreFocus: true)
    }

    private func close(restoreFocus: Bool) {
        let popoverToClose = activePopover
        activePopover = nil
        activeController = nil
        if let popoverToClose, popoverToClose.isShown {
            popoverToClose.performClose(nil)
        }
        if restoreFocus {
            restoreFocusToLastAnchorIfPossible()
        } else {
            lastAnchorView = nil
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        activePopover = nil
        activeController = nil
        restoreFocusToLastAnchorIfPossible()
    }

    private func restoreFocusToLastAnchorIfPossible() {
        guard let anchor = lastAnchorView else { return }
        lastAnchorView = nil
        guard let anchorWindow = anchor.window, anchor.acceptsFirstResponder else { return }
        _ = anchorWindow.makeFirstResponder(anchor)
    }
}

/// Compact AppKit popover controller for live bandwidth throttling inside `TaskListWindowController`.
@MainActor
public final class TransferSpeedLimitPopoverController: NSViewController, GotooThemeable, TextScaleResponsive {

    public var onLimitsChanged: ((Int, Int) -> Void)?
    internal var onPreferredSizeChanged: ((NSSize) -> Void)?

    public private(set) var uploadKBps: Int
    public private(set) var downloadKBps: Int
    public private(set) var hasActiveSubprocessTransfers: Bool

    private let rootView = FlippedView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let presetsLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var presetButtons: [TransferSpeedLimitPreset: GotooPillButton] = [:]
    private let dividerView = BackgroundView(frame: .zero)

    private let uploadLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let uploadField = GotooCapsuleTextField(frame: .zero)
    private let uploadUnitLabel = NSTextField.gotooOpticallyCenteredLabel("KB/s", alignment: .right)

    private let downloadLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let downloadField = GotooCapsuleTextField(frame: .zero)
    private let downloadUnitLabel = NSTextField.gotooOpticallyCenteredLabel("KB/s", alignment: .right)

    private let noteDividerView = BackgroundView(frame: .zero)
    private let subprocessNoteLabel = NSTextField(wrappingLabelWithString: "")

    nonisolated(unsafe) private var customInputDebounce: DispatchWorkItem?
    private var isProgrammaticFieldUpdate = false

    internal var presetButtonsForTesting: [TransferSpeedLimitPreset: GotooPillButton] { presetButtons }
    internal var uploadFieldForTesting: GotooCapsuleTextField { uploadField }
    internal var downloadFieldForTesting: GotooCapsuleTextField { downloadField }
    internal var subprocessNoteLabelForTesting: NSTextField { subprocessNoteLabel }

    public init(uploadKBps: Int, downloadKBps: Int, hasActiveSubprocessTransfers: Bool) {
        self.uploadKBps = max(0, uploadKBps)
        self.downloadKBps = max(0, downloadKBps)
        self.hasActiveSubprocessTransfers = hasActiveSubprocessTransfers
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        customInputDebounce?.cancel()
    }

    public override func loadView() {
        view = rootView
        buildUI()
        applyLocalizedStrings()
        applyTheme()
        applyTextScale()
        syncControlsFromState()
    }

    public func syncState(uploadKBps: Int, downloadKBps: Int, hasActiveSubprocessTransfers: Bool) {
        self.uploadKBps = max(0, uploadKBps)
        self.downloadKBps = max(0, downloadKBps)
        self.hasActiveSubprocessTransfers = hasActiveSubprocessTransfers
        guard isViewLoaded else { return }
        syncControlsFromState()
    }

    internal func selectPresetForTesting(_ preset: TransferSpeedLimitPreset) {
        applyPreset(preset)
    }

    internal func commitCustomLimitsForTesting(uploadText: String, downloadText: String) {
        customInputDebounce?.cancel()
        customInputDebounce = nil
        uploadField.stringValue = uploadText
        downloadField.stringValue = downloadText
        commitCustomFields()
    }

    private func buildUI() {
        titleLabel.setAccessibilityRole(.staticText)
        rootView.addSubview(titleLabel)
        rootView.addSubview(presetsLabel)

        for preset in TransferSpeedLimitPreset.allCases {
            let btn = GotooPillButton(title: preset.title, style: .neutral)
            btn.tag = preset.rawValue
            btn.target = self
            btn.action = #selector(presetClicked(_:))
            btn.setAccessibilityLabel(preset.title)
            rootView.addSubview(btn)
            presetButtons[preset] = btn
        }

        rootView.addSubview(dividerView)

        rootView.addSubview(uploadLabel)
        uploadField.onTextChanged = { [weak self] _ in
            guard let self, !self.isProgrammaticFieldUpdate else { return }
            self.scheduleCustomFieldCommit()
        }
        uploadField.onEndEditing = { [weak self] _ in
            guard let self, !self.isProgrammaticFieldUpdate else { return }
            self.customInputDebounce?.cancel()
            self.customInputDebounce = nil
            self.commitCustomFields()
        }
        uploadField.onSubmit = { [weak self] _ in
            guard let self else { return }
            self.customInputDebounce?.cancel()
            self.customInputDebounce = nil
            self.commitCustomFields()
        }
        rootView.addSubview(uploadField)
        rootView.addSubview(uploadUnitLabel)

        rootView.addSubview(downloadLabel)
        downloadField.onTextChanged = { [weak self] _ in
            guard let self, !self.isProgrammaticFieldUpdate else { return }
            self.scheduleCustomFieldCommit()
        }
        downloadField.onEndEditing = { [weak self] _ in
            guard let self, !self.isProgrammaticFieldUpdate else { return }
            self.customInputDebounce?.cancel()
            self.customInputDebounce = nil
            self.commitCustomFields()
        }
        downloadField.onSubmit = { [weak self] _ in
            guard let self else { return }
            self.customInputDebounce?.cancel()
            self.customInputDebounce = nil
            self.commitCustomFields()
        }
        rootView.addSubview(downloadField)
        rootView.addSubview(downloadUnitLabel)

        rootView.addSubview(noteDividerView)

        subprocessNoteLabel.maximumNumberOfLines = 3
        subprocessNoteLabel.lineBreakMode = .byWordWrapping
        rootView.addSubview(subprocessNoteLabel)
    }

    private func applyLocalizedStrings() {
        titleLabel.stringValue = GotooL10n.text(
            "taskQueue.speedLimit.popoverTitle",
            defaultValue: "Transfer Speed Limit"
        )
        presetsLabel.stringValue = GotooL10n.text(
            "taskQueue.speedLimit.presetsLabel",
            defaultValue: "Quick Presets"
        )
        for preset in TransferSpeedLimitPreset.allCases {
            presetButtons[preset]?.title = preset.title
            presetButtons[preset]?.setAccessibilityLabel(preset.title)
        }
        uploadLabel.stringValue = GotooL10n.text(
            "taskQueue.speedLimit.uploadLabel",
            defaultValue: "Upload"
        )
        downloadLabel.stringValue = GotooL10n.text(
            "taskQueue.speedLimit.downloadLabel",
            defaultValue: "Download"
        )
        let placeholder = GotooL10n.text(
            "prefs.general.tasks.bandwidthLimitPlaceholder",
            defaultValue: "0 (Unlimited)"
        )
        uploadField.placeholderString = placeholder
        downloadField.placeholderString = placeholder
        uploadField.textField.setAccessibilityLabel(
            GotooL10n.text("taskQueue.speedLimit.uploadAccessibilityLabel", defaultValue: "Upload speed limit in KB/s")
        )
        downloadField.textField.setAccessibilityLabel(
            GotooL10n.text("taskQueue.speedLimit.downloadAccessibilityLabel", defaultValue: "Download speed limit in KB/s")
        )
        updateSubprocessNoteText()
    }

    private func updateSubprocessNoteText() {
        if hasActiveSubprocessTransfers {
            subprocessNoteLabel.stringValue = GotooL10n.text(
                "taskQueue.speedLimit.subprocessActiveNote",
                defaultValue: "Active SFTP and FTP subprocesses apply the new cap on the next file. WebDAV and cloud transfers update immediately."
            )
        } else {
            subprocessNoteLabel.stringValue = GotooL10n.text(
                "taskQueue.speedLimit.subprocessDefaultNote",
                defaultValue: "WebDAV and cloud transfers update immediately. SFTP and FTP subprocesses apply changes on the next file."
            )
        }
    }

    private func syncControlsFromState() {
        let matchingPreset: TransferSpeedLimitPreset? =
            (uploadKBps == downloadKBps) ? TransferSpeedLimitPreset(rawValue: uploadKBps) : nil
        for preset in TransferSpeedLimitPreset.allCases {
            guard let btn = presetButtons[preset] else { continue }
            btn.style = (preset == matchingPreset) ? .accent : .neutral
        }

        let isEditingUpload = isEditing(uploadField)
        let isEditingDownload = isEditing(downloadField)
        isProgrammaticFieldUpdate = true
        if customInputDebounce == nil {
            if !isEditingUpload {
                uploadField.stringValue = uploadKBps > 0 ? "\(uploadKBps)" : ""
            }
            if !isEditingDownload {
                downloadField.stringValue = downloadKBps > 0 ? "\(downloadKBps)" : ""
            }
        }
        isProgrammaticFieldUpdate = false

        updateSubprocessNoteText()
        layoutControls()
    }

    private func isEditing(_ capsule: GotooCapsuleTextField) -> Bool {
        guard let editor = capsule.window?.firstResponder as? NSTextView else { return false }
        return editor.delegate as AnyObject? === capsule.textField
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        rootView.appearance = theme.appearance
        titleLabel.textColor = theme.inkPrimary
        presetsLabel.textColor = theme.inkSecondary
        dividerView.backgroundColor = theme.hairline
        noteDividerView.backgroundColor = theme.hairline
        uploadLabel.textColor = theme.inkPrimary
        downloadLabel.textColor = theme.inkPrimary
        uploadUnitLabel.textColor = theme.inkTertiary
        downloadUnitLabel.textColor = theme.inkTertiary
        subprocessNoteLabel.textColor = theme.inkSecondary
        for button in presetButtons.values {
            button.applyTheme()
        }
        uploadField.applyTheme()
        downloadField.applyTheme()
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontMedium(13)
        presetsLabel.font = DesignTokens.fontSmall()
        uploadLabel.font = DesignTokens.fontSmall()
        downloadLabel.font = DesignTokens.fontSmall()
        uploadUnitLabel.font = DesignTokens.fontSmall()
        downloadUnitLabel.font = DesignTokens.fontSmall()
        subprocessNoteLabel.font = DesignTokens.fontMicro()
        uploadField.applyTextScale()
        downloadField.applyTextScale()
        for button in presetButtons.values {
            button.invalidateIntrinsicContentSize()
        }
        layoutControls()
    }

    private func layoutControls() {
        let pad: CGFloat = 14
        let width = max(296, ceil(DesignTokens.scaledDimension(304)))
        let contentW = width - pad * 2
        var y: CGFloat = pad

        let titleH = max(20, ceil(DesignTokens.scaledDimension(20)))
        titleLabel.frame = NSRect(x: pad, y: y, width: contentW, height: titleH)
        y += titleH + 8

        let sectionH = max(16, ceil(DesignTokens.scaledDimension(16)))
        presetsLabel.frame = NSRect(x: pad, y: y, width: contentW, height: sectionH)
        y += sectionH + 6

        let pillH = max(24, ceil(DesignTokens.scaledDimension(24)))
        let pillGap: CGFloat = 6
        let row1Presets: [TransferSpeedLimitPreset] = [.unlimited, .kbps512, .mbps1]
        let row2Presets: [TransferSpeedLimitPreset] = [.mbps5, .mbps10]
        y = layoutPresetRow(row1Presets, x: pad, y: y, width: contentW, height: pillH, gap: pillGap)
        y += 6
        y = layoutPresetRow(row2Presets, x: pad, y: y, width: contentW, height: pillH, gap: pillGap)
        y += 10

        dividerView.frame = NSRect(x: pad, y: y, width: contentW, height: DesignTokens.strokeHairline)
        y += 10

        let rowH = max(26, ceil(DesignTokens.scaledDimension(26)))
        let labelW: CGFloat = max(72, ceil(DesignTokens.scaledDimension(74)))
        let unitW: CGFloat = max(34, ceil(DesignTokens.scaledDimension(36)))
        let fieldX = pad + labelW + 8
        let fieldW = max(90, contentW - labelW - unitW - 16)

        uploadLabel.frame = NSRect(x: pad, y: y, width: labelW, height: rowH)
        uploadField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: rowH)
        uploadUnitLabel.frame = NSRect(x: fieldX + fieldW + 8, y: y, width: unitW, height: rowH)
        y += rowH + 8

        downloadLabel.frame = NSRect(x: pad, y: y, width: labelW, height: rowH)
        downloadField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: rowH)
        downloadUnitLabel.frame = NSRect(x: fieldX + fieldW + 8, y: y, width: unitW, height: rowH)
        y += rowH + 10

        noteDividerView.frame = NSRect(x: pad, y: y, width: contentW, height: DesignTokens.strokeHairline)
        y += 8

        subprocessNoteLabel.preferredMaxLayoutWidth = contentW
        let noteSize = subprocessNoteLabel.sizeThatFits(NSSize(width: contentW, height: 120))
        let noteH = max(28, ceil(noteSize.height))
        subprocessNoteLabel.frame = NSRect(x: pad, y: y, width: contentW, height: noteH)
        y += noteH + pad

        let size = NSSize(width: width, height: y)
        rootView.frame = NSRect(origin: .zero, size: size)
        preferredContentSize = size
        onPreferredSizeChanged?(size)
    }

    private func layoutPresetRow(
        _ presets: [TransferSpeedLimitPreset],
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        gap: CGFloat
    ) -> CGFloat {
        guard !presets.isEmpty else { return y }
        let count = CGFloat(presets.count)
        let itemW = floor((width - gap * (count - 1)) / count)
        for (idx, preset) in presets.enumerated() {
            guard let btn = presetButtons[preset] else { continue }
            let itemX = x + CGFloat(idx) * (itemW + gap)
            btn.frame = NSRect(x: itemX, y: y, width: itemW, height: height)
        }
        return y + height
    }

    @objc private func presetClicked(_ sender: GotooPillButton) {
        guard let preset = TransferSpeedLimitPreset(rawValue: sender.tag) else { return }
        applyPreset(preset)
    }

    private func applyPreset(_ preset: TransferSpeedLimitPreset) {
        customInputDebounce?.cancel()
        customInputDebounce = nil
        uploadKBps = preset.rawValue
        downloadKBps = preset.rawValue
        syncControlsFromState()
        onLimitsChanged?(uploadKBps, downloadKBps)
    }

    private func scheduleCustomFieldCommit() {
        customInputDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.customInputDebounce = nil
            self?.commitCustomFields()
        }
        customInputDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    private func commitCustomFields() {
        let newUpload = TransferSpeedLimitFormatter.parsedLimitKBps(from: uploadField.stringValue)
        let newDownload = TransferSpeedLimitFormatter.parsedLimitKBps(from: downloadField.stringValue)
        uploadKBps = newUpload
        downloadKBps = newDownload
        syncControlsFromState()
        onLimitsChanged?(newUpload, newDownload)
    }
}
