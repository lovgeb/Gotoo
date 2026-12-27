import AppKit
import Foundation

/// Floating utility `NSPanel` for per-folder View Options (`Command-J`).
@MainActor
public final class ViewOptionsPanelController: NSObject, NSWindowDelegate {

    public var onAlwaysOpenInViewModeChanged: ((Bool) -> Void)?
    public var onViewModeChanged: ((ViewMode) -> Void)?
    public var onGroupByChanged: ((GroupByKey) -> Void)?
    public var onSortKeyChanged: ((SortKey) -> Void)?
    public var onSortAscendingChanged: ((Bool) -> Void)?
    public var onIconScaleLevelChanged: ((Int) -> Void)?
    public var onToggleListColumn: ((String, Bool) -> Void)?
    public var onCalculateAllSizesChanged: ((Bool) -> Void)?
    public var onUseAsDefaults: (() -> Void)?
    public var onResetFolderToDefaults: (() -> Void)?
    public var onVisibilityChanged: ((Bool) -> Void)?

    public private(set) var trackedDirectoryURL: URL?
    public private(set) var isSearchMode: Bool = false

    public var isVisible: Bool { panel.isVisible }

    private let panel: AccessibleFloatingPanel
    private let rootView = BackgroundView(frame: .zero)

    private let folderBadgeLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let searchNoticeLabel = NSTextField.gotooOpticallyCenteredLabel("")

    private let alwaysOpenCheckBox = GotooCheckBox(title: "", isChecked: false)

    private let viewModeLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let viewModePopUp = GotooPopUpButton(frame: .zero)

    private let dividerAfterView = BackgroundView(frame: .zero)

    private let groupByLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let groupByPopUp = GotooPopUpButton(frame: .zero)

    private let sortKeyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let sortKeyPopUp = GotooPopUpButton(frame: .zero)

    private let sortOrderLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let sortOrderPopUp = GotooPopUpButton(frame: .zero)

    private let dividerAfterSort = BackgroundView(frame: .zero)

    private let iconSizeLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let iconSizeValueLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let iconSizeSlider = NSSlider(frame: .zero)

    private let dividerAfterIconSize = BackgroundView(frame: .zero)

    private let columnsHeadingLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var columnCheckBoxes: [(id: String, checkBox: GotooCheckBox)] = []

    private let dividerAfterColumns = BackgroundView(frame: .zero)

    private let calculateAllSizesCheckBox = GotooCheckBox(title: "", isChecked: false)

    private let dividerBeforeFooter = BackgroundView(frame: .zero)

    private let resetFolderButton = GotooPillButton(title: "", style: .neutral)
    private let useAsDefaultsButton = GotooPillButton(title: "", style: .accent)

    private var isSyncingControls = false
    private var hasPositionedOnce = false

    private static let panelWidth: CGFloat = 312
    private static let panelHeight: CGFloat = 518

    private static let listColumnIDs: [String] = [
        "size",
        "kind",
        "date",
        "created",
        "dateAdded",
        "availability",
        "sizeOnDisk",
        "tags",
        "comments",
        "location",
    ]

    private static func localizedColumnTitle(for columnID: String) -> String {
        switch columnID {
        case "size":
            return GotooL10n.text("viewOptions.column.size", defaultValue: "Size")
        case "kind":
            return GotooL10n.text("viewOptions.column.kind", defaultValue: "Kind")
        case "date":
            return GotooL10n.text("viewOptions.column.dateModified", defaultValue: "Date Modified")
        case "created":
            return GotooL10n.text("viewOptions.column.dateCreated", defaultValue: "Date Created")
        case "dateAdded":
            return GotooL10n.text("viewOptions.column.dateAdded", defaultValue: "Date Added")
        case "availability":
            return GotooL10n.text("viewOptions.column.availability", defaultValue: "Availability")
        case "sizeOnDisk":
            return GotooL10n.text("viewOptions.column.sizeOnDisk", defaultValue: "Size on Disk")
        case "tags":
            return GotooL10n.text("viewOptions.column.tags", defaultValue: "Tags")
        case "comments":
            return GotooL10n.text("viewOptions.column.comments", defaultValue: "Comments")
        case "location":
            return GotooL10n.text("viewOptions.column.location", defaultValue: "Location")
        default:
            return columnID
        }
    }

    public override init() {
        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
        let p = AccessibleFloatingPanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.becomesKeyOnlyIfNeeded = false
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.title = GotooL10n.text("viewOptions.windowTitle", defaultValue: "View Options")
        self.panel = p
        super.init()

        panel.delegate = self
        panel.onCancelOperation = { [weak self] in
            self?.close(restoreFocus: true)
        }
        setupUI()
        applyTheme()
        layoutControls()
    }

    public func toggle(relativeTo hostWindow: NSWindow?, pane: PaneState?, settings: UserSettings) {
        if panel.isVisible {
            close(restoreFocus: true)
        } else {
            show(relativeTo: hostWindow, pane: pane, settings: settings)
        }
    }

    public func show(relativeTo hostWindow: NSWindow?, pane: PaneState?, settings: UserSettings) {
        sync(pane: pane, settings: settings)
        applyTheme()
        panel.captureHostFocus(from: hostWindow)
        if !hasPositionedOnce, let host = hostWindow {
            let hostFrame = host.frame
            let panelSize = panel.frame.size
            let x = hostFrame.maxX - panelSize.width - 20
            let y = hostFrame.maxY - panelSize.height - 64
            let visible = host.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            var origin = NSPoint(x: x, y: y)
            if let visible {
                origin.x = max(visible.minX + 12, min(visible.maxX - panelSize.width - 12, origin.x))
                origin.y = max(visible.minY + 12, min(visible.maxY - panelSize.height - 12, origin.y))
            }
            panel.setFrameOrigin(origin)
            hasPositionedOnce = true
        }
        panel.makeKeyAndOrderFront(nil)
        onVisibilityChanged?(true)
    }

    public func close(restoreFocus: Bool = false) {
        guard panel.isVisible else { return }
        if restoreFocus {
            panel.dismissRestoringFocus()
        } else {
            panel.clearSavedHostFocus()
            panel.orderOut(nil)
        }
        onVisibilityChanged?(false)
    }

    public func windowWillClose(_ notification: Notification) {
        onVisibilityChanged?(false)
    }

    public func sync(pane: PaneState?, settings: UserSettings) {
        isSyncingControls = true
        defer { isSyncingControls = false }

        guard let pane else {
            trackedDirectoryURL = nil
            isSearchMode = false
            panel.title = GotooL10n.text("viewOptions.windowTitle", defaultValue: "View Options")
            folderBadgeLabel.stringValue = ""
            searchNoticeLabel.isHidden = true
            setEditableControlsEnabled(false, canReset: false)
            return
        }

        let dir = pane.currentURL
        trackedDirectoryURL = dir
        isSearchMode = pane.isSearching || pane.activeSmartFolderID != nil

        let folderName = Self.displayName(for: pane)
        panel.title = folderName
        folderBadgeLabel.stringValue =
            isSearchMode
            ? GotooL10n.text("viewOptions.searchResultsHeader", defaultValue: "Search Results (Read-Only)")
            : (dir.isFileURL ? dir.standardizedFileURL.path : dir.absoluteString)
        searchNoticeLabel.isHidden = !isSearchMode

        let saved = settings.folderSortPreferences[UserSettings.sortLocationKey(for: dir)]
        let alwaysOpenFormat = GotooL10n.text("viewOptions.alwaysOpenInFormat", defaultValue: "Always open in %@ view")
        alwaysOpenCheckBox.title = String(format: alwaysOpenFormat, pane.viewMode.localizedTitle)
        alwaysOpenCheckBox.isChecked = (saved?.alwaysOpenInViewMode == true) || (saved?.alwaysOpenInViewMode == nil && saved?.viewMode != nil)

        viewModePopUp.setCases(ViewMode.allCases, selected: pane.viewMode, title: { $0.localizedTitle })
        groupByPopUp.setCases(GroupByKey.allCases, selected: pane.groupBy, title: { $0.localizedTitle })
        sortKeyPopUp.setCases(SortKey.allCases, selected: pane.sortKey, title: { $0.localizedTitle })
        sortOrderPopUp.setItems(
            [pane.sortKey.ascendingLabel, pane.sortKey.descendingLabel],
            selectedIndex: pane.sortAscending ? 0 : 1
        )

        let effectiveIconScale = isSearchMode ? settings.defaultIconScaleLevel : settings.resolvedIconScaleLevel(for: dir)
        iconSizeSlider.integerValue = effectiveIconScale
        iconSizeValueLabel.stringValue = Self.iconExtentText(forScaleLevel: effectiveIconScale)

        let effectiveColumns = Set(isSearchMode ? settings.resolvedVisibleListColumns(for: nil) : settings.resolvedVisibleListColumns(for: dir))
        for (colID, checkBox) in columnCheckBoxes {
            if isSearchMode && colID == "location" {
                checkBox.isChecked = true
            } else {
                checkBox.isChecked = effectiveColumns.contains(colID)
            }
        }

        let effectiveCalcSizes = isSearchMode ? settings.calculateAllFolderSizes : settings.resolvedCalculateAllFolderSizes(for: dir)
        calculateAllSizesCheckBox.isChecked = effectiveCalcSizes

        let canReset = !isSearchMode && settings.hasCustomSortPreference(for: dir)
        setEditableControlsEnabled(!isSearchMode, canReset: canReset)
        layoutControls()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        panel.appearance = theme.appearance
        panel.backgroundColor = theme.surfaceBackground

        rootView.backgroundColor = theme.surfaceBackground
        rootView.borderColor = theme.hairline
        rootView.borderWidth = borderWidth
        rootView.cornerRadius = 0

        folderBadgeLabel.textColor = theme.inkSecondary
        searchNoticeLabel.textColor = theme.inkTertiary

        for label in [viewModeLabel, groupByLabel, sortKeyLabel, sortOrderLabel, iconSizeLabel, columnsHeadingLabel] {
            label.textColor = theme.inkPrimary
        }
        iconSizeValueLabel.textColor = theme.inkSecondary

        for divider in [dividerAfterView, dividerAfterSort, dividerAfterIconSize, dividerAfterColumns, dividerBeforeFooter] {
            divider.backgroundColor = theme.hairline
            divider.borderWidth = 0
        }

        alwaysOpenCheckBox.needsDisplay = true
        calculateAllSizesCheckBox.needsDisplay = true
        for (_, cb) in columnCheckBoxes {
            cb.needsDisplay = true
        }
        for popup in [viewModePopUp, groupByPopUp, sortKeyPopUp, sortOrderPopUp] {
            popup.needsDisplay = true
        }
        iconSizeSlider.needsDisplay = true
        resetFolderButton.needsDisplay = true
        useAsDefaultsButton.needsDisplay = true
    }

    private func setupUI() {
        rootView.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
        rootView.autoresizingMask = [.width, .height]
        panel.contentView = rootView

        let labelFont = DesignTokens.fontSmall(12)
        let metaFont = DesignTokens.fontSmall(11)
        let headingFont = DesignTokens.fontMedium(11.5)

        folderBadgeLabel.font = metaFont
        folderBadgeLabel.lineBreakMode = .byTruncatingMiddle

        searchNoticeLabel.font = metaFont
        searchNoticeLabel.stringValue = GotooL10n.text(
            "viewOptions.searchReadOnlyHint",
            defaultValue: "Per-folder overrides are disabled while viewing search results."
        )
        searchNoticeLabel.isHidden = true

        alwaysOpenCheckBox.title = GotooL10n.text("viewOptions.alwaysOpenInDefault", defaultValue: "Always open in current view")
        alwaysOpenCheckBox.titleFont = labelFont
        alwaysOpenCheckBox.onToggle = { [weak self] checked in
            guard let self, !self.isSyncingControls, !self.isSearchMode else { return }
            self.onAlwaysOpenInViewModeChanged?(checked)
        }

        viewModeLabel.font = labelFont
        viewModeLabel.stringValue = GotooL10n.text("viewOptions.viewMode", defaultValue: "View Mode")
        viewModePopUp.setCases(ViewMode.allCases, selected: .list, title: { $0.localizedTitle })
        viewModePopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode, let mode = ViewMode.allCases[safe: idx] else { return }
            self.onViewModeChanged?(mode)
        }

        groupByLabel.font = labelFont
        groupByLabel.stringValue = GotooL10n.text("viewOptions.groupBy", defaultValue: "Group By")
        groupByPopUp.setCases(GroupByKey.allCases, selected: .none, title: { $0.localizedTitle })
        groupByPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode, let grp = GroupByKey.allCases[safe: idx] else { return }
            self.onGroupByChanged?(grp)
        }

        sortKeyLabel.font = labelFont
        sortKeyLabel.stringValue = GotooL10n.text("viewOptions.sortBy", defaultValue: "Sort By")
        sortKeyPopUp.setCases(SortKey.allCases, selected: .name, title: { $0.localizedTitle })
        sortKeyPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode, let key = SortKey.allCases[safe: idx] else { return }
            self.onSortKeyChanged?(key)
        }

        sortOrderLabel.font = labelFont
        sortOrderLabel.stringValue = GotooL10n.text("viewOptions.sortOrder", defaultValue: "Sort Order")
        sortOrderPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode else { return }
            self.onSortAscendingChanged?(idx == 0)
        }

        iconSizeLabel.font = labelFont
        iconSizeLabel.stringValue = GotooL10n.text("viewOptions.iconSize", defaultValue: "Icon Size")
        iconSizeValueLabel.font = DesignTokens.fontMonoDigits(11)
        iconSizeValueLabel.stringValue = Self.iconExtentText(forScaleLevel: 0)

        iconSizeSlider.cell = ViewOptionsSliderCell()
        iconSizeSlider.minValue = -2
        iconSizeSlider.maxValue = 4
        iconSizeSlider.integerValue = 0
        iconSizeSlider.numberOfTickMarks = 7
        iconSizeSlider.allowsTickMarkValuesOnly = true
        iconSizeSlider.isContinuous = true
        iconSizeSlider.target = self
        iconSizeSlider.action = #selector(iconSizeSliderChanged(_:))
        iconSizeSlider.setAccessibilityLabel(GotooL10n.text("viewOptions.iconSize", defaultValue: "Icon Size"))

        columnsHeadingLabel.font = headingFont
        columnsHeadingLabel.stringValue = GotooL10n.text("viewOptions.showColumns", defaultValue: "Show Columns")

        columnCheckBoxes = Self.listColumnIDs.map { colID in
            let cb = GotooCheckBox(
                title: Self.localizedColumnTitle(for: colID),
                isChecked: false
            )
            cb.titleFont = labelFont
            cb.onToggle = { [weak self] checked in
                guard let self, !self.isSyncingControls, !self.isSearchMode else { return }
                self.onToggleListColumn?(colID, checked)
            }
            return (colID, cb)
        }

        calculateAllSizesCheckBox.title = GotooL10n.text("viewOptions.calculateAllSizes", defaultValue: "Calculate all sizes")
        calculateAllSizesCheckBox.titleFont = labelFont
        calculateAllSizesCheckBox.onToggle = { [weak self] checked in
            guard let self, !self.isSyncingControls, !self.isSearchMode else { return }
            self.onCalculateAllSizesChanged?(checked)
        }

        resetFolderButton.title = GotooL10n.text("viewOptions.resetFolder", defaultValue: "Reset Folder to Defaults")
        resetFolderButton.controlSize = .small
        resetFolderButton.target = self
        resetFolderButton.action = #selector(resetFolderClicked)

        useAsDefaultsButton.title = GotooL10n.text("viewOptions.useAsDefaults", defaultValue: "Use as Defaults")
        useAsDefaultsButton.controlSize = .small
        useAsDefaultsButton.target = self
        useAsDefaultsButton.action = #selector(useAsDefaultsClicked)

        let allViews: [NSView] =
            [
                folderBadgeLabel,
                searchNoticeLabel,
                alwaysOpenCheckBox,
                viewModeLabel,
                viewModePopUp,
                dividerAfterView,
                groupByLabel,
                groupByPopUp,
                sortKeyLabel,
                sortKeyPopUp,
                sortOrderLabel,
                sortOrderPopUp,
                dividerAfterSort,
                iconSizeLabel,
                iconSizeValueLabel,
                iconSizeSlider,
                dividerAfterIconSize,
                columnsHeadingLabel,
                dividerAfterColumns,
                calculateAllSizesCheckBox,
                dividerBeforeFooter,
                resetFolderButton,
                useAsDefaultsButton,
            ] + columnCheckBoxes.map(\.checkBox)

        for v in allViews {
            rootView.addSubview(v)
        }
    }

    private func setEditableControlsEnabled(_ enabled: Bool, canReset: Bool) {
        alwaysOpenCheckBox.isEnabled = enabled
        viewModePopUp.isEnabled = enabled
        groupByPopUp.isEnabled = enabled
        sortKeyPopUp.isEnabled = enabled
        sortOrderPopUp.isEnabled = enabled
        iconSizeSlider.isEnabled = enabled
        for (_, cb) in columnCheckBoxes {
            cb.isEnabled = enabled
        }
        calculateAllSizesCheckBox.isEnabled = enabled
        useAsDefaultsButton.isEnabled = enabled
        resetFolderButton.isEnabled = canReset
    }

    private func layoutControls() {
        let width = rootView.bounds.width > 0 ? rootView.bounds.width : Self.panelWidth
        let height = rootView.bounds.height > 0 ? rootView.bounds.height : Self.panelHeight
        let padX: CGFloat = 14
        let contentW = width - padX * 2
        let dividerH: CGFloat = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let rowH: CGFloat = 26
        let labelW: CGFloat = 86
        let popupX = padX + labelW + 8
        let popupW = max(100, contentW - labelW - 8)

        var y = height - 12

        y -= 16
        folderBadgeLabel.frame = NSRect(x: padX, y: y, width: contentW, height: 16)

        if !searchNoticeLabel.isHidden {
            y -= 16
            searchNoticeLabel.frame = NSRect(x: padX, y: y, width: contentW, height: 15)
        } else {
            searchNoticeLabel.frame = .zero
        }

        y -= 6 + 24
        alwaysOpenCheckBox.frame = NSRect(x: padX, y: y, width: contentW, height: 24)

        y -= 6 + rowH
        viewModeLabel.frame = NSRect(x: padX, y: y, width: labelW, height: rowH)
        viewModePopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: rowH)

        y -= 10
        dividerAfterView.frame = NSRect(x: padX, y: y, width: contentW, height: dividerH)

        y -= 10 + rowH
        groupByLabel.frame = NSRect(x: padX, y: y, width: labelW, height: rowH)
        groupByPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: rowH)

        y -= 6 + rowH
        sortKeyLabel.frame = NSRect(x: padX, y: y, width: labelW, height: rowH)
        sortKeyPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: rowH)

        y -= 6 + rowH
        sortOrderLabel.frame = NSRect(x: padX, y: y, width: labelW, height: rowH)
        sortOrderPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: rowH)

        y -= 10
        dividerAfterSort.frame = NSRect(x: padX, y: y, width: contentW, height: dividerH)

        y -= 8 + 18
        iconSizeLabel.frame = NSRect(x: padX, y: y, width: contentW - 56, height: 18)
        iconSizeValueLabel.frame = NSRect(x: padX + contentW - 56, y: y, width: 56, height: 18)

        y -= 4 + 22
        iconSizeSlider.frame = NSRect(x: padX, y: y, width: contentW, height: 22)

        y -= 10
        dividerAfterIconSize.frame = NSRect(x: padX, y: y, width: contentW, height: dividerH)

        y -= 8 + 18
        columnsHeadingLabel.frame = NSRect(x: padX, y: y, width: contentW, height: 18)

        let colGap: CGFloat = 10
        let colW = floor((contentW - colGap) / 2)
        let checkRowH: CGFloat = 24
        for idx in stride(from: 0, to: columnCheckBoxes.count, by: 2) {
            y -= 2 + checkRowH
            columnCheckBoxes[idx].checkBox.frame = NSRect(x: padX, y: y, width: colW, height: checkRowH)
            if idx + 1 < columnCheckBoxes.count {
                columnCheckBoxes[idx + 1].checkBox.frame = NSRect(x: padX + colW + colGap, y: y, width: colW, height: checkRowH)
            }
        }

        y -= 8
        dividerAfterColumns.frame = NSRect(x: padX, y: y, width: contentW, height: dividerH)

        y -= 8 + 24
        calculateAllSizesCheckBox.frame = NSRect(x: padX, y: y, width: contentW, height: 24)

        y -= 10
        dividerBeforeFooter.frame = NSRect(x: padX, y: y, width: contentW, height: dividerH)

        let btnH: CGFloat = 28
        let btnY = max(12, y - 10 - btnH)
        let useDefW: CGFloat = 122
        let resetW = max(120, contentW - useDefW - 8)
        resetFolderButton.frame = NSRect(x: padX, y: btnY, width: resetW, height: btnH)
        useAsDefaultsButton.frame = NSRect(x: padX + resetW + 8, y: btnY, width: useDefW, height: btnH)
    }

    @objc private func iconSizeSliderChanged(_ sender: NSSlider) {
        guard !isSyncingControls, !isSearchMode else { return }
        let level = max(-2, min(4, sender.integerValue))
        iconSizeValueLabel.stringValue = Self.iconExtentText(forScaleLevel: level)
        onIconScaleLevelChanged?(level)
    }

    @objc private func resetFolderClicked() {
        guard !isSearchMode else { return }
        onResetFolderToDefaults?()
    }

    @objc private func useAsDefaultsClicked() {
        guard !isSearchMode else { return }
        onUseAsDefaults?()
    }

    private static func displayName(for pane: PaneState) -> String {
        if pane.isSearching {
            return GotooL10n.text("viewOptions.searchResultsTitle", defaultValue: "Search Results")
        }
        let url = pane.currentURL
        if url.isFileURL {
            let name = url.standardizedFileURL.lastPathComponent
            if !name.isEmpty && name != "/" {
                return name
            }
            return url.standardizedFileURL.path
        }
        return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
    }

    private static func iconExtentText(forScaleLevel level: Int) -> String {
        let px: Int
        switch max(-2, min(4, level)) {
        case -2: px = 40
        case -1: px = 46
        case 0: px = 52
        case 1: px = 68
        case 2: px = 86
        case 3: px = 106
        default: px = 128
        }
        return "\(px) pt"
    }

    // MARK: - Testing Accessors

    internal var panelForTesting: NSPanel { panel }
    internal var alwaysOpenCheckBoxForTesting: GotooCheckBox { alwaysOpenCheckBox }
    internal var viewModePopUpForTesting: GotooPopUpButton { viewModePopUp }
    internal var groupByPopUpForTesting: GotooPopUpButton { groupByPopUp }
    internal var sortKeyPopUpForTesting: GotooPopUpButton { sortKeyPopUp }
    internal var sortOrderPopUpForTesting: GotooPopUpButton { sortOrderPopUp }
    internal var iconSizeSliderForTesting: NSSlider { iconSizeSlider }
    internal var columnCheckBoxesForTesting: [String: GotooCheckBox] {
        Dictionary(uniqueKeysWithValues: columnCheckBoxes.map { ($0.id, $0.checkBox) })
    }
    internal var calculateAllSizesCheckBoxForTesting: GotooCheckBox { calculateAllSizesCheckBox }
    internal var useAsDefaultsButtonForTesting: GotooPillButton { useAsDefaultsButton }
    internal var resetFolderButtonForTesting: GotooPillButton { resetFolderButton }
    internal var folderSubtitleLabelForTesting: NSTextField { folderBadgeLabel }
    internal var dividersForTesting: [BackgroundView] {
        [dividerAfterView, dividerAfterSort, dividerAfterIconSize, dividerAfterColumns, dividerBeforeFooter]
    }
    internal var rootChromeViewForTesting: BackgroundView { rootView }
}

@MainActor
private final class ViewOptionsSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let theme = AppState.shared.resolvedTheme
        let barRect = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
        let trackRadius = barRect.height / 2
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: trackRadius, yRadius: trackRadius)
        let trackColor = isEnabled ? theme.sliderTrack : theme.sliderTrackDisabled
        trackColor.setFill()
        trackPath.fill()

        let denom = max(1e-6, maxValue - minValue)
        let fraction = max(0, min(1, CGFloat((doubleValue - minValue) / denom)))
        if fraction > 0.01 {
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: max(4, barRect.width * fraction), height: 4)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackRadius, yRadius: trackRadius)
            let fillColor = isEnabled ? theme.accent : theme.inkTertiary.withAlphaComponent(0.35)
            fillColor.setFill()
            fillPath.fill()
        }
    }

    override func drawKnob(_ knobRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let side = min(knobRect.width, knobRect.height) - 3
        let circle = NSRect(
            x: knobRect.midX - side / 2,
            y: knobRect.midY - side / 2,
            width: side,
            height: side
        )
        let path = NSBezierPath(ovalIn: circle)
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        if !isEnabled {
            theme.sliderKnobFillDisabled.setFill()
            path.fill()
            theme.sliderKnobStroke.setStroke()
            path.lineWidth = strokeW
            path.stroke()
        } else {
            theme.sliderKnobFill.setFill()
            path.fill()
            theme.sliderKnobStroke.setStroke()
            path.lineWidth = strokeW
            path.stroke()
        }
    }
}
