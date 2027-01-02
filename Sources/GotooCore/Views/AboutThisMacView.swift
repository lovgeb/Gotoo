import AppKit
import Foundation
import UniformTypeIdentifiers

/// Pure AppKit in-window About This Mac diagnostics view hosted inside `FileBrowserView`
/// for the virtual `gotoo-about-mac://overview` location.
///
/// Supports two persisted layouts via the header `GotooSegmentedPill`:
/// - **Mac Pass**: Shareable `@2x` CoreGraphics hardware pass with `Copy Picture`, `Save as PNG`,
///   and `Share` (`NSSharingServicePicker`) actions alongside a prioritized health Checkup card.
/// - **Classic**: Seven read-only diagnostic cards (Startup Disk with Free Up Space, Battery,
///   Memory & Swap, Chip & Thermal, Displays, Security, and Software).
@MainActor
public final class AboutThisMacView: NSView, TextScaleResponsive {

    public var onOpenSmartClean: (() -> Void)?
    public var onRefreshRequested: (() -> Void)?
    public var onCopiedText: ((String) -> Void)?
    public var onCopiedPicture: ((Data) -> Void)?
    public var onSavedPNG: ((URL) -> Void)?
    public var onSavePNGFailed: ((String) -> Void)?
    public var onLayoutModeChanged: ((AboutMacLayoutMode) -> Void)?
    public var onFocused: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var snapshot: SystemDiagnosticsSnapshot?
    public private(set) var isHidingNames: Bool = false
    public private(set) var layoutMode: AboutMacLayoutMode = AppState.shared.settings.aboutMacLayoutMode
    public private(set) var typographyTier: TypographyTier = .standard

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)

    private let headerCard = AboutMacCardView(frame: .zero)
    private let macPassContainerCard = AboutMacCardView(frame: .zero)
    private let checkupCard = AboutMacCardView(frame: .zero)
    private let diskCard = AboutMacCardView(frame: .zero)
    private let batteryCard = AboutMacCardView(frame: .zero)
    private let memoryCard = AboutMacCardView(frame: .zero)
    private let chipCard = AboutMacCardView(frame: .zero)
    private let displaysCard = AboutMacCardView(frame: .zero)
    private let securityCard = AboutMacCardView(frame: .zero)
    private let softwareCard = AboutMacCardView(frame: .zero)

    // Header subviews
    private let headerIcon = GotooCenteredSymbolView(symbol: "desktopcomputer", pointSize: 18, weight: .medium)
    private let headerTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(16))
    private let headerIdentityLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11.5))
    private let layoutModePill = GotooSegmentedPill(frame: .zero)
    private let hideNamesButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.action.hideNames", defaultValue: "Hide Names"),
        symbol: "eye.slash",
        style: .neutral,
        tooltip: GotooL10n.text("aboutMac.action.hideNames.tooltip", defaultValue: "Replace user and Mac names with you@this-mac"),
        isToggleable: true
    )
    private let copyAsTextButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.action.copyText", defaultValue: "Copy as Text"),
        symbol: "doc.on.doc",
        style: .neutral,
        tooltip: GotooL10n.text("aboutMac.action.copyText.tooltip", defaultValue: "Copy a plain-text hardware summary to the clipboard")
    )
    private let refreshButton = GotooPillButton(
        title: "",
        symbol: "arrow.clockwise",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("aboutMac.action.refresh.tooltip", defaultValue: "Refresh Diagnostics")
    )

    // Mac Pass & Checkup subviews
    private let macPassCanvasView = AboutMacPassCanvasView(frame: .zero)
    private let copyPictureButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.action.copyPicture", defaultValue: "Copy Picture"),
        symbol: "photo.on.rectangle",
        style: .accent,
        tooltip: GotooL10n.text("aboutMac.action.copyPicture.tooltip", defaultValue: "Copy a Retina @2x Mac Pass PNG image to the clipboard")
    )
    private let savePNGButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.action.savePNG", defaultValue: "Save as PNG"),
        symbol: "square.and.arrow.down",
        style: .neutral,
        tooltip: GotooL10n.text("aboutMac.action.savePNG.tooltip", defaultValue: "Save the Retina @2x Mac Pass card as a PNG file")
    )
    private let shareButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.action.share", defaultValue: "Share"),
        symbol: "square.and.arrow.up",
        style: .neutral,
        tooltip: GotooL10n.text("aboutMac.action.share.tooltip", defaultValue: "Share the Mac Pass PNG via AirDrop, Messages, or Mail")
    )

    private let checkupHeader = AboutMacSectionHeaderView(
        symbol: "stethoscope",
        title: GotooL10n.text("aboutMac.section.checkup", defaultValue: "Checkup")
    )
    private let checkupBadgeView = AboutMacCheckupBadgeView(frame: .zero)
    private var checkupRows: [AboutMacCheckupRowView] = []
    private var activeShareDelegate: MacPassShareCleanupDelegate?

    // Startup Disk card subviews
    private let diskIcon = GotooCenteredSymbolView(symbol: "internaldrive", pointSize: 13, weight: .medium)
    private let diskTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(13))
    private let freeUpSpaceButton = GotooPillButton(
        title: GotooL10n.text("aboutMac.disk.freeUpSpace", defaultValue: "Free Up Space"),
        symbol: "sparkles.rectangle.stack",
        style: .accent,
        tooltip: GotooL10n.text("aboutMac.disk.freeUpSpace.tooltip", defaultValue: "Open Smart Clean to reclaim startup disk space")
    )
    private let diskBarTrack = BackgroundView(frame: .zero)
    private let diskBarFill = BackgroundView(frame: .zero)
    private var diskRows: [AboutMacKeyValueRowView] = []

    // Generic section card headers + key-value rows
    private let batteryHeader = AboutMacSectionHeaderView(
        symbol: "battery.100",
        title: GotooL10n.text("aboutMac.section.battery", defaultValue: "Battery")
    )
    private var batteryRows: [AboutMacKeyValueRowView] = []

    private let memoryHeader = AboutMacSectionHeaderView(
        symbol: "memorychip",
        title: GotooL10n.text("aboutMac.section.memory", defaultValue: "Memory & Swap")
    )
    private var memoryRows: [AboutMacKeyValueRowView] = []

    private let chipHeader = AboutMacSectionHeaderView(
        symbol: "cpu",
        title: GotooL10n.text("aboutMac.section.chipThermal", defaultValue: "Chip & Thermal")
    )
    private var chipRows: [AboutMacKeyValueRowView] = []

    private let displaysHeader = AboutMacSectionHeaderView(
        symbol: "display",
        title: GotooL10n.text("aboutMac.section.displays", defaultValue: "Displays")
    )
    private var displayRows: [AboutMacKeyValueRowView] = []

    private let securityHeader = AboutMacSectionHeaderView(
        symbol: "lock.shield",
        title: GotooL10n.text("aboutMac.section.security", defaultValue: "Security")
    )
    private var securityRows: [AboutMacKeyValueRowView] = []

    private let softwareHeader = AboutMacSectionHeaderView(
        symbol: "shippingbox",
        title: GotooL10n.text("aboutMac.section.software", defaultValue: "Software")
    )
    private var softwareRows: [AboutMacKeyValueRowView] = []

    private var currentTheme: ResolvedTheme = AppState.shared.resolvedTheme

    // MARK: - Testing Accessors

    internal var headerCardForTesting: NSView { headerCard }
    internal var macPassContainerCardForTesting: NSView { macPassContainerCard }
    internal var macPassCanvasViewForTesting: NSView { macPassCanvasView }
    internal var checkupCardForTesting: NSView { checkupCard }
    internal var checkupBadgeViewForTesting: NSView { checkupBadgeView }
    internal var checkupBadgeChipColorsForTesting: SemanticChipColors {
        checkupBadgeView.resolvedChipColorsForTesting
    }
    internal var checkupRowAccessibilityInfoForTesting:
        [(
            severity: SystemCheckupSeverity,
            iconView: NSView,
            iconTintColor: NSColor,
            detailLabel: NSTextField,
            effectiveSurface: NSColor
        )]
    {
        checkupRows.map { row in
            (
                severity: row.item.severity,
                iconView: row.severityIconForTesting,
                iconTintColor: row.severityIconForTesting.tintColor,
                detailLabel: row.detailLabelForTesting,
                effectiveSurface: row.effectiveSurfaceForTesting
            )
        }
    }
    internal var checkupFreeUpSpaceButtonForTesting: GotooPillButton? {
        checkupRows.compactMap(\.actionButtonForTesting).first
    }
    internal var sectionCardsForTesting: [NSView] {
        [diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard]
    }
    internal var scrollViewForTesting: GotooScrollView { scrollView }
    internal var headerTitleLabelForTesting: NSTextField { headerTitleLabel }
    internal var headerIdentityLabelForTesting: NSTextField { headerIdentityLabel }
    internal var layoutModePillForTesting: GotooSegmentedPill { layoutModePill }
    internal var hideNamesButtonForTesting: GotooPillButton { hideNamesButton }
    internal var copyAsTextButtonForTesting: GotooPillButton { copyAsTextButton }
    internal var copyPictureButtonForTesting: GotooPillButton { copyPictureButton }
    internal var savePNGButtonForTesting: GotooPillButton { savePNGButton }
    internal var shareButtonForTesting: GotooPillButton { shareButton }
    internal var refreshButtonForTesting: GotooPillButton { refreshButton }
    internal var freeUpSpaceButtonForTesting: GotooPillButton { freeUpSpaceButton }
    internal var identityTextForTesting: String { headerIdentityLabel.stringValue }
    internal var diskBarTrackForTesting: BackgroundView { diskBarTrack }
    internal var diskBarFillForTesting: BackgroundView { diskBarFill }
    internal var keyValueRowFieldsForTesting: [(key: NSTextField, value: NSTextField)] {
        let allRows = diskRows + batteryRows + memoryRows + chipRows + displayRows + securityRows + softwareRows
        return allRows.map { ($0.keyLabelForTesting, $0.valueLabelForTesting) }
    }
    internal var savePanelHandlerForTesting: ((Data, String) -> URL?)?
    internal var sharePickerPresenterForTesting: ((NSSharingServicePicker, NSRect, NSView, URL) -> Void)?

    internal func toggleHideNamesForTesting() {
        handleHideNamesClicked()
    }

    internal func triggerCopyAsTextForTesting() -> String {
        handleCopyAsTextClicked()
        return snapshot?.formattedPlainText(hideNames: isHidingNames) ?? ""
    }

    internal func triggerCopyPictureForTesting() -> Data? {
        handleCopyPictureClicked()
        return NSPasteboard.general.data(forType: .png)
    }

    internal func triggerSavePNGForTesting() {
        handleSavePNGClicked()
    }

    internal func triggerShareForTesting() {
        handleShareClicked()
    }

    internal func simulateSharePickerDismissedForTesting() {
        activeShareDelegate?.cleanupTemporaryFile()
        activeShareDelegate = nil
    }

    internal func triggerFreeUpSpaceForTesting() {
        handleFreeUpSpaceClicked()
    }

    internal func applyCheckupThemeForTesting(_ theme: ResolvedTheme) {
        currentTheme = theme
        checkupBadgeView.configure(items: snapshot?.checkupItems() ?? [], theme: theme)
        for row in checkupRows {
            row.applyTheme(theme, typographyTier: typographyTier)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        addSubview(scrollView)

        let allCards = [
            headerCard, macPassContainerCard, checkupCard,
            diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard,
        ]
        for card in allCards {
            card.cornerRadius = DesignTokens.radiusCard
            documentView.addSubview(card)
        }

        headerCard.configureAccessibility(title: GotooL10n.text("aboutMac.title", defaultValue: "About This Mac"))
        macPassContainerCard.configureAccessibility(title: GotooL10n.text("aboutMac.layout.macPass", defaultValue: "Mac Pass"))
        checkupCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.checkup", defaultValue: "Checkup"))
        diskCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.startupDisk", defaultValue: "Startup Disk"))
        batteryCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.battery", defaultValue: "Battery"))
        memoryCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.memory", defaultValue: "Memory & Swap"))
        chipCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.chipThermal", defaultValue: "Chip & Thermal"))
        displaysCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.displays", defaultValue: "Displays"))
        securityCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.security", defaultValue: "Security"))
        softwareCard.configureAccessibility(title: GotooL10n.text("aboutMac.section.software", defaultValue: "Software"))

        // Header setup
        headerTitleLabel.stringValue = GotooL10n.text("aboutMac.title", defaultValue: "About This Mac")
        headerIdentityLabel.lineBreakMode = .byTruncatingTail
        layoutModePill.configure(
            items: AboutMacLayoutMode.allCases.map {
                GotooSegmentedPill.Item(title: $0.localizedTitle, symbol: $0.symbolName, tooltip: $0.tooltip)
            })
        layoutModePill.setAccessibilityLabel(
            GotooL10n.text("aboutMac.layout.switcherA11y", defaultValue: "About This Mac layout mode")
        )
        layoutModePill.selectedIndex = AboutMacLayoutMode.allCases.firstIndex(of: layoutMode) ?? 0
        layoutModePill.onSelect = { [weak self] idx in
            guard let self, let mode = AboutMacLayoutMode.allCases[safe: idx] else { return }
            self.onFocused?()
            self.setLayoutMode(mode, notify: true)
        }
        hideNamesButton.target = self
        hideNamesButton.action = #selector(handleHideNamesClicked)
        copyAsTextButton.target = self
        copyAsTextButton.action = #selector(handleCopyAsTextClicked)
        refreshButton.target = self
        refreshButton.action = #selector(handleRefreshClicked)

        for v: NSView in [headerIcon, headerTitleLabel, headerIdentityLabel, layoutModePill, hideNamesButton, copyAsTextButton, refreshButton] {
            headerCard.addSubview(v)
        }

        // Mac Pass card setup
        copyPictureButton.target = self
        copyPictureButton.action = #selector(handleCopyPictureClicked)
        savePNGButton.target = self
        savePNGButton.action = #selector(handleSavePNGClicked)
        shareButton.target = self
        shareButton.action = #selector(handleShareClicked)
        for v: NSView in [macPassCanvasView, copyPictureButton, savePNGButton, shareButton] {
            macPassContainerCard.addSubview(v)
        }

        // Checkup card setup
        checkupCard.addSubview(checkupHeader)
        checkupCard.addSubview(checkupBadgeView)

        // Disk card setup
        diskTitleLabel.stringValue = GotooL10n.text("aboutMac.section.startupDisk", defaultValue: "Startup Disk")
        freeUpSpaceButton.target = self
        freeUpSpaceButton.action = #selector(handleFreeUpSpaceClicked)
        diskBarTrack.cornerRadius = 3.5
        diskBarFill.cornerRadius = 3.0
        diskBarTrack.addSubview(diskBarFill)
        for v: NSView in [diskIcon, diskTitleLabel, freeUpSpaceButton, diskBarTrack] {
            diskCard.addSubview(v)
        }

        batteryCard.addSubview(batteryHeader)
        memoryCard.addSubview(memoryHeader)
        chipCard.addSubview(chipHeader)
        displaysCard.addSubview(displaysHeader)
        securityCard.addSubview(securityHeader)
        softwareCard.addSubview(softwareHeader)

        applyTheme()
        applyLayoutModeVisibility()
        renderPlaceholderState()
    }

    public override var acceptsFirstResponder: Bool {
        !isHiddenOrHasHiddenAncestor
    }

    public override var canBecomeKeyView: Bool {
        !isHiddenOrHasHiddenAncestor && alphaValue > 0.01
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocused?()
            needsDisplay = true
        }
        return accepted
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuildKeyViewLoopIfVisible()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        rebuildKeyViewLoopIfVisible()
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let lineStep = DesignTokens.scaledRowHeight(44)
        let pageStep = max(60, scrollView.contentView.bounds.height - 40)

        if mods.isEmpty && event.keyCode == 126 {
            scrollVertically(by: -lineStep)
            return
        }
        if mods.isEmpty && event.keyCode == 125 {
            scrollVertically(by: lineStep)
            return
        }
        if (mods.isEmpty && event.keyCode == 116) || (mods == [.shift] && event.keyCode == 49) {
            scrollVertically(by: -pageStep)
            return
        }
        if (mods.isEmpty && event.keyCode == 121) || (mods.isEmpty && event.keyCode == 49) {
            scrollVertically(by: pageStep)
            return
        }
        if mods.isEmpty && event.keyCode == 115 {
            scrollToVerticalOffset(0)
            return
        }
        if mods.isEmpty && event.keyCode == 119 {
            let maxY = max(0, documentView.bounds.height - scrollView.contentView.bounds.height)
            scrollToVerticalOffset(maxY)
            return
        }
        super.keyDown(with: event)
    }

    private func scrollVertically(by deltaY: CGFloat) {
        let clipView = scrollView.contentView
        scrollToVerticalOffset(clipView.bounds.origin.y + deltaY)
    }

    private func scrollToVerticalOffset(_ y: CGFloat) {
        let clipView = scrollView.contentView
        let maxY = max(0, documentView.bounds.height - clipView.bounds.height)
        let targetY = min(maxY, max(0, y))
        clipView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func rebuildKeyViewLoopIfVisible() {
        guard let window, !isHiddenOrHasHiddenAncestor else { return }
        if let mainWC = window.windowController as? MainWindowController {
            mainWC.rebuildKeyViewLoop()
        } else {
            GotooKeyViewLoop.rebuild(
                in: window,
                orderedRoots: [self],
                preferredInitialFirstResponder: self
            )
        }
    }

    private func announceIfVisible(_ message: String) {
        guard let window, !isHiddenOrHasHiddenAncestor else { return }
        announcementService.announce(
            message,
            priority: .medium,
            channel: .status,
            element: window
        )
    }

    public func applyTextScale() {
        applyTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTheme()
        needsLayout = true
    }

    public func applySnapshot(_ newSnapshot: SystemDiagnosticsSnapshot) {
        snapshot = newSnapshot
        rebuildSections()
        applyTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
        rebuildKeyViewLoopIfVisible()

        let title = GotooL10n.text("aboutMac.title", defaultValue: "About This Mac")
        let availText = ByteCountFormatter.string(fromByteCount: newSnapshot.disk.availableBytes, countStyle: .file)
        let freeText = String(
            format: GotooL10n.text("sidebar.mac.freeShort", defaultValue: "%@ free"),
            availText
        )
        announceIfVisible("\(title): \(newSnapshot.chipThermal.chipName), \(freeText)")
    }

    public func updateSoftware(_ updatedSoftware: SoftwareSnapshot) {
        guard let current = snapshot else { return }
        snapshot = current.withSoftware(updatedSoftware)
        rebuildSoftwareRows()
        applyTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
        rebuildKeyViewLoopIfVisible()

        guard !updatedSoftware.isLoadingPackages, let report = updatedSoftware.packageReport else {
            return
        }
        let softwareTitle = GotooL10n.text("aboutMac.section.software", defaultValue: "Software")
        let available = report.managers.filter(\.available)
        if available.isEmpty {
            let cliLabel = GotooL10n.text("aboutMac.software.cliPackages", defaultValue: "CLI Packages")
            let noneText = GotooL10n.text("aboutMac.software.noneDetected", defaultValue: "None detected")
            announceIfVisible("\(softwareTitle): \(cliLabel) \(noneText)")
        } else {
            let totalLabel = GotooL10n.text("aboutMac.software.cliPackagesTotal", defaultValue: "CLI Packages Total")
            announceIfVisible("\(softwareTitle): \(totalLabel) \(report.totalPackageCount)")
        }
    }

    public func setLayoutMode(_ mode: AboutMacLayoutMode, notify: Bool = false) {
        let targetIdx = AboutMacLayoutMode.allCases.firstIndex(of: mode) ?? 0
        if layoutModePill.selectedIndex != targetIdx {
            layoutModePill.selectedIndex = targetIdx
        }
        let changed = layoutMode != mode
        layoutMode = mode
        applyLayoutModeVisibility()
        needsLayout = true
        layoutSubtreeIfNeeded()
        rebuildKeyViewLoopIfVisible()
        if changed, notify {
            onLayoutModeChanged?(mode)
        }
    }

    private func applyLayoutModeVisibility() {
        let showMacPass = (layoutMode == .macPass)
        macPassContainerCard.isHidden = !showMacPass
        checkupCard.isHidden = !showMacPass
        let classicCards: [NSView] = [diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard]
        for card in classicCards {
            card.isHidden = showMacPass
        }
    }

    public func setHideNames(_ hide: Bool) {
        guard isHidingNames != hide else { return }
        isHidingNames = hide
        hideNamesButton.isToggledOn = hide
        updateIdentityPresentation()
        macPassCanvasView.update(snapshot: snapshot, hideNames: isHidingNames, theme: currentTheme)
        needsLayout = true
    }

    @objc private func handleHideNamesClicked() {
        onFocused?()
        setHideNames(!isHidingNames)
    }

    @objc private func handleCopyAsTextClicked() {
        onFocused?()
        guard let snapshot else { return }
        let text = snapshot.formattedPlainText(hideNames: isHidingNames)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        onCopiedText?(text)
    }

    @objc private func handleCopyPictureClicked() {
        onFocused?()
        guard let snapshot,
            let rendered = MacPassCardRenderer.render(
                snapshot: snapshot,
                hideNames: isHidingNames,
                theme: currentTheme
            )
        else { return }
        let item = NSPasteboardItem()
        item.setData(rendered.pngData, forType: .png)
        if let tiff = rendered.image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
        onCopiedPicture?(rendered.pngData)
    }

    @objc private func handleSavePNGClicked() {
        onFocused?()
        guard let snapshot,
            let pngData = MacPassCardRenderer.renderPNGData(
                snapshot: snapshot,
                hideNames: isHidingNames,
                theme: currentTheme
            )
        else { return }
        let suggestedName = MacPassCardRenderer.suggestedFilename(for: snapshot, hideNames: isHidingNames)

        if let hook = savePanelHandlerForTesting {
            if let url = hook(pngData, suggestedName) {
                writePNGData(pngData, to: url)
            }
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = suggestedName
        panel.title = GotooL10n.text("aboutMac.action.savePNG", defaultValue: "Save as PNG")

        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else {
                return
            }
            self?.writePNGData(pngData, to: url)
        }
    }

    private func writePNGData(_ pngData: Data, to url: URL) {
        do {
            try pngData.write(to: url, options: .atomic)
            onSavedPNG?(url)
        } catch {
            onSavePNGFailed?(error.localizedDescription)
        }
    }

    @objc private func handleShareClicked() {
        onFocused?()
        guard let snapshot,
            let pngData = MacPassCardRenderer.renderPNGData(
                snapshot: snapshot,
                hideNames: isHidingNames,
                theme: currentTheme
            )
        else { return }

        activeShareDelegate?.cleanupTemporaryFile()
        activeShareDelegate = nil

        let tempFileName = "gotoo-mac-pass-\(UUID().uuidString).png"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(tempFileName)
        do {
            try pngData.write(to: tempURL, options: .atomic)
        } catch {
            onSavePNGFailed?(error.localizedDescription)
            return
        }

        let cleanupDelegate = MacPassShareCleanupDelegate(temporaryFileURL: tempURL) { [weak self] in
            self?.activeShareDelegate = nil
        }
        activeShareDelegate = cleanupDelegate

        let picker = NSSharingServicePicker(items: [tempURL])
        picker.delegate = cleanupDelegate

        if let presenter = sharePickerPresenterForTesting {
            presenter(picker, shareButton.bounds, shareButton, tempURL)
            return
        }
        picker.show(relativeTo: shareButton.bounds, of: shareButton, preferredEdge: .maxY)
    }

    @objc private func handleRefreshClicked() {
        onFocused?()
        onRefreshRequested?()
    }

    @objc private func handleFreeUpSpaceClicked() {
        onFocused?()
        onOpenSmartClean?()
    }

    private func renderPlaceholderState() {
        let loading = GotooL10n.text("aboutMac.loading", defaultValue: "Loading diagnostics…")
        headerIdentityLabel.stringValue = loading
        macPassCanvasView.update(snapshot: nil, hideNames: isHidingNames, theme: currentTheme)
        rebuildCheckupRows(items: [])
        replaceRows(&diskRows, in: diskCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&batteryRows, in: batteryCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&memoryRows, in: memoryCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&chipRows, in: chipCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&displayRows, in: displaysCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&securityRows, in: securityCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
        replaceRows(&softwareRows, in: softwareCard, specs: [(GotooL10n.text("aboutMac.status", defaultValue: "Status"), loading, .neutral)])
    }

    private func updateIdentityPresentation() {
        guard let snapshot else { return }
        let identity = snapshot.displayIdentity(hideNames: isHidingNames)
        headerIcon.symbolName = snapshot.battery.hasBattery ? "laptopcomputer" : "desktopcomputer"
        headerIdentityLabel.stringValue = "\(identity) · \(snapshot.chipThermal.chipName)"
    }

    private func rebuildSections() {
        guard let snapshot else {
            renderPlaceholderState()
            return
        }
        updateIdentityPresentation()

        // 1. Startup Disk
        let disk = snapshot.disk
        let usedText = ByteCountFormatter.string(fromByteCount: disk.usedBytes, countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: disk.totalBytes, countStyle: .file)
        let availText = ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)
        let percent = Int((disk.usageFraction * 100).rounded())
        let diskTone: RowValueTone = disk.isWarningThreshold ? .warning : .primary
        replaceRows(
            &diskRows,
            in: diskCard,
            specs: [
                (GotooL10n.text("aboutMac.disk.volume", defaultValue: "Volume"), disk.volumeName, .primary),
                (GotooL10n.text("aboutMac.disk.used", defaultValue: "Used"), "\(usedText) / \(totalText) (\(percent)%)", diskTone),
                (GotooL10n.text("aboutMac.disk.available", defaultValue: "Available"), availText, diskTone),
            ]
        )

        // 2. Battery
        let battery = snapshot.battery
        if battery.hasBattery {
            let chargeText = battery.chargePercent.map { "\($0)%" } ?? GotooL10n.text("aboutMac.security.unavailable", defaultValue: "Unavailable")
            let stateText: String
            if battery.isCharging {
                stateText = GotooL10n.text("aboutMac.battery.charging", defaultValue: "Charging")
            } else if battery.isPluggedIn {
                stateText = GotooL10n.text("aboutMac.battery.pluggedIn", defaultValue: "Plugged In")
            } else {
                stateText = GotooL10n.text("aboutMac.battery.onBattery", defaultValue: "On Battery")
            }
            var specs: [(String, String, RowValueTone)] = [
                (GotooL10n.text("aboutMac.battery.charge", defaultValue: "Charge"), chargeText, .primary),
                (GotooL10n.text("aboutMac.battery.powerSource", defaultValue: "Power State"), stateText, .primary),
            ]
            if let condition = battery.conditionDescription, !condition.isEmpty {
                specs.append((GotooL10n.text("aboutMac.battery.condition", defaultValue: "Condition"), condition, .primary))
            }
            if let mins = battery.timeRemainingMinutes, mins > 0 {
                let hrs = mins / 60
                let rem = mins % 60
                let timeStr = hrs > 0 ? "\(hrs)h \(rem)m" : "\(rem)m"
                specs.append((GotooL10n.text("aboutMac.battery.timeRemaining", defaultValue: "Time Remaining"), timeStr, .neutral))
            }
            replaceRows(&batteryRows, in: batteryCard, specs: specs)
        } else {
            replaceRows(
                &batteryRows,
                in: batteryCard,
                specs: [
                    (
                        GotooL10n.text("aboutMac.battery.powerSource", defaultValue: "Power State"),
                        GotooL10n.text("aboutMac.battery.desktopAC", defaultValue: "AC Power (No Internal Battery)"),
                        .neutral
                    )
                ]
            )
        }

        // 3. Memory & Swap
        let mem = snapshot.memory
        let physText = ByteCountFormatter.string(fromByteCount: mem.physicalBytes, countStyle: .memory)
        let memUsedText = ByteCountFormatter.string(fromByteCount: mem.usedBytes, countStyle: .memory)
        let wiredText = ByteCountFormatter.string(fromByteCount: mem.wiredBytes, countStyle: .memory)
        let compText = ByteCountFormatter.string(fromByteCount: mem.compressedBytes, countStyle: .memory)
        let swapUsedText = ByteCountFormatter.string(fromByteCount: mem.swapUsedBytes, countStyle: .memory)
        let swapTotalText = ByteCountFormatter.string(fromByteCount: mem.swapTotalBytes, countStyle: .memory)
        let pressureTone: RowValueTone =
            switch mem.pressureLevel {
            case .normal: .success
            case .warning: .warning
            case .critical: .danger
            }
        replaceRows(
            &memoryRows,
            in: memoryCard,
            specs: [
                (GotooL10n.text("aboutMac.memory.physical", defaultValue: "Physical RAM"), physText, .primary),
                (GotooL10n.text("aboutMac.memory.used", defaultValue: "Memory Used"), "\(memUsedText) / \(physText)", .primary),
                (GotooL10n.text("aboutMac.memory.wiredCompressed", defaultValue: "Wired / Compressed"), "\(wiredText) · \(compText)", .neutral),
                (GotooL10n.text("aboutMac.memory.pressure", defaultValue: "Memory Pressure"), mem.pressureLevel.localizedTitle, pressureTone),
                (GotooL10n.text("aboutMac.memory.swap", defaultValue: "Swap Used"), "\(swapUsedText) / \(swapTotalText)", .neutral),
            ]
        )

        // 4. Chip & Thermal
        let chip = snapshot.chipThermal
        let coresText: String
        if let perf = chip.performanceCores, let eff = chip.efficiencyCores {
            coresText = String(
                format: GotooL10n.text("aboutMac.chip.coresSplit", defaultValue: "%d (%d performance, %d efficiency)"),
                chip.totalCores,
                perf,
                eff
            )
        } else {
            coresText = "\(chip.totalCores)"
        }
        let thermalTone: RowValueTone =
            switch chip.thermalState {
            case .nominal: .success
            case .fair: .primary
            case .serious: .warning
            case .critical: .danger
            }
        replaceRows(
            &chipRows,
            in: chipCard,
            specs: [
                (GotooL10n.text("aboutMac.chip.processor", defaultValue: "Chip"), chip.chipName, .primary),
                (GotooL10n.text("aboutMac.chip.model", defaultValue: "Model Identifier"), chip.modelIdentifier, .neutral),
                (GotooL10n.text("aboutMac.chip.cores", defaultValue: "CPU Cores"), coresText, .primary),
                (GotooL10n.text("aboutMac.chip.thermal", defaultValue: "Thermal State"), chip.thermalState.localizedTitle, thermalTone),
            ]
        )

        // 5. Displays
        if snapshot.displays.isEmpty {
            replaceRows(
                &displayRows,
                in: displaysCard,
                specs: [
                    (
                        GotooL10n.text("aboutMac.section.displays", defaultValue: "Displays"),
                        GotooL10n.text("aboutMac.displays.none", defaultValue: "None detected"),
                        .neutral
                    )
                ]
            )
        } else {
            let specs: [(String, String, RowValueTone)] = snapshot.displays.map { display in
                let label =
                    display.isMain
                    ? "\(display.name) (\(GotooL10n.text("aboutMac.displays.main", defaultValue: "Main")))"
                    : display.name
                let scale = display.backingScaleFactor > 1.0 ? " @\(Int(display.backingScaleFactor.rounded()))x" : ""
                let refresh = display.refreshRateHz.map { " · \($0)Hz" } ?? ""
                return (label, "\(display.pixelWidth) × \(display.pixelHeight)\(scale)\(refresh)", .primary)
            }
            replaceRows(&displayRows, in: displaysCard, specs: specs)
        }

        // 6. Security (strictly read-only)
        let sec = snapshot.security
        replaceRows(
            &securityRows,
            in: securityCard,
            specs: [
                (GotooL10n.text("aboutMac.security.fileVault", defaultValue: "FileVault"), sec.fileVault.localizedTitle, tone(for: sec.fileVault)),
                (GotooL10n.text("aboutMac.security.firewall", defaultValue: "Firewall"), sec.firewall.localizedTitle, tone(for: sec.firewall)),
                (GotooL10n.text("aboutMac.security.sip", defaultValue: "System Integrity Protection"), sec.sip.localizedTitle, tone(for: sec.sip)),
                (GotooL10n.text("aboutMac.security.gatekeeper", defaultValue: "Gatekeeper"), sec.gatekeeper.localizedTitle, tone(for: sec.gatekeeper)),
            ]
        )

        // 7. Software
        rebuildSoftwareRows()

        // 8. Mac Pass & Prioritized Checkup
        macPassCanvasView.update(snapshot: snapshot, hideNames: isHidingNames, theme: currentTheme)
        rebuildCheckupRows(items: snapshot.checkupItems())
    }

    private func rebuildCheckupRows(items: [SystemCheckupItem]) {
        for existing in checkupRows {
            existing.removeFromSuperview()
        }
        checkupRows = items.map { item in
            let row = AboutMacCheckupRowView(item: item)
            if item.action == .freeUpSpace {
                row.onAction = { [weak self] in
                    self?.handleFreeUpSpaceClicked()
                }
            }
            row.applyTheme(currentTheme, typographyTier: typographyTier)
            checkupCard.addSubview(row)
            return row
        }
        checkupBadgeView.configure(items: items, theme: currentTheme)
    }

    private func rebuildSoftwareRows() {
        guard let snapshot else { return }
        let sw = snapshot.software
        var specs: [(String, String, RowValueTone)] = [
            (GotooL10n.text("aboutMac.software.macOS", defaultValue: "macOS"), sw.osVersionString, .primary)
        ]
        if !sw.kernelVersion.isEmpty {
            specs.append((GotooL10n.text("aboutMac.software.kernel", defaultValue: "Kernel"), "Darwin \(sw.kernelVersion)", .neutral))
        }
        if let report = sw.packageReport {
            let available = report.managers.filter(\.available)
            if available.isEmpty {
                specs.append(
                    (
                        GotooL10n.text("aboutMac.software.cliPackages", defaultValue: "CLI Packages"),
                        GotooL10n.text("aboutMac.software.noneDetected", defaultValue: "None detected"),
                        .neutral
                    ))
            } else {
                specs.append(
                    (
                        GotooL10n.text("aboutMac.software.cliPackagesTotal", defaultValue: "CLI Packages Total"),
                        "\(report.totalPackageCount)",
                        .primary
                    ))
                for mgr in available {
                    specs.append((mgr.manager.displayName, "\(mgr.packageCount)", .neutral))
                }
            }
        } else if sw.isLoadingPackages {
            specs.append(
                (
                    GotooL10n.text("aboutMac.software.cliPackages", defaultValue: "CLI Packages"),
                    GotooL10n.text("aboutMac.software.scanningPackages", defaultValue: "Scanning…"),
                    .neutral
                ))
        } else {
            specs.append(
                (
                    GotooL10n.text("aboutMac.software.cliPackages", defaultValue: "CLI Packages"),
                    GotooL10n.text("aboutMac.security.unavailable", defaultValue: "Unavailable"),
                    .neutral
                ))
        }
        replaceRows(&softwareRows, in: softwareCard, specs: specs)
    }

    private func tone(for state: SecurityCheckState) -> RowValueTone {
        switch state {
        case .enabled: return .success
        case .disabled: return .warning
        case .unavailable: return .neutral
        }
    }

    private func replaceRows(
        _ storage: inout [AboutMacKeyValueRowView],
        in card: NSView,
        specs: [(String, String, RowValueTone)]
    ) {
        for existing in storage {
            existing.removeFromSuperview()
        }
        storage = specs.map { label, value, tone in
            let row = AboutMacKeyValueRowView(label: label, value: value, tone: tone)
            row.applyTheme(currentTheme, typographyTier: typographyTier)
            card.addSubview(row)
            return row
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        currentTheme = theme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        scrollView.applyThemeToScrollers()

        let allCards = [
            headerCard, macPassContainerCard, checkupCard,
            diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard,
        ]
        for card in allCards {
            card.applyTheme(theme)
        }

        let scale = DesignTokens.typography(for: typographyTier)
        headerIcon.pointSize = DesignTokens.scaledDimension(18)
        headerIcon.tintColor = theme.accent
        headerTitleLabel.font = scale.heroTitleFont
        headerTitleLabel.textColor = theme.inkPrimary
        headerIdentityLabel.font = scale.listMetaFont
        headerIdentityLabel.textColor = theme.inkSecondary

        layoutModePill.applyTheme()
        hideNamesButton.applyTheme()
        copyAsTextButton.applyTheme()
        refreshButton.applyTheme()
        copyPictureButton.applyTheme()
        savePNGButton.applyTheme()
        shareButton.applyTheme()
        freeUpSpaceButton.applyTheme()

        macPassCanvasView.update(snapshot: snapshot, hideNames: isHidingNames, theme: theme)
        checkupHeader.applyTheme(theme, typographyTier: typographyTier)
        checkupBadgeView.configure(items: snapshot?.checkupItems() ?? [], theme: theme)
        for row in checkupRows {
            row.applyTheme(theme, typographyTier: typographyTier)
        }

        let isDiskWarning = snapshot?.disk.isWarningThreshold == true
        diskIcon.pointSize = DesignTokens.scaledDimension(13)
        diskIcon.tintColor = isDiskWarning ? theme.warning : theme.accent
        diskTitleLabel.font = scale.panelTitleFont
        diskTitleLabel.textColor = theme.inkPrimary
        diskBarTrack.backgroundColor = theme.progressTrack
        diskBarTrack.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        diskBarTrack.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        diskBarFill.backgroundColor = isDiskWarning ? theme.warning : theme.accent

        for header in [batteryHeader, memoryHeader, chipHeader, displaysHeader, securityHeader, softwareHeader] {
            header.applyTheme(theme, typographyTier: typographyTier)
        }

        let allRows = diskRows + batteryRows + memoryRows + chipRows + displayRows + securityRows + softwareRows
        for row in allRows {
            row.applyTheme(theme, typographyTier: typographyTier)
        }

        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        scrollView.frame = bounds

        let viewportW = max(320, bounds.width)
        let padX: CGFloat = 20
        let padTop: CGFloat = 18
        let gap: CGFloat = 14
        let contentW = min(980, max(280, viewportW - padX * 2))
        let originX = floor((viewportW - contentW) / 2)

        // Header card
        let headerH = layoutHeaderCard(width: contentW)
        headerCard.frame = NSRect(x: originX, y: padTop, width: contentW, height: headerH)

        let bodyStartY = headerCard.frame.maxY + gap

        // Lay out Mac Pass + Prioritized Checkup cards
        let macPassEndY = layoutMacPassAndCheckup(originX: originX, startY: bodyStartY, contentW: contentW, gap: gap)

        // Lay out Classic seven-card grid (always kept sized so text-scale & testing hooks remain valid)
        var classicY = bodyStartY
        let diskH = layoutDiskCard(width: contentW)
        diskCard.frame = NSRect(x: originX, y: classicY, width: contentW, height: diskH)
        classicY = diskCard.frame.maxY + gap

        let useTwoColumns = contentW >= 640
        let colW = useTwoColumns ? floor((contentW - gap) / 2) : contentW

        let sectionPairs: [(AboutMacCardView, AboutMacSectionHeaderView, [AboutMacKeyValueRowView])] = [
            (batteryCard, batteryHeader, batteryRows),
            (memoryCard, memoryHeader, memoryRows),
            (chipCard, chipHeader, chipRows),
            (displaysCard, displaysHeader, displayRows),
            (securityCard, securityHeader, securityRows),
            (softwareCard, softwareHeader, softwareRows),
        ]

        if useTwoColumns {
            var index = 0
            while index < sectionPairs.count {
                let left = sectionPairs[index]
                let leftH = measureSectionCardHeight(rowCount: left.2.count)
                if index + 1 < sectionPairs.count {
                    let right = sectionPairs[index + 1]
                    let rightH = measureSectionCardHeight(rowCount: right.2.count)
                    let rowH = max(leftH, rightH)
                    left.0.frame = NSRect(x: originX, y: classicY, width: colW, height: rowH)
                    right.0.frame = NSRect(x: originX + colW + gap, y: classicY, width: colW, height: rowH)
                    layoutSectionCard(left.0, header: left.1, rows: left.2)
                    layoutSectionCard(right.0, header: right.1, rows: right.2)
                    classicY += rowH + gap
                    index += 2
                } else {
                    left.0.frame = NSRect(x: originX, y: classicY, width: contentW, height: leftH)
                    layoutSectionCard(left.0, header: left.1, rows: left.2)
                    classicY += leftH + gap
                    index += 1
                }
            }
        } else {
            for (card, header, rows) in sectionPairs {
                let cardH = measureSectionCardHeight(rowCount: rows.count)
                card.frame = NSRect(x: originX, y: classicY, width: colW, height: cardH)
                layoutSectionCard(card, header: header, rows: rows)
                classicY += cardH + gap
            }
        }

        let activeEndY = (layoutMode == .macPass) ? macPassEndY : classicY
        let totalH = max(bounds.height, activeEndY + 10)
        documentView.frame = NSRect(x: 0, y: 0, width: viewportW, height: totalH)
    }

    private func layoutMacPassAndCheckup(originX: CGFloat, startY: CGFloat, contentW: CGFloat, gap: CGFloat) -> CGFloat {
        let sideBySide = contentW >= 840
        if sideBySide {
            let passCardW = floor((contentW - gap) * 0.60)
            let checkupCardW = contentW - gap - passCardW
            let passH = layoutMacPassCard(width: passCardW)
            let checkupH = layoutCheckupCard(width: checkupCardW)
            let rowH = max(passH, checkupH)
            macPassContainerCard.frame = NSRect(x: originX, y: startY, width: passCardW, height: rowH)
            checkupCard.frame = NSRect(x: originX + passCardW + gap, y: startY, width: checkupCardW, height: rowH)
            return startY + rowH + gap
        } else {
            let passH = layoutMacPassCard(width: contentW)
            macPassContainerCard.frame = NSRect(x: originX, y: startY, width: contentW, height: passH)
            let checkupY = macPassContainerCard.frame.maxY + gap
            let checkupH = layoutCheckupCard(width: contentW)
            checkupCard.frame = NSRect(x: originX, y: checkupY, width: contentW, height: checkupH)
            return checkupCard.frame.maxY + gap
        }
    }

    private func layoutMacPassCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        let innerW = max(240, width - pad * 2)
        let aspect = MacPassCardRenderer.logicalSize.height / MacPassCardRenderer.logicalSize.width
        let canvasW = min(innerW, MacPassCardRenderer.logicalSize.width)
        let canvasH = round(canvasW * aspect)
        let canvasX = pad + floor((innerW - canvasW) / 2)
        macPassCanvasView.frame = NSRect(x: canvasX, y: pad, width: canvasW, height: canvasH)

        let btnH = max(
            DesignTokens.scaledDimension(26),
            ceil(max(copyPictureButton.fittingSize.height, max(savePNGButton.fittingSize.height, shareButton.fittingSize.height)))
        )
        let copyPicW = max(DesignTokens.scaledDimension(114), ceil(copyPictureButton.fittingSize.width) + 6)
        let saveW = max(DesignTokens.scaledDimension(112), ceil(savePNGButton.fittingSize.width) + 6)
        let shareW = max(DesignTokens.scaledDimension(84), ceil(shareButton.fittingSize.width) + 6)
        let btnGap: CGFloat = 8
        let totalBtnsW = copyPicW + btnGap + saveW + btnGap + shareW
        let btnY = macPassCanvasView.frame.maxY + 12

        if totalBtnsW <= innerW {
            let startX = pad + floor((innerW - totalBtnsW) / 2)
            copyPictureButton.frame = NSRect(x: startX, y: btnY, width: copyPicW, height: btnH)
            savePNGButton.frame = NSRect(x: copyPictureButton.frame.maxX + btnGap, y: btnY, width: saveW, height: btnH)
            shareButton.frame = NSRect(x: savePNGButton.frame.maxX + btnGap, y: btnY, width: shareW, height: btnH)
            return btnY + btnH + pad
        } else {
            copyPictureButton.frame = NSRect(x: pad, y: btnY, width: min(innerW, copyPicW), height: btnH)
            let row2Y = btnY + btnH + 6
            savePNGButton.frame = NSRect(x: pad, y: row2Y, width: min(innerW, saveW), height: btnH)
            shareButton.frame = NSRect(x: savePNGButton.frame.maxX + btnGap, y: row2Y, width: min(max(60, innerW - saveW - btnGap), shareW), height: btnH)
            return row2Y + btnH + pad
        }
    }

    private func layoutCheckupCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        let innerW = max(120, width - pad * 2)
        let badgeSize = checkupBadgeView.intrinsicContentSize
        let headerH = max(DesignTokens.scaledRowHeight(24), badgeSize.height)
        let badgeW = min(max(80, innerW * 0.55), badgeSize.width)
        checkupBadgeView.frame = NSRect(
            x: width - pad - badgeW,
            y: pad + floor((headerH - badgeSize.height) / 2),
            width: badgeW,
            height: badgeSize.height
        )
        checkupHeader.frame = NSRect(x: pad, y: pad, width: max(60, checkupBadgeView.frame.minX - pad - 8), height: headerH)
        checkupHeader.needsLayout = true

        var y = pad + headerH + 10
        for row in checkupRows {
            let rowH = row.preferredHeight(forWidth: innerW)
            row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
            row.needsLayout = true
            y += rowH + 6
        }
        return max(pad + headerH + pad, y + 6)
    }

    private func layoutHeaderCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        let titleH = max(DesignTokens.scaledRowHeight(22), ceil(headerTitleLabel.fittingSize.height))
        let identityH = max(DesignTokens.scaledRowHeight(18), ceil(headerIdentityLabel.fittingSize.height))
        let btnH = max(
            DesignTokens.scaledDimension(26),
            ceil(max(hideNamesButton.fittingSize.height, max(copyAsTextButton.fittingSize.height, layoutModePill.intrinsicContentSize.height)))
        )
        let pillW = max(DesignTokens.scaledDimension(148), ceil(layoutModePill.intrinsicContentSize.width) + 6)
        let refreshW = max(DesignTokens.scaledDimension(28), btnH)
        let copyW = max(DesignTokens.scaledDimension(108), ceil(copyAsTextButton.fittingSize.width) + 4)
        let hideW = max(DesignTokens.scaledDimension(104), ceil(hideNamesButton.fittingSize.width) + 4)
        let buttonsTotalW = pillW + 8 + hideW + 6 + copyW + 6 + refreshW
        let iconSide = DesignTokens.scaledDimension(22)
        let textX = pad + iconSide + 6
        let textBlockH = titleH + identityH

        let stacked = width < max(640, textX + 140 + 10 + buttonsTotalW + pad)
        if stacked {
            headerIcon.frame = NSRect(x: pad, y: pad, width: iconSide, height: titleH)
            headerTitleLabel.frame = NSRect(x: textX, y: pad, width: max(40, width - textX - pad), height: titleH)
            headerIdentityLabel.frame = NSRect(x: textX, y: pad + titleH + 1, width: max(40, width - textX - pad), height: identityH)
            let btnY = pad + textBlockH + 8
            if buttonsTotalW <= width - pad * 2 {
                layoutModePill.frame = NSRect(x: pad, y: btnY, width: pillW, height: btnH)
                hideNamesButton.frame = NSRect(x: layoutModePill.frame.maxX + 8, y: btnY, width: hideW, height: btnH)
                copyAsTextButton.frame = NSRect(x: hideNamesButton.frame.maxX + 6, y: btnY, width: copyW, height: btnH)
                refreshButton.frame = NSRect(x: copyAsTextButton.frame.maxX + 6, y: btnY, width: refreshW, height: btnH)
                return btnY + btnH + pad
            } else {
                layoutModePill.frame = NSRect(x: pad, y: btnY, width: min(width - pad * 2, pillW), height: btnH)
                let row2Y = btnY + btnH + 6
                hideNamesButton.frame = NSRect(x: pad, y: row2Y, width: hideW, height: btnH)
                copyAsTextButton.frame = NSRect(x: hideNamesButton.frame.maxX + 6, y: row2Y, width: copyW, height: btnH)
                refreshButton.frame = NSRect(x: copyAsTextButton.frame.maxX + 6, y: row2Y, width: refreshW, height: btnH)
                return row2Y + btnH + pad
            }
        } else {
            let contentH = max(textBlockH, btnH)
            let rightStart = width - pad - buttonsTotalW
            let textW = max(120, rightStart - textX - 10)
            headerIcon.frame = NSRect(x: pad, y: pad + floor((contentH - iconSide) / 2), width: iconSide, height: iconSide)
            headerTitleLabel.frame = NSRect(x: textX, y: pad, width: textW, height: titleH)
            headerIdentityLabel.frame = NSRect(x: textX, y: pad + titleH, width: textW, height: identityH)

            let btnY = pad + floor((contentH - btnH) / 2)
            layoutModePill.frame = NSRect(x: rightStart, y: btnY, width: pillW, height: btnH)
            hideNamesButton.frame = NSRect(x: layoutModePill.frame.maxX + 8, y: btnY, width: hideW, height: btnH)
            copyAsTextButton.frame = NSRect(x: hideNamesButton.frame.maxX + 6, y: btnY, width: copyW, height: btnH)
            refreshButton.frame = NSRect(x: copyAsTextButton.frame.maxX + 6, y: btnY, width: refreshW, height: btnH)
            return pad + contentH + pad
        }
    }

    private func layoutDiskCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        let btnH = max(DesignTokens.scaledDimension(26), ceil(freeUpSpaceButton.fittingSize.height))
        let headerH = max(btnH, ceil(diskTitleLabel.fittingSize.height))
        let iconW = DesignTokens.scaledDimension(16)
        let btnW = max(DesignTokens.scaledDimension(124), ceil(freeUpSpaceButton.fittingSize.width) + 6)
        diskIcon.frame = NSRect(x: pad, y: pad, width: iconW, height: headerH)
        freeUpSpaceButton.frame = NSRect(x: width - pad - btnW, y: pad + floor((headerH - btnH) / 2), width: btnW, height: btnH)
        let titleX = pad + iconW + 6
        diskTitleLabel.frame = NSRect(x: titleX, y: pad, width: max(80, freeUpSpaceButton.frame.minX - titleX - 8), height: headerH)

        let barY = pad + headerH + 10
        let barW = max(40, width - pad * 2)
        let barH: CGFloat = 8
        diskBarTrack.frame = NSRect(x: pad, y: barY, width: barW, height: barH)
        let fraction = CGFloat(min(1.0, max(0.0, snapshot?.disk.usageFraction ?? 0)))
        let fillW = fraction > 0 ? max(6, floor(barW * fraction)) : 0
        diskBarFill.frame = NSRect(x: 0, y: 0, width: fillW, height: barH)

        var y = barY + barH + 10
        let rowH = DesignTokens.scaledRowHeight(22)
        for row in diskRows {
            row.frame = NSRect(x: pad, y: y, width: barW, height: rowH)
            row.needsLayout = true
            y += rowH + 4
        }
        return y + 8
    }

    private func measureSectionCardHeight(rowCount: Int) -> CGFloat {
        let pad: CGFloat = 14
        let headerH = DesignTokens.scaledRowHeight(22)
        let rowH = DesignTokens.scaledRowHeight(22)
        let rowsH = CGFloat(max(1, rowCount)) * (rowH + 4)
        return pad + headerH + 8 + rowsH + 8
    }

    private func layoutSectionCard(
        _ card: NSView,
        header: AboutMacSectionHeaderView,
        rows: [AboutMacKeyValueRowView]
    ) {
        let pad: CGFloat = 14
        let innerW = max(40, card.bounds.width - pad * 2)
        let headerH = DesignTokens.scaledRowHeight(22)
        header.frame = NSRect(x: pad, y: pad, width: innerW, height: headerH)
        header.needsLayout = true
        var y = pad + headerH + 8
        let rowH = DesignTokens.scaledRowHeight(22)
        for row in rows {
            row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
            row.needsLayout = true
            y += rowH + 4
        }
    }
}

// MARK: - Private Card & Row Helpers

private enum RowValueTone {
    case primary
    case neutral
    case success
    case warning
    case danger
}

@MainActor
private final class AboutMacCardView: NSView {
    var cornerRadius: CGFloat = DesignTokens.radiusCard {
        didSet { needsDisplay = true }
    }
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureAccessibility(title: String) {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityTitle(title)
        setAccessibilityLabel(title)
    }

    func applyTheme(_ newTheme: ResolvedTheme) {
        theme = newTheme
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.surfaceBackground.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()

        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        let inset = borderWidth / 2
        let borderPath = NSBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        borderPath.lineWidth = borderWidth
        borderColor.setStroke()
        borderPath.stroke()
    }
}

@MainActor
private final class AboutMacSectionHeaderView: NSView {
    private let iconView: GotooCenteredSymbolView
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(13))

    init(symbol: String, title: String) {
        self.iconView = GotooCenteredSymbolView(symbol: symbol, pointSize: 13, weight: .medium)
        super.init(frame: .zero)
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ResolvedTheme, typographyTier: TypographyTier) {
        let scale = DesignTokens.typography(for: typographyTier)
        iconView.pointSize = DesignTokens.scaledDimension(13)
        iconView.tintColor = theme.accent
        titleLabel.font = scale.panelTitleFont
        titleLabel.textColor = theme.inkPrimary
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let iconW = DesignTokens.scaledDimension(16)
        iconView.frame = NSRect(x: 0, y: 0, width: iconW, height: h)
        let titleX = iconW + 6
        titleLabel.frame = NSRect(x: titleX, y: 0, width: max(20, bounds.width - titleX), height: h)
    }
}

@MainActor
private final class AboutMacKeyValueRowView: NSView {
    private let keyLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let valueLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11.5))
    private let tone: RowValueTone

    var keyLabelForTesting: NSTextField { keyLabel }
    var valueLabelForTesting: NSTextField { valueLabel }

    init(label: String, value: String, tone: RowValueTone) {
        self.tone = tone
        super.init(frame: .zero)
        keyLabel.stringValue = label
        keyLabel.lineBreakMode = .byTruncatingTail
        valueLabel.stringValue = value
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        GotooAccessibilityHelpers.associateLabel(keyLabel, with: valueLabel, fallbackLabel: label)
        addSubview(keyLabel)
        addSubview(valueLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ResolvedTheme, typographyTier: TypographyTier) {
        let scale = DesignTokens.typography(for: typographyTier)
        keyLabel.font = scale.listMetaFont
        keyLabel.textColor = theme.inkSecondary
        valueLabel.font = DesignTokens.fontMonoDigits(scale.listMetaFont.pointSize)
        switch tone {
        case .primary:
            valueLabel.textColor = theme.inkPrimary
        case .neutral:
            valueLabel.textColor = theme.inkSecondary
        case .success:
            valueLabel.textColor = theme.success
        case .warning:
            valueLabel.textColor = theme.warning
        case .danger:
            valueLabel.textColor = theme.danger
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let keyW = floor(w * 0.44)
        keyLabel.frame = NSRect(x: 0, y: 0, width: keyW, height: h)
        let valX = keyW + 8
        valueLabel.frame = NSRect(x: valX, y: 0, width: max(20, w - valX), height: h)
    }
}

@MainActor
private final class AboutMacPassCanvasView: NSView {
    private var snapshot: SystemDiagnosticsSnapshot?
    private var hideNames: Bool = false
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        syncAccessibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(snapshot: SystemDiagnosticsSnapshot?, hideNames: Bool, theme: ResolvedTheme) {
        self.snapshot = snapshot
        self.hideNames = hideNames
        self.theme = theme
        syncAccessibility()
        needsDisplay = true
    }

    private func syncAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(GotooL10n.text("aboutMac.layout.macPass", defaultValue: "Mac Pass"))
        if let snapshot {
            setAccessibilityValue(MacPassCardRenderer.accessibilitySummary(snapshot: snapshot, hideNames: hideNames))
        } else {
            setAccessibilityValue(GotooL10n.text("aboutMac.loading", defaultValue: "Loading diagnostics…"))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let snapshot else {
            let radius: CGFloat = 14
            theme.canvasBackground.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            let loading = GotooL10n.text("aboutMac.loading", defaultValue: "Loading diagnostics…")
            GotooTextMetrics.drawOpticallyCenteredText(
                loading,
                attributes: [
                    .font: DesignTokens.fontSmall(12),
                    .foregroundColor: theme.inkSecondary,
                ],
                in: bounds,
                alignment: .center,
                isFlipped: true,
                backingScale: window?.backingScaleFactor ?? 2.0
            )
            return
        }
        MacPassCardRenderer.drawPass(
            snapshot: snapshot,
            hideNames: hideNames,
            theme: theme,
            in: bounds,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: true
        )
    }
}

@MainActor
private final class AboutMacCheckupBadgeView: NSView {
    private var title: String = GotooL10n.text("aboutMac.checkup.allHealthy", defaultValue: "All Checks Healthy")
    private var symbolName: String = SystemCheckupSeverity.healthy.symbolName
    private var severity: SystemCheckupSeverity = .healthy
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(items: [SystemCheckupItem], theme: ResolvedTheme) {
        self.theme = theme
        let urgentCount = items.filter { $0.severity != .healthy }.count
        let highest = items.first?.severity ?? .healthy
        self.severity = highest
        self.symbolName = highest.symbolName
        if urgentCount == 0 {
            self.title = GotooL10n.text("aboutMac.checkup.allHealthy", defaultValue: "All Checks Healthy")
        } else {
            self.title = String(
                format: GotooL10n.text("aboutMac.checkup.needsAttentionCount", defaultValue: "%d Needs Attention"),
                urgentCount
            )
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var chipTone: SemanticChipTone {
        switch severity {
        case .critical: return .danger
        case .warning: return .warning
        case .healthy: return .success
        }
    }

    var resolvedChipColorsForTesting: SemanticChipColors {
        theme.chipColors(for: chipTone, on: .surfaceBackground, showsDefaultHairline: true)
    }

    override var intrinsicContentSize: NSSize {
        let font = DesignTokens.fontMedium(11)
        let textW = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let h = DesignTokens.scaledDimension(22)
        return NSSize(width: max(96, textW + 32), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        let chip = theme.chipColors(for: chipTone, on: .surfaceBackground, showsDefaultHairline: true)
        let radius = bounds.height / 2
        let bg = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        chip.background.setFill()
        bg.fill()

        if let border = chip.border, chip.borderWidth > 0 {
            let inset = chip.borderWidth / 2
            let stroke = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
            stroke.lineWidth = chip.borderWidth
            border.setStroke()
            stroke.stroke()
        }

        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: symbolName,
            symbolPointSize: DesignTokens.scaledDimension(11),
            symbolWeight: .medium,
            title: title,
            attributes: [
                .font: DesignTokens.fontMedium(11),
                .foregroundColor: chip.foreground,
            ],
            tint: chip.foreground,
            in: bounds,
            horizontalInset: 8,
            spacing: 5,
            isFlipped: true,
            backingScale: window?.backingScaleFactor ?? 2.0
        )
    }
}

@MainActor
private final class AboutMacCheckupRowView: NSView {
    let item: SystemCheckupItem
    var onAction: (() -> Void)?

    private let severityIcon: GotooCenteredSymbolView
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12))
    private let detailLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))
    private let actionButton: GotooPillButton?
    private var theme: ResolvedTheme = AppState.shared.resolvedTheme

    var actionButtonForTesting: GotooPillButton? { actionButton }
    var severityIconForTesting: GotooCenteredSymbolView { severityIcon }
    var detailLabelForTesting: NSTextField { detailLabel }
    var effectiveSurfaceForTesting: NSColor { effectiveRowSurface(for: theme) }

    override var isFlipped: Bool { true }

    init(item: SystemCheckupItem) {
        self.item = item
        self.severityIcon = GotooCenteredSymbolView(
            symbol: item.severity.symbolName,
            pointSize: 13,
            weight: .medium,
            accessibilityLabel: item.severity.localizedTitle
        )
        if item.action == .freeUpSpace {
            let btn = GotooPillButton(
                title: GotooL10n.text("aboutMac.disk.freeUpSpace", defaultValue: "Free Up Space"),
                symbol: "sparkles.rectangle.stack",
                style: .accent,
                tooltip: GotooL10n.text("aboutMac.disk.freeUpSpace.tooltip", defaultValue: "Open Smart Clean to reclaim startup disk space")
            )
            self.actionButton = btn
        } else {
            self.actionButton = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        titleLabel.stringValue = item.title
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.stringValue = item.detail
        detailLabel.lineBreakMode = .byTruncatingTail
        GotooAccessibilityHelpers.associateLabel(titleLabel, with: detailLabel, fallbackLabel: item.title)

        addSubview(severityIcon)
        addSubview(titleLabel)
        addSubview(detailLabel)
        if let actionButton {
            actionButton.target = self
            actionButton.action = #selector(handleActionClicked)
            addSubview(actionButton)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleActionClicked() {
        onAction?()
    }

    private func rowFillColor(for theme: ResolvedTheme) -> NSColor {
        switch item.severity {
        case .critical:
            return theme.danger.withAlphaComponent(theme.isDark ? 0.14 : 0.08)
        case .warning:
            return theme.warning.withAlphaComponent(theme.isDark ? 0.14 : 0.08)
        case .healthy:
            return theme.canvasBackground.withAlphaComponent(theme.isDark ? 0.45 : 0.65)
        }
    }

    private func effectiveRowSurface(for theme: ResolvedTheme) -> NSColor {
        rowFillColor(for: theme).composited(over: theme.surfaceBackground)
    }

    func applyTheme(_ theme: ResolvedTheme, typographyTier: TypographyTier) {
        self.theme = theme
        let scale = DesignTokens.typography(for: typographyTier)
        let effectiveSurface = effectiveRowSurface(for: theme)
        let rawTint: NSColor =
            switch item.severity {
            case .critical: theme.danger
            case .warning: theme.warning
            case .healthy: theme.success
            }
        let resolvedTint = theme.accessibleTextColor(rawTint, over: effectiveSurface)
        severityIcon.pointSize = DesignTokens.scaledDimension(13)
        severityIcon.tintColor = resolvedTint
        titleLabel.font = scale.listMetaFont
        titleLabel.textColor = theme.inkPrimary
        detailLabel.font = DesignTokens.fontMonoDigits(scale.listMetaFont.pointSize)
        detailLabel.textColor =
            item.severity == .healthy
            ? theme.accessibleTextColor(theme.inkSecondary, over: effectiveSurface)
            : resolvedTint
        actionButton?.applyTheme()
        needsDisplay = true
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let baseH = DesignTokens.scaledRowHeight(40)
        guard let actionButton else { return baseH }
        let btnW = max(DesignTokens.scaledDimension(114), ceil(actionButton.fittingSize.width) + 6)
        let needsStack = width < (btnW + 170)
        if needsStack {
            return baseH + DesignTokens.scaledDimension(28) + 6
        }
        return max(baseH, DesignTokens.scaledDimension(44))
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 8
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill = rowFillColor(for: theme)
        fill.setFill()
        bgPath.fill()

        let borderW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        let inset = borderW / 2
        let stroke = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        stroke.lineWidth = borderW
        borderColor.setStroke()
        stroke.stroke()
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 10
        let padY: CGFloat = 6
        let iconW = DesignTokens.scaledDimension(18)
        let textX = padX + iconW + 8
        let titleH = DesignTokens.scaledRowHeight(16)
        let detailH = DesignTokens.scaledRowHeight(15)

        if let actionButton {
            let btnH = max(DesignTokens.scaledDimension(24), ceil(actionButton.fittingSize.height))
            let btnW = max(DesignTokens.scaledDimension(114), ceil(actionButton.fittingSize.width) + 6)
            let stacked = bounds.width < (btnW + 170)
            if stacked {
                let textW = max(40, bounds.width - textX - padX)
                severityIcon.frame = NSRect(x: padX, y: padY, width: iconW, height: titleH + detailH)
                titleLabel.frame = NSRect(x: textX, y: padY, width: textW, height: titleH)
                detailLabel.frame = NSRect(x: textX, y: padY + titleH, width: textW, height: detailH)
                actionButton.frame = NSRect(x: textX, y: detailLabel.frame.maxY + 4, width: min(textW, btnW), height: btnH)
            } else {
                let textW = max(40, bounds.width - padX - btnW - 8 - textX)
                severityIcon.frame = NSRect(x: padX, y: 0, width: iconW, height: bounds.height)
                let textTop = floor((bounds.height - (titleH + detailH)) / 2)
                titleLabel.frame = NSRect(x: textX, y: textTop, width: textW, height: titleH)
                detailLabel.frame = NSRect(x: textX, y: textTop + titleH, width: textW, height: detailH)
                actionButton.frame = NSRect(
                    x: bounds.width - padX - btnW,
                    y: floor((bounds.height - btnH) / 2),
                    width: btnW,
                    height: btnH
                )
            }
        } else {
            let textW = max(40, bounds.width - textX - padX)
            severityIcon.frame = NSRect(x: padX, y: 0, width: iconW, height: bounds.height)
            let textTop = floor((bounds.height - (titleH + detailH)) / 2)
            titleLabel.frame = NSRect(x: textX, y: textTop, width: textW, height: titleH)
            detailLabel.frame = NSRect(x: textX, y: textTop + titleH, width: textW, height: detailH)
        }
    }
}

@MainActor
private final class MacPassShareCleanupDelegate: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private let temporaryFileURL: URL
    private let onFinished: () -> Void
    private var didCleanUp = false

    init(temporaryFileURL: URL, onFinished: @escaping () -> Void) {
        self.temporaryFileURL = temporaryFileURL
        self.onFinished = onFinished
        super.init()
    }

    func cleanupTemporaryFile() {
        guard !didCleanUp else { return }
        didCleanUp = true
        try? FileManager.default.removeItem(at: temporaryFileURL)
        onFinished()
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        delegateFor sharingService: NSSharingService
    ) -> NSSharingServiceDelegate? {
        self
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        if service == nil {
            cleanupTemporaryFile()
        }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        cleanupTemporaryFile()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        cleanupTemporaryFile()
    }
}
