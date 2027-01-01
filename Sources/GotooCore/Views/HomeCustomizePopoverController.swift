import AppKit
import Foundation
import UniformTypeIdentifiers

/// Manages presentation and dismissal of the Home `Customize` `NSPopover`.
@MainActor
public final class HomeCustomizePopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: HomeCustomizePopoverController?
    private weak var lastAnchorView: NSView?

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
        close(restoreFocus: false)
        lastAnchorView = anchorView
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
        controller.rebuildKeyViewLoop(assignInitialFocus: true)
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

/// Compact native AppKit popover controller for customizing Home widgets, Pinned Folder, and background themes.
@MainActor
public final class HomeCustomizePopoverController: NSViewController, TextScaleResponsive {

    public var onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    internal var hostWindowProvider: (() -> NSWindow?)?
    internal var onModalPickerStateChanged: ((Bool) -> Void)?
    internal var onPreferredSizeChanged: ((NSSize) -> Void)?
    internal var screenVisibleFrameOverrideForTesting: NSRect?
    public private(set) var customization: HomeCustomizationSettings
    private var isPresentingModalPicker = false

    @MainActor
    private final class ModalPickerFallbackState {
        let customization: HomeCustomizationSettings
        let onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
        let onModalPickerStateChanged: ((Bool) -> Void)?
        let announcementService: AccessibilityAnnouncementService

        init(
            customization: HomeCustomizationSettings,
            onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?,
            onModalPickerStateChanged: ((Bool) -> Void)?,
            announcementService: AccessibilityAnnouncementService
        ) {
            self.customization = customization
            self.onCustomizationChanged = onCustomizationChanged
            self.onModalPickerStateChanged = onModalPickerStateChanged
            self.announcementService = announcementService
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

    private let imageStyleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let imageStyleSegmented = GotooSegmentedPill(frame: .zero)

    private let matchSidebarRowIcon = GotooCenteredSymbolView(symbol: "sidebar.left", pointSize: 12.5, weight: .medium)
    private let matchSidebarRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let matchSidebarSwitch = GotooToggleSwitch(isOn: false)

    private let colorfulSidebarIconsRowIcon = GotooCenteredSymbolView(symbol: "paintpalette", pointSize: 12.5, weight: .medium)
    private let colorfulSidebarIconsRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let colorfulSidebarIconsSwitch = GotooToggleSwitch(isOn: false)

    private let footerDividerView = BackgroundView(frame: .zero)
    private let resetButton = GotooPillButton(title: "", symbol: "arrow.counterclockwise", style: .ghost)

    internal var recentsSwitchForTesting: GotooToggleSwitch { recentsSwitch }
    internal var diskSwitchForTesting: GotooToggleSwitch { diskSwitch }
    internal var choosePinnedFolderButtonForTesting: GotooPillButton { choosePinnedFolderButton }
    internal var noneBackgroundButtonForTesting: GotooPillButton { noneBackgroundButton }
    internal var customImageButtonForTesting: GotooPillButton { customImageButton }
    internal var presetSwatchButtonsForTesting: [HomeBackgroundPresetSwatchButton] { presetSwatchButtons }
    internal var imageStyleSegmentedForTesting: GotooSegmentedPill { imageStyleSegmented }
    internal var matchSidebarSwitchForTesting: GotooToggleSwitch { matchSidebarSwitch }
    internal var colorfulSidebarIconsSwitchForTesting: GotooToggleSwitch { colorfulSidebarIconsSwitch }
    internal var blurSliderForTesting: NSSlider { blurSlider }
    internal var tintSliderForTesting: NSSlider { tintSlider }
    internal var resetButtonForTesting: GotooPillButton { resetButton }
    internal var headerLabelForTesting: NSTextField { headerLabel }
    internal var widgetsSectionLabelForTesting: NSTextField { widgetsSectionLabel }
    internal var backgroundSectionLabelForTesting: NSTextField { backgroundSectionLabel }
    internal var rowLabelsForTesting: [NSTextField] {
        [
            recentsRowLabel,
            downloadsRowLabel,
            diskRowLabel,
            pinnedRowLabel,
            matchSidebarRowLabel,
            colorfulSidebarIconsRowLabel,
        ]
    }
    internal var blurTitleLabelForTesting: NSTextField { blurTitleLabel }
    internal var blurValueLabelForTesting: NSTextField { blurValueLabel }
    internal var tintTitleLabelForTesting: NSTextField { tintTitleLabel }
    internal var tintValueLabelForTesting: NSTextField { tintValueLabel }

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

        imageStyleLabel.stringValue = GotooL10n.text("home.background.style", defaultValue: "Style")
        imageStyleSegmented.configure(items: [
            GotooSegmentedPill.Item(
                title: GotooL10n.text("home.background.style.photo", defaultValue: "Photo"),
                symbol: "photo",
                tooltip: GotooL10n.text("home.background.style.photoTooltip", defaultValue: "Render custom wallpaper as a full-detail photo")
            ),
            GotooSegmentedPill.Item(
                title: GotooL10n.text("home.background.style.mosaic", defaultValue: "Mosaic"),
                symbol: "square.grid.3x3",
                tooltip: GotooL10n.text("home.background.style.mosaicTooltip", defaultValue: "Render custom wallpaper as a geometric coloured-square mosaic")
            ),
        ])
        imageStyleSegmented.setAccessibilityLabel(imageStyleLabel.stringValue)
        imageStyleSegmented.onSelect = { [weak self] index in
            let style: HomeBackgroundImageStyle = index == 1 ? .mosaic : .photo
            self?.mutateCustomization { $0.background.imageStyle = style }
        }

        matchSidebarRowLabel.stringValue = GotooL10n.text(
            "home.background.matchSidebar",
            defaultValue: "Match the Sidebar"
        )
        matchSidebarSwitch.setAccessibilityLabel(matchSidebarRowLabel.stringValue)
        matchSidebarSwitch.toolTip = GotooL10n.text(
            "home.background.matchSidebarTooltip",
            defaultValue: "Tint and frost the sidebar to harmonize with the active Home background"
        )
        matchSidebarSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.background.matchSidebar = isOn }
        }

        colorfulSidebarIconsRowLabel.stringValue = GotooL10n.text(
            "home.customize.colorfulSidebarIcons",
            defaultValue: "Colourful Sidebar Icons"
        )
        colorfulSidebarIconsSwitch.setAccessibilityLabel(colorfulSidebarIconsRowLabel.stringValue)
        colorfulSidebarIconsSwitch.toolTip = GotooL10n.text(
            "home.customize.colorfulSidebarIconsTooltip",
            defaultValue: "Tint sidebar locations, volumes, and smart sections with semantic colours"
        )
        colorfulSidebarIconsSwitch.onToggle = { [weak self] isOn in
            self?.mutateCustomization { $0.colorfulSidebarIcons = isOn }
        }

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

        let leadingViews: [NSView] = [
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
        ]
        let trailingViews: [NSView] = [
            matchSidebarRowIcon, matchSidebarRowLabel, matchSidebarSwitch,
            colorfulSidebarIconsRowIcon, colorfulSidebarIconsRowLabel, colorfulSidebarIconsSwitch,
            imageStyleLabel, imageStyleSegmented,
            blurTitleLabel, blurValueLabel, blurSlider,
            tintTitleLabel, tintValueLabel, tintSlider,
            footerDividerView,
            resetButton,
        ]
        for subview in leadingViews {
            rootView.addSubview(subview)
        }
        for swatch in presetSwatchButtons {
            rootView.addSubview(swatch)
        }
        for subview in trailingViews {
            rootView.addSubview(subview)
        }
    }

    public func applyTextScale() {
        headerLabel.font = DesignTokens.fontMedium(13)
        widgetsSectionLabel.font = DesignTokens.fontSection(10.5)
        backgroundSectionLabel.font = DesignTokens.fontSection(10.5)

        let scaledIconPointSize = DesignTokens.scaledDimension(12.5)
        for icon in [recentsRowIcon, downloadsRowIcon, diskRowIcon, pinnedRowIcon, matchSidebarRowIcon, colorfulSidebarIconsRowIcon] {
            icon.pointSize = scaledIconPointSize
        }
        for label in [recentsRowLabel, downloadsRowLabel, diskRowLabel, pinnedRowLabel, matchSidebarRowLabel, colorfulSidebarIconsRowLabel] {
            label.font = DesignTokens.fontBody(12)
        }

        pinnedFolderValueLabel.font = DesignTokens.fontSmall(11)
        imageStyleLabel.font = DesignTokens.fontSmall(11)
        imageStyleSegmented.applyTextScale()
        blurTitleLabel.font = DesignTokens.fontSmall(11)
        blurValueLabel.font = DesignTokens.fontMonoDigits(10.5)
        tintTitleLabel.font = DesignTokens.fontSmall(11)
        tintValueLabel.font = DesignTokens.fontMonoDigits(10.5)

        let pillFont = DesignTokens.fontMedium(11)
        let pillSymbolSize = DesignTokens.scaledDimension(10.5)
        for button in [choosePinnedFolderButton, noneBackgroundButton, customImageButton, resetButton] {
            button.font = pillFont
            button.symbolPointSize = pillSymbolSize
        }

        if isViewLoaded {
            layoutControls()
        }
    }

    public func applyTheme(_ overrideTheme: ResolvedTheme? = nil) {
        let theme = overrideTheme ?? AppState.shared.resolvedTheme
        rootView.appearance = theme.appearance

        headerLabel.textColor = theme.inkPrimary
        widgetsSectionLabel.textColor = theme.inkTertiary
        backgroundSectionLabel.textColor = theme.inkTertiary

        for icon in [recentsRowIcon, downloadsRowIcon, diskRowIcon, pinnedRowIcon, matchSidebarRowIcon, colorfulSidebarIconsRowIcon] {
            icon.tintColor = theme.accent
        }
        for label in [recentsRowLabel, downloadsRowLabel, diskRowLabel, pinnedRowLabel, matchSidebarRowLabel, colorfulSidebarIconsRowLabel] {
            label.textColor = theme.inkPrimary
        }
        for toggle in [recentsSwitch, downloadsSwitch, diskSwitch, pinnedSwitch, matchSidebarSwitch, colorfulSidebarIconsSwitch] {
            toggle.applyTheme()
        }

        pinnedFolderValueLabel.textColor = theme.inkSecondary
        choosePinnedFolderButton.applyTheme()

        dividerView.backgroundColor = theme.hairline
        footerDividerView.backgroundColor = theme.hairline

        noneBackgroundButton.applyTheme()
        customImageButton.applyTheme()
        for swatch in presetSwatchButtons {
            swatch.applyTheme(theme)
        }

        imageStyleLabel.textColor = theme.inkSecondary
        imageStyleSegmented.applyTheme()
        blurTitleLabel.textColor = theme.inkSecondary
        blurValueLabel.textColor = theme.inkTertiary
        tintTitleLabel.textColor = theme.inkSecondary
        tintValueLabel.textColor = theme.inkTertiary

        resetButton.applyTheme()
        applyTextScale()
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
        choosePinnedFolderButton.setAccessibilityLabel(
            String(
                format: GotooL10n.text(
                    "home.pinnedFolder.chooseAccessibility",
                    defaultValue: "Choose pinned folder, current: %@"
                ),
                pinnedFolderValueLabel.stringValue
            )
        )

        noneBackgroundButton.isToggledOn = customization.background.mode == .none
        customImageButton.isToggledOn = customization.background.mode == .customImage
        for swatch in presetSwatchButtons {
            swatch.isSelectedPreset =
                customization.background.mode == .gradient
                && customization.background.preset == swatch.preset
        }

        let previousSlidersHidden = blurSlider.isHidden
        let showImageControls = customization.background.mode == .customImage && !customization.background.customImagePath.isEmpty
        imageStyleLabel.isHidden = !showImageControls
        imageStyleSegmented.isHidden = !showImageControls
        imageStyleSegmented.selectedIndex = customization.background.imageStyle == .mosaic ? 1 : 0
        blurTitleLabel.isHidden = !showImageControls
        blurValueLabel.isHidden = !showImageControls
        blurSlider.isHidden = !showImageControls
        tintTitleLabel.isHidden = !showImageControls
        tintValueLabel.isHidden = !showImageControls
        tintSlider.isHidden = !showImageControls

        matchSidebarSwitch.isOn = customization.background.matchSidebar
        colorfulSidebarIconsSwitch.isOn = customization.colorfulSidebarIcons

        let blurText = "\(Int(customization.background.blurRadius.rounded()))pt"
        blurSlider.doubleValue = customization.background.blurRadius
        blurValueLabel.stringValue = blurText
        blurSlider.setAccessibilityValueDescription(blurText)

        let tintText = "\(Int((customization.background.tintOpacity * 100).rounded()))%"
        tintSlider.doubleValue = customization.background.tintOpacity
        tintValueLabel.stringValue = tintText
        tintSlider.setAccessibilityValueDescription(tintText)

        if isViewLoaded, blurSlider.isHidden != previousSlidersHidden {
            rebuildKeyViewLoop(assignInitialFocus: false)
        }
    }

    @discardableResult
    internal func rebuildKeyViewLoop(assignInitialFocus: Bool = false) -> [NSView] {
        guard isViewLoaded else { return [] }
        let preferred: NSView = recentsSwitch
        let loop = GotooKeyViewLoop.rebuild(
            in: view.window,
            orderedRoots: [rootView],
            preferredInitialFirstResponder: preferred
        )
        if assignInitialFocus, let targetWindow = view.window {
            let focusTarget = targetWindow.initialFirstResponder ?? preferred
            targetWindow.makeFirstResponder(focusTarget)
        }
        return loop
    }

    private func resolvedPopoverWidth(for desiredWidth: CGFloat) -> CGFloat {
        let visibleFrame =
            screenVisibleFrameOverrideForTesting
            ?? hostWindowProvider?()?.screen?.visibleFrame
            ?? (isViewLoaded ? view.window?.screen?.visibleFrame : nil)
            ?? NSScreen.main?.visibleFrame
        guard let visibleFrame, visibleFrame.width > 0 else {
            return desiredWidth
        }
        let margin: CGFloat = 24
        let maxWidth = max(240, floor(visibleFrame.width - margin))
        return min(desiredWidth, maxWidth)
    }

    private func layoutControls() {
        let pad = DesignTokens.scaledDimension(14)
        let baseWidth = DesignTokens.scaledDimension(292)
        let iconW = DesignTokens.scaledDimension(16)
        let iconLeadingOffset = iconW + DesignTokens.scaledDimension(6)
        let labelGap = DesignTokens.scaledDimension(8)
        let switchW: CGFloat = 36
        let btnGap = DesignTokens.scaledDimension(8)
        let sliderGap = DesignTokens.scaledDimension(6)

        let headerW = ceil(headerLabel.intrinsicContentSize.width)
        let sectionW = max(
            ceil(widgetsSectionLabel.intrinsicContentSize.width),
            ceil(backgroundSectionLabel.intrinsicContentSize.width)
        )
        let maxRowLabelW =
            [recentsRowLabel, downloadsRowLabel, diskRowLabel, pinnedRowLabel, matchSidebarRowLabel, colorfulSidebarIconsRowLabel]
            .map { ceil($0.intrinsicContentSize.width) }
            .max() ?? 0
        let rowsRequiredInnerW = iconLeadingOffset + maxRowLabelW + labelGap + switchW

        let rawChooseW = max(
            DesignTokens.scaledDimension(78),
            ceil(choosePinnedFolderButton.intrinsicContentSize.width)
        )
        let pinnedMinLabelW = min(
            DesignTokens.scaledDimension(160),
            max(DesignTokens.scaledDimension(72), ceil(pinnedFolderValueLabel.intrinsicContentSize.width))
        )
        let pinnedRowRequiredInnerW = iconLeadingOffset + pinnedMinLabelW + labelGap + rawChooseW

        let noneBtnIntrinsicW = ceil(noneBackgroundButton.intrinsicContentSize.width)
        let customBtnIntrinsicW = ceil(customImageButton.intrinsicContentSize.width)
        let bgButtonsRequiredInnerW = noneBtnIntrinsicW + btnGap + customBtnIntrinsicW

        let sliderTitleW = max(
            DesignTokens.scaledDimension(44),
            ceil(imageStyleLabel.intrinsicContentSize.width),
            ceil(blurTitleLabel.intrinsicContentSize.width),
            ceil(tintTitleLabel.intrinsicContentSize.width)
        )
        let styleRowRequiredInnerW =
            sliderTitleW + sliderGap + ceil(imageStyleSegmented.intrinsicContentSize.width)
        let valueW = max(
            DesignTokens.scaledDimension(36),
            ceil(blurValueLabel.intrinsicContentSize.width),
            ceil(tintValueLabel.intrinsicContentSize.width)
        )
        let sliderRequiredInnerW = sliderTitleW + sliderGap + DesignTokens.scaledDimension(64) + sliderGap + valueW
        let resetIntrinsicW = max(
            DesignTokens.scaledDimension(120),
            ceil(resetButton.intrinsicContentSize.width)
        )

        let requiredInnerW = max(
            baseWidth - pad * 2,
            headerW,
            sectionW,
            rowsRequiredInnerW,
            pinnedRowRequiredInnerW,
            bgButtonsRequiredInnerW,
            styleRowRequiredInnerW,
            sliderRequiredInnerW,
            resetIntrinsicW
        )
        let width = resolvedPopoverWidth(for: ceil(requiredInnerW + pad * 2))
        let innerW = max(120, width - pad * 2)
        var y = DesignTokens.scaledDimension(12)

        let headerH = max(DesignTokens.scaledRowHeight(20), ceil(headerLabel.intrinsicContentSize.height))
        headerLabel.frame = NSRect(x: pad, y: y, width: innerW, height: headerH)
        y += headerH + DesignTokens.scaledDimension(6)

        let sectionH = max(
            DesignTokens.scaledRowHeight(15),
            ceil(widgetsSectionLabel.intrinsicContentSize.height),
            ceil(backgroundSectionLabel.intrinsicContentSize.height)
        )
        widgetsSectionLabel.frame = NSRect(x: pad, y: y, width: innerW, height: sectionH)
        y += sectionH + DesignTokens.scaledDimension(4)

        let maxRowLabelH =
            [recentsRowLabel, downloadsRowLabel, diskRowLabel, pinnedRowLabel, matchSidebarRowLabel, colorfulSidebarIconsRowLabel]
            .map { ceil($0.intrinsicContentSize.height) }
            .max() ?? 0
        let rowH = max(DesignTokens.scaledRowHeight(26), maxRowLabelH + 4, DesignTokens.minPointerTargetSize)
        let rowGap = DesignTokens.scaledDimension(2)
        let rows: [(GotooCenteredSymbolView, NSTextField, GotooToggleSwitch)] = [
            (recentsRowIcon, recentsRowLabel, recentsSwitch),
            (downloadsRowIcon, downloadsRowLabel, downloadsSwitch),
            (diskRowIcon, diskRowLabel, diskSwitch),
            (pinnedRowIcon, pinnedRowLabel, pinnedSwitch),
        ]
        for (icon, label, toggle) in rows {
            icon.frame = NSRect(x: pad, y: y, width: iconW, height: rowH)
            toggle.frame = NSRect(
                x: pad + innerW - switchW,
                y: y + floor((rowH - DesignTokens.minPointerTarget) / 2),
                width: switchW,
                height: DesignTokens.minPointerTarget
            )
            label.frame = NSRect(
                x: pad + iconLeadingOffset,
                y: y,
                width: max(0, toggle.frame.minX - (pad + iconLeadingOffset) - labelGap),
                height: rowH
            )
            y += rowH + rowGap
        }

        y += DesignTokens.scaledDimension(2)
        let buttonH = max(
            DesignTokens.minPointerTargetSize,
            DesignTokens.scaledRowHeight(DesignTokens.minPointerTargetSize),
            ceil(choosePinnedFolderButton.intrinsicContentSize.height),
            ceil(noneBackgroundButton.intrinsicContentSize.height),
            ceil(customImageButton.intrinsicContentSize.height),
            ceil(resetButton.intrinsicContentSize.height)
        )
        let chooseW = min(innerW, rawChooseW)
        let pinnedRowH = max(buttonH, ceil(pinnedFolderValueLabel.intrinsicContentSize.height) + 4)
        choosePinnedFolderButton.frame = NSRect(
            x: pad + innerW - chooseW,
            y: y + floor((pinnedRowH - buttonH) / 2),
            width: chooseW,
            height: buttonH
        )
        pinnedFolderValueLabel.frame = NSRect(
            x: pad + iconLeadingOffset,
            y: y,
            width: max(0, choosePinnedFolderButton.frame.minX - (pad + iconLeadingOffset) - labelGap),
            height: pinnedRowH
        )
        y += pinnedRowH + DesignTokens.scaledDimension(10)

        dividerView.frame = NSRect(x: pad, y: y, width: innerW, height: DesignTokens.strokeHairline)
        y += DesignTokens.scaledDimension(10)

        backgroundSectionLabel.frame = NSRect(x: pad, y: y, width: innerW, height: sectionH)
        y += sectionH + DesignTokens.scaledDimension(4)

        let halfBtnW = floor((innerW - btnGap) / 2)
        let noneBtnW: CGFloat
        if halfBtnW >= noneBtnIntrinsicW && (innerW - btnGap - halfBtnW) >= customBtnIntrinsicW {
            noneBtnW = halfBtnW
        } else if noneBtnIntrinsicW + customBtnIntrinsicW <= innerW - btnGap {
            let extra = (innerW - btnGap) - (noneBtnIntrinsicW + customBtnIntrinsicW)
            noneBtnW = floor(noneBtnIntrinsicW + extra / 2)
        } else {
            let total = max(1, noneBtnIntrinsicW + customBtnIntrinsicW)
            noneBtnW = floor((innerW - btnGap) * (noneBtnIntrinsicW / total))
        }
        noneBackgroundButton.frame = NSRect(x: pad, y: y, width: noneBtnW, height: buttonH)
        customImageButton.frame = NSRect(
            x: pad + noneBtnW + btnGap,
            y: y,
            width: max(0, innerW - noneBtnW - btnGap),
            height: buttonH
        )
        y += buttonH + DesignTokens.scaledDimension(10)

        let swatchCols = 3
        let swatchGap = DesignTokens.scaledDimension(8)
        let swatchW = floor((innerW - swatchGap * CGFloat(swatchCols - 1)) / CGFloat(swatchCols))
        let swatchH = DesignTokens.scaledDimension(34)
        for (idx, swatch) in presetSwatchButtons.enumerated() {
            let col = idx % swatchCols
            let row = idx / swatchCols
            let sx = pad + CGFloat(col) * (swatchW + swatchGap)
            let sy = y + CGFloat(row) * (swatchH + swatchGap)
            swatch.frame = NSRect(x: sx, y: sy, width: swatchW, height: swatchH)
        }
        let swatchRows = (presetSwatchButtons.count + swatchCols - 1) / swatchCols
        y += CGFloat(swatchRows) * swatchH + CGFloat(max(0, swatchRows - 1)) * swatchGap + DesignTokens.scaledDimension(10)

        let sidebarRows: [(GotooCenteredSymbolView, NSTextField, GotooToggleSwitch)] = [
            (matchSidebarRowIcon, matchSidebarRowLabel, matchSidebarSwitch),
            (colorfulSidebarIconsRowIcon, colorfulSidebarIconsRowLabel, colorfulSidebarIconsSwitch),
        ]
        for (icon, label, toggle) in sidebarRows {
            icon.frame = NSRect(x: pad, y: y, width: iconW, height: rowH)
            toggle.frame = NSRect(
                x: pad + innerW - switchW,
                y: y + floor((rowH - DesignTokens.minPointerTarget) / 2),
                width: switchW,
                height: DesignTokens.minPointerTarget
            )
            label.frame = NSRect(
                x: pad + iconLeadingOffset,
                y: y,
                width: max(0, toggle.frame.minX - (pad + iconLeadingOffset) - labelGap),
                height: rowH
            )
            y += rowH + rowGap
        }
        y += DesignTokens.scaledDimension(6)

        if !blurSlider.isHidden {
            let styleRowH = max(
                DesignTokens.minPointerTargetSize,
                DesignTokens.scaledRowHeight(DesignTokens.minPointerTargetSize),
                ceil(imageStyleSegmented.intrinsicContentSize.height),
                ceil(imageStyleLabel.intrinsicContentSize.height) + 2
            )
            let clampedTitleW = min(sliderTitleW, floor(innerW * 0.35))
            let segW = min(
                max(DesignTokens.scaledDimension(120), innerW - clampedTitleW - sliderGap),
                max(ceil(imageStyleSegmented.intrinsicContentSize.width), floor(innerW * 0.65))
            )
            imageStyleLabel.frame = NSRect(x: pad, y: y, width: clampedTitleW, height: styleRowH)
            imageStyleSegmented.frame = NSRect(
                x: pad + innerW - segW,
                y: y,
                width: segW,
                height: styleRowH
            )
            y += styleRowH + DesignTokens.scaledDimension(8)

            let sliderRowH = max(
                DesignTokens.scaledRowHeight(20),
                ceil(blurTitleLabel.intrinsicContentSize.height) + 2,
                ceil(blurValueLabel.intrinsicContentSize.height) + 2,
                ceil(tintTitleLabel.intrinsicContentSize.height) + 2,
                ceil(tintValueLabel.intrinsicContentSize.height) + 2
            )
            let clampedValueW = min(valueW, floor(innerW * 0.30))

            blurTitleLabel.frame = NSRect(x: pad, y: y, width: clampedTitleW, height: sliderRowH)
            blurValueLabel.frame = NSRect(x: pad + innerW - clampedValueW, y: y, width: clampedValueW, height: sliderRowH)
            blurSlider.frame = NSRect(
                x: blurTitleLabel.frame.maxX + sliderGap,
                y: y,
                width: max(40, blurValueLabel.frame.minX - blurTitleLabel.frame.maxX - sliderGap * 2),
                height: sliderRowH
            )
            y += sliderRowH + DesignTokens.scaledDimension(6)

            tintTitleLabel.frame = NSRect(x: pad, y: y, width: clampedTitleW, height: sliderRowH)
            tintValueLabel.frame = NSRect(x: pad + innerW - clampedValueW, y: y, width: clampedValueW, height: sliderRowH)
            tintSlider.frame = NSRect(
                x: tintTitleLabel.frame.maxX + sliderGap,
                y: y,
                width: max(40, tintValueLabel.frame.minX - tintTitleLabel.frame.maxX - sliderGap * 2),
                height: sliderRowH
            )
            y += sliderRowH + DesignTokens.scaledDimension(8)
        }

        footerDividerView.frame = NSRect(x: pad, y: y, width: innerW, height: DesignTokens.strokeHairline)
        y += DesignTokens.scaledDimension(8)

        let resetW = min(innerW, resetIntrinsicW)
        resetButton.frame = NSRect(x: pad, y: y, width: resetW, height: buttonH)
        y += buttonH + DesignTokens.scaledDimension(12)

        preferredContentSize = NSSize(width: width, height: y)
        rootView.frame = NSRect(origin: .zero, size: preferredContentSize)
        onPreferredSizeChanged?(preferredContentSize)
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
        applySelection: @escaping @MainActor (URL, inout HomeCustomizationSettings) -> Void,
        announcementMessage: @escaping @MainActor (URL) -> String
    ) {
        guard !isPresentingModalPicker else { return }
        isPresentingModalPicker = true
        let hostWindow = hostWindowProvider?() ?? view.window
        let fallback = ModalPickerFallbackState(
            customization: customization,
            onCustomizationChanged: onCustomizationChanged,
            onModalPickerStateChanged: onModalPickerStateChanged,
            announcementService: announcementService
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
            let message = announcementMessage(selectedURL)
            if let self {
                self.mutateCustomization { settings in
                    applySelection(selectedURL, &settings)
                }
                self.announcementService.announce(
                    message,
                    priority: .medium,
                    channel: .status,
                    element: hostWindow
                )
            } else {
                var updated = fallback.customization
                applySelection(selectedURL, &updated)
                fallback.onCustomizationChanged?(updated)
                fallback.announcementService.announce(
                    message,
                    priority: .medium,
                    channel: .status,
                    element: hostWindow
                )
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
        presentModalPicker(
            panel,
            applySelection: { selectedURL, settings in
                settings.pinnedFolderPath = selectedURL.standardizedFileURL.path
                settings.showPinnedFolder = true
            },
            announcementMessage: { selectedURL in
                let folderURL = selectedURL.standardizedFileURL
                let name = folderURL.lastPathComponent.isEmpty ? folderURL.path : folderURL.lastPathComponent
                return String(
                    format: GotooL10n.text(
                        "home.customize.announced.pinnedFolder",
                        defaultValue: "Pinned folder set to %@"
                    ),
                    name
                )
            }
        )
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
        presentModalPicker(
            panel,
            applySelection: { selectedURL, settings in
                settings.background.mode = .customImage
                settings.background.customImagePath = selectedURL.standardizedFileURL.path
            },
            announcementMessage: { selectedURL in
                let imageURL = selectedURL.standardizedFileURL
                let name = imageURL.lastPathComponent.isEmpty ? imageURL.path : imageURL.lastPathComponent
                return String(
                    format: GotooL10n.text(
                        "home.customize.announced.customImage",
                        defaultValue: "Custom background image set to %@"
                    ),
                    name
                )
            }
        )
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
        announcementService.announce(
            GotooL10n.text(
                "home.customize.announced.reset",
                defaultValue: "Home customization reset to defaults"
            ),
            priority: .medium,
            channel: .status,
            element: hostWindowProvider?() ?? view.window
        )
    }
}

/// Clickable gradient swatch button used inside `HomeCustomizePopoverController`.
@MainActor
internal final class HomeBackgroundPresetSwatchButton: GotooFocusableView {

    let preset: HomeBackgroundPreset
    var onSelect: ((HomeBackgroundPreset) -> Void)?
    internal var onAccessibilityNotificationPostedForTesting: ((NSAccessibility.Notification) -> Void)?
    var isSelectedPreset: Bool = false {
        didSet {
            if isSelectedPreset != oldValue {
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
                onAccessibilityNotificationPostedForTesting?(.valueChanged)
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

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        .toggle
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
