import AppKit
import Foundation
import UniformTypeIdentifiers

/// Manages presentation and dismissal of the Home `Customize` `NSPopover`.
@MainActor
public final class HomeCustomizePopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: HomeCustomizePopoverController?

    public func toggle(
        customization: HomeCustomizationSettings,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge = .maxY,
        onChange: @escaping (HomeCustomizationSettings) -> Void
    ) {
        if let existing = activePopover, existing.isShown {
            close()
            return
        }
        present(
            customization: customization,
            relativeTo: anchorView,
            preferredEdge: preferredEdge,
            onChange: onChange
        )
    }

    public func present(
        customization: HomeCustomizationSettings,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge = .maxY,
        onChange: @escaping (HomeCustomizationSettings) -> Void
    ) {
        close()
        let controller = HomeCustomizePopoverController(customization: customization)
        controller.onCustomizationChanged = onChange
        controller.hostWindowProvider = { [weak anchorView] in
            anchorView?.window
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = controller
        controller.onModalPickerStateChanged = { [weak self, weak popover] isPresenting in
            guard let self, let popover, self.activePopover === popover else { return }
            self.activePopover?.behavior = isPresenting ? .applicationDefined : .transient
        }
        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        } else {
            _ = controller.view
        }

        activePopover = popover
        activeController = controller
    }

    public func close() {
        activePopover?.performClose(nil)
        activePopover = nil
        activeController = nil
    }

    public func popoverDidClose(_ notification: Notification) {
        activePopover = nil
        activeController = nil
    }
}

/// Compact native AppKit popover controller for customizing Home widgets, Pinned Folder, and background themes.
@MainActor
public final class HomeCustomizePopoverController: NSViewController {

    public var onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
    internal var hostWindowProvider: (() -> NSWindow?)?
    internal var onModalPickerStateChanged: ((Bool) -> Void)?
    public private(set) var customization: HomeCustomizationSettings
    private var isPresentingModalPicker = false

    @MainActor
    private final class ModalPickerFallbackState {
        let customization: HomeCustomizationSettings
        let onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
        let onModalPickerStateChanged: ((Bool) -> Void)?

        init(
            customization: HomeCustomizationSettings,
            onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?,
            onModalPickerStateChanged: ((Bool) -> Void)?
        ) {
            self.customization = customization
            self.onCustomizationChanged = onCustomizationChanged
            self.onModalPickerStateChanged = onModalPickerStateChanged
        }
    }

    private let rootView = FlippedView(frame: .zero)
    private let headerLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let widgetsSectionLabel = NSTextField.gotooOpticallyCenteredLabel("")

    private let recentsRowIcon = GotooCenteredSymbolView(symbol: "clock.arrow.circlepath", pointSize: 12.5, weight: .medium)
    private let recentsRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let recentsSwitch = GotooToggleSwitch(isOn: true)

    private let downloadsRowIcon = GotooCenteredSymbolView(symbol: "arrow.down.circle", pointSize: 12.5, weight: .medium)
    private let downloadsRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let downloadsSwitch = GotooToggleSwitch(isOn: true)

    private let diskRowIcon = GotooCenteredSymbolView(symbol: "internaldrive", pointSize: 12.5, weight: .medium)
    private let diskRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let diskSwitch = GotooToggleSwitch(isOn: true)

    private let pinnedRowIcon = GotooCenteredSymbolView(symbol: "pin", pointSize: 12.5, weight: .medium)
    private let pinnedRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let pinnedSwitch = GotooToggleSwitch(isOn: true)

    private let pinnedFolderValueLabel = NSTextField.gotooOpticallyCenteredLabel("", lineBreakMode: .byTruncatingMiddle)
    private let choosePinnedFolderButton = GotooPillButton(title: "", symbol: "folder", style: .neutral)

    private let dividerView = BackgroundView(frame: .zero)
    private let backgroundSectionLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let noneBackgroundButton = GotooPillButton(title: "", symbol: "nosign", style: .neutral)
    private let customImageButton = GotooPillButton(title: "", symbol: "photo", style: .neutral)
    private var presetSwatchButtons: [HomeBackgroundPresetSwatchButton] = []

    private let blurTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let blurValueLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let blurSlider = NSSlider(value: 0, minValue: 0, maxValue: 24, target: nil, action: nil)

    private let tintTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let tintValueLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let tintSlider = NSSlider(value: 0.18, minValue: 0, maxValue: 0.65, target: nil, action: nil)

    private let footerDividerView = BackgroundView(frame: .zero)
    private let resetButton = GotooPillButton(title: "", symbol: "arrow.counterclockwise", style: .ghost)

    internal var recentsSwitchForTesting: GotooToggleSwitch { recentsSwitch }
    internal var downloadsSwitchForTesting: GotooToggleSwitch { downloadsSwitch }
    internal var diskSwitchForTesting: GotooToggleSwitch { diskSwitch }
    internal var pinnedSwitchForTesting: GotooToggleSwitch { pinnedSwitch }
    internal var choosePinnedFolderButtonForTesting: GotooPillButton { choosePinnedFolderButton }
    internal var noneBackgroundButtonForTesting: GotooPillButton { noneBackgroundButton }
    internal var customImageButtonForTesting: GotooPillButton { customImageButton }
    internal var presetSwatchButtonsForTesting: [HomeBackgroundPresetSwatchButton] { presetSwatchButtons }
    internal var blurSliderForTesting: NSSlider { blurSlider }
    internal var tintSliderForTesting: NSSlider { tintSlider }
    internal var resetButtonForTesting: GotooPillButton { resetButton }

    public init(customization: HomeCustomizationSettings) {
        self.customization = customization
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        rootView.wantsLayer = true
        view = rootView
        setupControls()
        syncFromCustomization()
        applyTheme()
        layoutControls()
    }

    public func updateCustomization(_ newCustomization: HomeCustomizationSettings) {
        customization = newCustomization
        guard isViewLoaded else { return }
        syncFromCustomization()
        layoutControls()
    }

    private func setupControls() {
        headerLabel.stringValue = GotooL10n.text("home.customize.title", defaultValue: "Customize Home")
        widgetsSectionLabel.stringValue = GotooL10n.text("home.customize.widgets", defaultValue: "Widgets")

        recentsRowLabel.stringValue = GotooL10n.text("home.section.recents", defaultValue: "Smart Recents")
        downloadsRowLabel.stringValue = GotooL10n.text("home.section.downloads", defaultValue: "Downloads Inbox")
        diskRowLabel.stringValue = GotooL10n.text("home.section.diskSpace", defaultValue: "Disk Space")
        pinnedRowLabel.stringValue = GotooL10n.text("home.section.pinnedFolder", defaultValue: "Pinned Folder")

        recentsSwitch.setAccessibilityLabel(recentsRowLabel.stringValue)
        downloadsSwitch.setAccessibilityLabel(downloadsRowLabel.stringValue)
        diskSwitch.setAccessibilityLabel(diskRowLabel.stringValue)
        pinnedSwitch.setAccessibilityLabel(pinnedRowLabel.stringValue)

        recentsSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.showSmartRecents = isOn }
        }
        downloadsSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.showDownloadsInbox = isOn }
        }
        diskSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.showDiskSpace = isOn }
        }
        pinnedSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.showPinnedFolder = isOn }
        }

        choosePinnedFolderButton.title = GotooL10n.text("home.pinnedFolder.choose", defaultValue: "Choose…")
        choosePinnedFolderButton.toolTip = GotooL10n.text(
            "home.pinnedFolder.chooseTooltip",
            defaultValue: "Choose a local folder to pin on Home"
        )
        choosePinnedFolderButton.horizontalPadding = 8
        choosePinnedFolderButton.verticalPadding = 2
        choosePinnedFolderButton.symbolPointSize = 10.5
        choosePinnedFolderButton.target = self
        choosePinnedFolderButton.action = #selector(choosePinnedFolderClicked)
        choosePinnedFolderButton.setAccessibilityLabel(choosePinnedFolderButton.title)

        backgroundSectionLabel.stringValue = GotooL10n.text(
            "home.customize.editBackground",
            defaultValue: "Edit Background"
        )

        noneBackgroundButton.title = GotooL10n.text("home.background.none", defaultValue: "None")
        noneBackgroundButton.toolTip = GotooL10n.text(
            "home.background.noneTooltip",
            defaultValue: "Use default canvas background"
        )
        noneBackgroundButton.isToggleable = true
        noneBackgroundButton.horizontalPadding = 9
        noneBackgroundButton.verticalPadding = 3
        noneBackgroundButton.symbolPointSize = 10.5
        noneBackgroundButton.target = self
        noneBackgroundButton.action = #selector(noneBackgroundClicked)
        noneBackgroundButton.setAccessibilityLabel(noneBackgroundButton.title)

        customImageButton.title = GotooL10n.text("home.background.customImage", defaultValue: "Custom Image…")
        customImageButton.toolTip = GotooL10n.text(
            "home.background.customImageTooltip",
            defaultValue: "Choose a local image for Home background"
        )
        customImageButton.isToggleable = true
        customImageButton.horizontalPadding = 9
        customImageButton.verticalPadding = 3
        customImageButton.symbolPointSize = 10.5
        customImageButton.target = self
        customImageButton.action = #selector(chooseCustomImageClicked)
        customImageButton.setAccessibilityLabel(customImageButton.title)

        for preset in HomeBackgroundPreset.allCases {
            let swatch = HomeBackgroundPresetSwatchButton(preset: preset)
            swatch.onSelect = { [weak self] selectedPreset in
                self?.mutateCustomization {
                    $0.background.mode = .gradient
                    $0.background.preset = selectedPreset
                }
            }
            presetSwatchButtons.append(swatch)
        }

        blurTitleLabel.stringValue = GotooL10n.text("home.background.blur", defaultValue: "Blur")
        blurSlider.isContinuous = true
        blurSlider.target = self
        blurSlider.action = #selector(blurSliderChanged(_:))
        blurSlider.setAccessibilityLabel(blurTitleLabel.stringValue)

        tintTitleLabel.stringValue = GotooL10n.text("home.background.tint", defaultValue: "Tint")
        tintSlider.isContinuous = true
        tintSlider.target = self
        tintSlider.action = #selector(tintSliderChanged(_:))
        tintSlider.setAccessibilityLabel(tintTitleLabel.stringValue)

        resetButton.title = GotooL10n.text("home.customize.reset", defaultValue: "Reset to Defaults")
        resetButton.toolTip = GotooL10n.text(
            "home.customize.resetTooltip",
            defaultValue: "Restore default Home widgets and background"
        )
        resetButton.horizontalPadding = 8
        resetButton.verticalPadding = 3
        resetButton.symbolPointSize = 10.5
        resetButton.target = self
        resetButton.action = #selector(resetClicked)
        resetButton.setAccessibilityLabel(resetButton.title)

        let allViews: [NSView] = [
            headerLabel,
            widgetsSectionLabel,
            recentsRowIcon, recentsRowLabel, recentsSwitch,
            downloadsRowIcon, downloadsRowLabel, downloadsSwitch,
            diskRowIcon, diskRowLabel, diskSwitch,
            pinnedRowIcon, pinnedRowLabel, pinnedSwitch,
            pinnedFolderValueLabel, choosePinnedFolderButton,
            dividerView,
            backgroundSectionLabel,
            noneBackgroundButton, customImageButton,
            blurTitleLabel, blurValueLabel, blurSlider,
            tintTitleLabel, tintValueLabel, tintSlider,
            footerDividerView,
            resetButton,
        ]
        for subview in allViews {
            rootView.addSubview(subview)
        }
        for swatch in presetSwatchButtons {
            rootView.addSubview(swatch)
        }
    }

    public func applyTheme(_ overrideTheme: ResolvedTheme? = nil) {
        let theme = overrideTheme ?? AppState.shared.resolvedTheme
        rootView.appearance = theme.appearance

        headerLabel.font = DesignTokens.fontMedium(13)
        headerLabel.textColor = theme.inkPrimary

        widgetsSectionLabel.font = DesignTokens.fontSection(10.5)
        widgetsSectionLabel.textColor = theme.inkTertiary
        backgroundSectionLabel.font = DesignTokens.fontSection(10.5)
        backgroundSectionLabel.textColor = theme.inkTertiary

        for icon in [recentsRowIcon, downloadsRowIcon, diskRowIcon, pinnedRowIcon] {
            icon.tintColor = theme.accent
        }
        for label in [recentsRowLabel, downloadsRowLabel, diskRowLabel, pinnedRowLabel] {
            label.font = DesignTokens.fontBody(12)
            label.textColor = theme.inkPrimary
        }
        for toggle in [recentsSwitch, downloadsSwitch, diskSwitch, pinnedSwitch] {
            toggle.applyTheme()
        }

        pinnedFolderValueLabel.font = DesignTokens.fontSmall(11)
        pinnedFolderValueLabel.textColor = theme.inkSecondary
        choosePinnedFolderButton.applyTheme()

        dividerView.backgroundColor = theme.hairline
        footerDividerView.backgroundColor = theme.hairline

        noneBackgroundButton.applyTheme()
        customImageButton.applyTheme()
        for swatch in presetSwatchButtons {
            swatch.applyTheme(theme)
        }

        blurTitleLabel.font = DesignTokens.fontSmall(11)
        blurTitleLabel.textColor = theme.inkSecondary
        blurValueLabel.font = DesignTokens.fontMonoDigits(10.5)
        blurValueLabel.textColor = theme.inkTertiary

        tintTitleLabel.font = DesignTokens.fontSmall(11)
        tintTitleLabel.textColor = theme.inkSecondary
        tintValueLabel.font = DesignTokens.fontMonoDigits(10.5)
        tintValueLabel.textColor = theme.inkTertiary

        resetButton.applyTheme()
    }

    private func syncFromCustomization() {
        recentsSwitch.isOn = customization.showSmartRecents
        downloadsSwitch.isOn = customization.showDownloadsInbox
        diskSwitch.isOn = customization.showDiskSpace
        pinnedSwitch.isOn = customization.showPinnedFolder

        let pinnedPath = customization.pinnedFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if pinnedPath.isEmpty {
            pinnedFolderValueLabel.stringValue = GotooL10n.text("home.pinnedFolder.notSet", defaultValue: "Not set")
            pinnedFolderValueLabel.toolTip = nil
        } else {
            let folderURL = URL(fileURLWithPath: (pinnedPath as NSString).expandingTildeInPath).standardizedFileURL
            pinnedFolderValueLabel.stringValue = folderURL.lastPathComponent.isEmpty ? folderURL.path : folderURL.lastPathComponent
            pinnedFolderValueLabel.toolTip = folderURL.path
        }

        noneBackgroundButton.isToggledOn = customization.background.mode == .none
        customImageButton.isToggledOn = customization.background.mode == .customImage
        for swatch in presetSwatchButtons {
            swatch.isSelectedPreset =
                customization.background.mode == .gradient
                && customization.background.preset == swatch.preset
        }

        let showImageControls = customization.background.mode == .customImage && !customization.background.customImagePath.isEmpty
        blurTitleLabel.isHidden = !showImageControls
        blurValueLabel.isHidden = !showImageControls
        blurSlider.isHidden = !showImageControls
        tintTitleLabel.isHidden = !showImageControls
        tintValueLabel.isHidden = !showImageControls
        tintSlider.isHidden = !showImageControls

        blurSlider.doubleValue = customization.background.blurRadius
        blurValueLabel.stringValue = "\(Int(customization.background.blurRadius.rounded()))pt"
        tintSlider.doubleValue = customization.background.tintOpacity
        tintValueLabel.stringValue = "\(Int((customization.background.tintOpacity * 100).rounded()))%"
    }

    private func layoutControls() {
        let width: CGFloat = 292
        let pad: CGFloat = 14
        let innerW = width - pad * 2
        var y: CGFloat = 12

        headerLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 20)
        y += 26

        widgetsSectionLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 15)
        y += 19

        let rowH: CGFloat = 26
        let switchW: CGFloat = 36
        let rows: [(GotooCenteredSymbolView, NSTextField, GotooToggleSwitch)] = [
            (recentsRowIcon, recentsRowLabel, recentsSwitch),
            (downloadsRowIcon, downloadsRowLabel, downloadsSwitch),
            (diskRowIcon, diskRowLabel, diskSwitch),
            (pinnedRowIcon, pinnedRowLabel, pinnedSwitch),
        ]
        for (icon, label, toggle) in rows {
            icon.frame = NSRect(x: pad, y: y, width: 16, height: rowH)
            toggle.frame = NSRect(
                x: pad + innerW - switchW, y: y + floor((rowH - DesignTokens.minPointerTarget) / 2), width: switchW, height: DesignTokens.minPointerTarget)
            label.frame = NSRect(x: pad + 22, y: y, width: max(0, toggle.frame.minX - (pad + 22) - 8), height: rowH)
            y += rowH + 2
        }

        y += 2
        let chooseW = min(110, max(78, ceil(choosePinnedFolderButton.intrinsicContentSize.width)))
        choosePinnedFolderButton.frame = NSRect(x: pad + innerW - chooseW, y: y, width: chooseW, height: DesignTokens.minPointerTargetSize)
        pinnedFolderValueLabel.frame = NSRect(
            x: pad + 22,
            y: y,
            width: max(0, choosePinnedFolderButton.frame.minX - (pad + 22) - 8),
            height: DesignTokens.minPointerTargetSize
        )
        y += DesignTokens.minPointerTargetSize + 10

        dividerView.frame = NSRect(x: pad, y: y, width: innerW, height: DesignTokens.strokeHairline)
        y += 10

        backgroundSectionLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 15)
        y += 19

        let btnGap: CGFloat = 8
        let halfBtnW = floor((innerW - btnGap) / 2)
        noneBackgroundButton.frame = NSRect(x: pad, y: y, width: halfBtnW, height: DesignTokens.minPointerTargetSize)
        customImageButton.frame = NSRect(x: pad + halfBtnW + btnGap, y: y, width: innerW - halfBtnW - btnGap, height: DesignTokens.minPointerTargetSize)
        y += DesignTokens.minPointerTargetSize + 10

        let swatchCols = 3
        let swatchGap: CGFloat = 8
        let swatchW = floor((innerW - swatchGap * CGFloat(swatchCols - 1)) / CGFloat(swatchCols))
        let swatchH: CGFloat = 34
        for (idx, swatch) in presetSwatchButtons.enumerated() {
            let col = idx % swatchCols
            let row = idx / swatchCols
            let sx = pad + CGFloat(col) * (swatchW + swatchGap)
            let sy = y + CGFloat(row) * (swatchH + swatchGap)
            swatch.frame = NSRect(x: sx, y: sy, width: swatchW, height: swatchH)
        }
        let swatchRows = (presetSwatchButtons.count + swatchCols - 1) / swatchCols
        y += CGFloat(swatchRows) * swatchH + CGFloat(max(0, swatchRows - 1)) * swatchGap + 10

        if !blurSlider.isHidden {
            let sliderRowH: CGFloat = 20
            let valueW: CGFloat = 36
            blurTitleLabel.frame = NSRect(x: pad, y: y, width: 44, height: sliderRowH)
            blurValueLabel.frame = NSRect(x: pad + innerW - valueW, y: y, width: valueW, height: sliderRowH)
            blurSlider.frame = NSRect(
                x: blurTitleLabel.frame.maxX + 6,
                y: y,
                width: max(40, blurValueLabel.frame.minX - blurTitleLabel.frame.maxX - 12),
                height: sliderRowH
            )
            y += sliderRowH + 6

            tintTitleLabel.frame = NSRect(x: pad, y: y, width: 44, height: sliderRowH)
            tintValueLabel.frame = NSRect(x: pad + innerW - valueW, y: y, width: valueW, height: sliderRowH)
            tintSlider.frame = NSRect(
                x: tintTitleLabel.frame.maxX + 6,
                y: y,
                width: max(40, tintValueLabel.frame.minX - tintTitleLabel.frame.maxX - 12),
                height: sliderRowH
            )
            y += sliderRowH + 10
        }

        footerDividerView.frame = NSRect(x: pad, y: y, width: innerW, height: DesignTokens.strokeHairline)
        y += 8

        let resetW = min(innerW, max(120, ceil(resetButton.intrinsicContentSize.width)))
        resetButton.frame = NSRect(x: pad, y: y, width: resetW, height: DesignTokens.minPointerTargetSize)
        y += DesignTokens.minPointerTargetSize + 12

        preferredContentSize = NSSize(width: width, height: y)
        rootView.frame = NSRect(origin: .zero, size: preferredContentSize)
    }

    private func mutateCustomization(_ transform: (inout HomeCustomizationSettings) -> Void) {
        var updated = customization
        transform(&updated)
        customization = updated
        syncFromCustomization()
        layoutControls()
        onCustomizationChanged?(updated)
    }

    private func presentModalPicker(
        _ panel: NSOpenPanel,
        applySelection: @escaping @MainActor (URL, inout HomeCustomizationSettings) -> Void
    ) {
        guard !isPresentingModalPicker else { return }
        isPresentingModalPicker = true
        let hostWindow = hostWindowProvider?() ?? view.window
        let fallback = ModalPickerFallbackState(
            customization: customization,
            onCustomizationChanged: onCustomizationChanged,
            onModalPickerStateChanged: onModalPickerStateChanged
        )
        onModalPickerStateChanged?(true)

        Task { @MainActor [weak self] in
            defer {
                self?.isPresentingModalPicker = false
                fallback.onModalPickerStateChanged?(false)
            }
            guard let selectedURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else {
                return
            }
            if let self {
                self.mutateCustomization { settings in
                    applySelection(selectedURL, &settings)
                }
            } else {
                var updated = fallback.customization
                applySelection(selectedURL, &updated)
                fallback.onCustomizationChanged?(updated)
            }
        }
    }

    @objc private func choosePinnedFolderClicked() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = GotooL10n.text("home.pinnedFolder.panelPrompt", defaultValue: "Pin Folder")
        panel.message = GotooL10n.text(
            "home.pinnedFolder.panelMessage",
            defaultValue: "Choose a local folder to display on Home"
        )
        presentModalPicker(panel) { selectedURL, settings in
            settings.pinnedFolderPath = selectedURL.standardizedFileURL.path
            settings.showPinnedFolder = true
        }
    }

    @objc private func noneBackgroundClicked() {
        mutateCustomization {
            $0.background.mode = .none
        }
    }

    @objc private func chooseCustomImageClicked() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = GotooL10n.text("home.background.panelPrompt", defaultValue: "Use Image")
        panel.message = GotooL10n.text(
            "home.background.panelMessage",
            defaultValue: "Choose a local image file for the Home background"
        )
        presentModalPicker(panel) { selectedURL, settings in
            settings.background.mode = .customImage
            settings.background.customImagePath = selectedURL.standardizedFileURL.path
        }
    }

    @objc private func blurSliderChanged(_ sender: NSSlider) {
        let roundedValue = HomeBackgroundConfig.clampBlurRadius(sender.doubleValue).rounded()
        guard roundedValue != customization.background.blurRadius else {
            return
        }
        mutateCustomization {
            $0.background.blurRadius = roundedValue
        }
    }

    @objc private func tintSliderChanged(_ sender: NSSlider) {
        let value = HomeBackgroundConfig.clampTintOpacity(sender.doubleValue)
        mutateCustomization {
            $0.background.tintOpacity = value
        }
    }

    @objc private func resetClicked() {
        mutateCustomization {
            $0 = .defaults
        }
    }
}

/// Clickable gradient swatch button used inside `HomeCustomizePopoverController`.
@MainActor
internal final class HomeBackgroundPresetSwatchButton: GotooFocusableView {

    let preset: HomeBackgroundPreset
    var onSelect: ((HomeBackgroundPreset) -> Void)?
    var isSelectedPreset: Bool = false {
        didSet {
            if isSelectedPreset != oldValue {
                needsDisplay = true
            }
        }
    }

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }
    private var currentTheme = AppState.shared.resolvedTheme

    init(preset: HomeBackgroundPreset) {
        self.preset = preset
        super.init(frame: .zero)
        let title = preset.localizedTitle
        toolTip = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? {
        isSelectedPreset ? 1 : 0
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cornerRadius = DesignTokens.radiusControl
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        ctx.saveGState()
        clipPath.addClip()
        HomeBackgroundRenderer.drawGradient(preset: preset, in: ctx, rect: bounds)
        ctx.restoreGState()

        let borderWidth: CGFloat =
            isSelectedPreset
            ? 1.5
            : (currentTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline)
        let borderColor: NSColor =
            isSelectedPreset
            ? currentTheme.accent
            : (currentTheme.isIncreasedContrast ? currentTheme.strokeStrong : currentTheme.hairline)
        let inset = borderWidth / 2
        let borderPath = NSBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        borderPath.lineWidth = borderWidth
        borderColor.setStroke()
        borderPath.stroke()

        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(preset)
        return true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(preset)
        }
    }
}
