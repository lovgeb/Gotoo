import AppKit
import Foundation

/// Pure AppKit in-window About This Mac diagnostics view hosted inside `FileBrowserView`
/// for the virtual `gotoo-about-mac://overview` location.
///
/// Displays seven read-only diagnostic cards (Startup Disk with Free Up Space, Battery,
/// Memory & Swap, Chip & Thermal, Displays, Security, and Software) plus Hide Names
/// (`you@this-mac`) and Copy as Text header actions.
@MainActor
public final class AboutThisMacView: NSView, TextScaleResponsive {

    public var onOpenSmartClean: (() -> Void)?
    public var onRefreshRequested: (() -> Void)?
    public var onCopiedText: ((String) -> Void)?
    public var onFocused: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var snapshot: SystemDiagnosticsSnapshot?
    public private(set) var isHidingNames: Bool = false
    public private(set) var typographyTier: TypographyTier = .standard

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)

    private let headerCard = AboutMacCardView(frame: .zero)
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
    internal var sectionCardsForTesting: [NSView] {
        [diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard]
    }
    internal var scrollViewForTesting: GotooScrollView { scrollView }
    internal var headerTitleLabelForTesting: NSTextField { headerTitleLabel }
    internal var headerIdentityLabelForTesting: NSTextField { headerIdentityLabel }
    internal var hideNamesButtonForTesting: GotooPillButton { hideNamesButton }
    internal var copyAsTextButtonForTesting: GotooPillButton { copyAsTextButton }
    internal var refreshButtonForTesting: GotooPillButton { refreshButton }
    internal var freeUpSpaceButtonForTesting: GotooPillButton { freeUpSpaceButton }
    internal var identityTextForTesting: String { headerIdentityLabel.stringValue }
    internal var diskBarTrackForTesting: BackgroundView { diskBarTrack }
    internal var diskBarFillForTesting: BackgroundView { diskBarFill }
    internal var keyValueRowFieldsForTesting: [(key: NSTextField, value: NSTextField)] {
        let allRows = diskRows + batteryRows + memoryRows + chipRows + displayRows + securityRows + softwareRows
        return allRows.map { ($0.keyLabelForTesting, $0.valueLabelForTesting) }
    }

    internal func toggleHideNamesForTesting() {
        handleHideNamesClicked()
    }

    internal func triggerCopyAsTextForTesting() -> String {
        handleCopyAsTextClicked()
        return snapshot?.formattedPlainText(hideNames: isHidingNames) ?? ""
    }

    internal func triggerFreeUpSpaceForTesting() {
        handleFreeUpSpaceClicked()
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

        let allCards = [headerCard, diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard]
        for card in allCards {
            card.cornerRadius = DesignTokens.radiusCard
            documentView.addSubview(card)
        }

        headerCard.configureAccessibility(title: GotooL10n.text("aboutMac.title", defaultValue: "About This Mac"))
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
        hideNamesButton.target = self
        hideNamesButton.action = #selector(handleHideNamesClicked)
        copyAsTextButton.target = self
        copyAsTextButton.action = #selector(handleCopyAsTextClicked)
        refreshButton.target = self
        refreshButton.action = #selector(handleRefreshClicked)

        for v: NSView in [headerIcon, headerTitleLabel, headerIdentityLabel, hideNamesButton, copyAsTextButton, refreshButton] {
            headerCard.addSubview(v)
        }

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

    public func setHideNames(_ hide: Bool) {
        guard isHidingNames != hide else { return }
        isHidingNames = hide
        hideNamesButton.isToggledOn = hide
        updateIdentityPresentation()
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

        let allCards = [headerCard, diskCard, batteryCard, memoryCard, chipCard, displaysCard, securityCard, softwareCard]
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

        hideNamesButton.applyTheme()
        copyAsTextButton.applyTheme()
        refreshButton.applyTheme()
        freeUpSpaceButton.applyTheme()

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

        // Startup Disk card (full width for prominence & progress bar)
        var y = headerCard.frame.maxY + gap
        let diskH = layoutDiskCard(width: contentW)
        diskCard.frame = NSRect(x: originX, y: y, width: contentW, height: diskH)
        y = diskCard.frame.maxY + gap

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
                    left.0.frame = NSRect(x: originX, y: y, width: colW, height: rowH)
                    right.0.frame = NSRect(x: originX + colW + gap, y: y, width: colW, height: rowH)
                    layoutSectionCard(left.0, header: left.1, rows: left.2)
                    layoutSectionCard(right.0, header: right.1, rows: right.2)
                    y += rowH + gap
                    index += 2
                } else {
                    left.0.frame = NSRect(x: originX, y: y, width: contentW, height: leftH)
                    layoutSectionCard(left.0, header: left.1, rows: left.2)
                    y += leftH + gap
                    index += 1
                }
            }
        } else {
            for (card, header, rows) in sectionPairs {
                let cardH = measureSectionCardHeight(rowCount: rows.count)
                card.frame = NSRect(x: originX, y: y, width: colW, height: cardH)
                layoutSectionCard(card, header: header, rows: rows)
                y += cardH + gap
            }
        }

        let totalH = max(bounds.height, y + 10)
        documentView.frame = NSRect(x: 0, y: 0, width: viewportW, height: totalH)
    }

    private func layoutHeaderCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        let titleH = max(DesignTokens.scaledRowHeight(22), ceil(headerTitleLabel.fittingSize.height))
        let identityH = max(DesignTokens.scaledRowHeight(18), ceil(headerIdentityLabel.fittingSize.height))
        let btnH = max(
            DesignTokens.scaledDimension(26),
            ceil(max(hideNamesButton.fittingSize.height, copyAsTextButton.fittingSize.height))
        )
        let refreshW = max(DesignTokens.scaledDimension(28), btnH)
        let copyW = max(DesignTokens.scaledDimension(108), ceil(copyAsTextButton.fittingSize.width) + 4)
        let hideW = max(DesignTokens.scaledDimension(104), ceil(hideNamesButton.fittingSize.width) + 4)
        let buttonsTotalW = hideW + 6 + copyW + 6 + refreshW
        let iconSide = DesignTokens.scaledDimension(22)
        let textX = pad + iconSide + 6
        let textBlockH = titleH + identityH

        let stacked = width < max(520, textX + 120 + 10 + buttonsTotalW + pad)
        if stacked {
            headerIcon.frame = NSRect(x: pad, y: pad, width: iconSide, height: titleH)
            headerTitleLabel.frame = NSRect(x: textX, y: pad, width: max(40, width - textX - pad), height: titleH)
            headerIdentityLabel.frame = NSRect(x: textX, y: pad + titleH + 1, width: max(40, width - textX - pad), height: identityH)
            let btnY = pad + textBlockH + 8
            hideNamesButton.frame = NSRect(x: pad, y: btnY, width: hideW, height: btnH)
            copyAsTextButton.frame = NSRect(x: hideNamesButton.frame.maxX + 6, y: btnY, width: copyW, height: btnH)
            refreshButton.frame = NSRect(x: copyAsTextButton.frame.maxX + 6, y: btnY, width: refreshW, height: btnH)
            return btnY + btnH + pad
        } else {
            let contentH = max(textBlockH, btnH)
            let rightStart = width - pad - buttonsTotalW
            let textW = max(120, rightStart - textX - 10)
            headerIcon.frame = NSRect(x: pad, y: pad + floor((contentH - iconSide) / 2), width: iconSide, height: iconSide)
            headerTitleLabel.frame = NSRect(x: textX, y: pad, width: textW, height: titleH)
            headerIdentityLabel.frame = NSRect(x: textX, y: pad + titleH, width: textW, height: identityH)

            let btnY = pad + floor((contentH - btnH) / 2)
            hideNamesButton.frame = NSRect(x: rightStart, y: btnY, width: hideW, height: btnH)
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
