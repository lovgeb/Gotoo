import AppKit
import Foundation

/// Floating utility `NSPanel` for per-folder View Options (`Command-J`).
@MainActor
public final class ViewOptionsPanelController: NSObject, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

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
    internal var announcementService: AccessibilityAnnouncementService = .shared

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
            styleMask: [.titled, .closable, .utilityWindow, .resizable],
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
        registerForThemeUpdates()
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
        rebuildKeyViewLoop()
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
        let snapshot = panel.takeSavedHostFocusSnapshot()
        panel.restoreHostFocus(from: snapshot)
        onVisibilityChanged?(false)
    }

    public func windowDidResize(_ notification: Notification) {
        layoutControls()
    }

    public func sync(pane: PaneState?, settings: UserSettings) {
        isSyncingControls = true
        defer { isSyncingControls = false }

        let wasSearchMode = isSearchMode

        guard let pane else {
            trackedDirectoryURL = nil
            isSearchMode = false
            panel.title = GotooL10n.text("viewOptions.windowTitle", defaultValue: "View Options")
            folderBadgeLabel.stringValue = ""
            searchNoticeLabel.isHidden = true
            setEditableControlsEnabled(false, canReset: false)
            layoutControls()
            rebuildKeyViewLoop()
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
        let extentText = Self.iconExtentText(forScaleLevel: effectiveIconScale)
        iconSizeValueLabel.stringValue = extentText
        iconSizeSlider.setAccessibilityValueDescription(extentText)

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
        updatePanelGeometryForCurrentScale(allowShrink: false)
        layoutControls()
        rebuildKeyViewLoop()

        if !wasSearchMode && isSearchMode && isVisible {
            announcementService.announce(
                searchNoticeLabel.stringValue,
                priority: .medium,
                channel: .status,
                element: panel
            )
        }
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

        applyTextScale()
    }

    public func applyTextScale() {
        let labelFont = DesignTokens.fontSmall(12)
        let metaFont = DesignTokens.fontSmall(11)
        let headingFont = DesignTokens.fontMedium(11.5)
        let buttonFont = DesignTokens.fontMedium(11)

        folderBadgeLabel.font = metaFont
        searchNoticeLabel.font = metaFont
        for label in [viewModeLabel, groupByLabel, sortKeyLabel, sortOrderLabel, iconSizeLabel] {
            label.font = labelFont
        }
        iconSizeValueLabel.font = DesignTokens.fontMonoDigits(11)
        columnsHeadingLabel.font = headingFont

        alwaysOpenCheckBox.titleFont = labelFont
        alwaysOpenCheckBox.applyTextScale()
        calculateAllSizesCheckBox.titleFont = labelFont
        calculateAllSizesCheckBox.applyTextScale()
        for (_, cb) in columnCheckBoxes {
            cb.titleFont = labelFont
            cb.applyTextScale()
        }
        for popup in [viewModePopUp, groupByPopUp, sortKeyPopUp, sortOrderPopUp] {
            popup.applyTextScale()
        }

        resetFolderButton.font = buttonFont
        useAsDefaultsButton.font = buttonFont
        resetFolderButton.invalidateIntrinsicContentSize()
        useAsDefaultsButton.invalidateIntrinsicContentSize()

        updatePanelGeometryForCurrentScale(allowShrink: true)
        layoutControls()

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
        GotooAccessibilityHelpers.associateLabel(viewModeLabel, with: viewModePopUp)

        groupByLabel.font = labelFont
        groupByLabel.stringValue = GotooL10n.text("viewOptions.groupBy", defaultValue: "Group By")
        groupByPopUp.setCases(GroupByKey.allCases, selected: .none, title: { $0.localizedTitle })
        groupByPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode, let grp = GroupByKey.allCases[safe: idx] else { return }
            self.onGroupByChanged?(grp)
        }
        GotooAccessibilityHelpers.associateLabel(groupByLabel, with: groupByPopUp)

        sortKeyLabel.font = labelFont
        sortKeyLabel.stringValue = GotooL10n.text("viewOptions.sortBy", defaultValue: "Sort By")
        sortKeyPopUp.setCases(SortKey.allCases, selected: .name, title: { $0.localizedTitle })
        sortKeyPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode, let key = SortKey.allCases[safe: idx] else { return }
            self.onSortKeyChanged?(key)
        }
        GotooAccessibilityHelpers.associateLabel(sortKeyLabel, with: sortKeyPopUp)

        sortOrderLabel.font = labelFont
        sortOrderLabel.stringValue = GotooL10n.text("viewOptions.sortOrder", defaultValue: "Sort Order")
        sortOrderPopUp.onSelect = { [weak self] idx, _ in
            guard let self, !self.isSyncingControls, !self.isSearchMode else { return }
            self.onSortAscendingChanged?(idx == 0)
        }
        GotooAccessibilityHelpers.associateLabel(sortOrderLabel, with: sortOrderPopUp)

        iconSizeLabel.font = labelFont
        iconSizeLabel.stringValue = GotooL10n.text("viewOptions.iconSize", defaultValue: "Icon Size")
        let initialExtentText = Self.iconExtentText(forScaleLevel: 0)
        iconSizeValueLabel.font = DesignTokens.fontMonoDigits(11)
        iconSizeValueLabel.stringValue = initialExtentText

        iconSizeSlider.cell = ViewOptionsSliderCell()
        iconSizeSlider.focusRingType = .none
        iconSizeSlider.minValue = -2
        iconSizeSlider.maxValue = 4
        iconSizeSlider.integerValue = 0
        iconSizeSlider.numberOfTickMarks = 7
        iconSizeSlider.allowsTickMarkValuesOnly = true
        iconSizeSlider.isContinuous = true
        iconSizeSlider.target = self
        iconSizeSlider.action = #selector(iconSizeSliderChanged(_:))
        GotooAccessibilityHelpers.associateLabel(iconSizeLabel, with: iconSizeSlider)
        iconSizeSlider.setAccessibilityValueDescription(initialExtentText)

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
            ]
            + columnCheckBoxes.map(\.checkBox)
            + [
                dividerAfterColumns,
                calculateAllSizesCheckBox,
                dividerBeforeFooter,
                resetFolderButton,
                useAsDefaultsButton,
            ]

        for v in allViews {
            rootView.addSubview(v)
        }
        rebuildKeyViewLoop()
    }

    @discardableResult
    private func rebuildKeyViewLoop() -> [NSView] {
        GotooKeyViewLoop.rebuild(
            in: panel,
            orderedRoots: [rootView],
            preferredInitialFirstResponder: alwaysOpenCheckBox
        )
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

    private struct LayoutMetrics {
        let padX: CGFloat
        let topPad: CGFloat
        let bottomPad: CGFloat
        let badgeH: CGFloat
        let searchNoticeH: CGFloat
        let searchNoticeStep: CGFloat
        let rowH: CGFloat
        let checkRowH: CGFloat
        let headingH: CGFloat
        let sliderH: CGFloat
        let btnH: CGFloat
        let labelW: CGFloat
        let valueW: CGFloat
        let minPopupW: CGFloat
        let colGap: CGFloat
        let useDefW: CGFloat
        let minResetW: CGFloat
        let gapXS: CGFloat
        let gapS: CGFloat
        let gapM: CGFloat
        let gapL: CGFloat
        let gapXL: CGFloat

        @MainActor
        static func current() -> LayoutMetrics {
            LayoutMetrics(
                padX: DesignTokens.scaledDimension(14),
                topPad: DesignTokens.scaledDimension(12),
                bottomPad: DesignTokens.scaledDimension(12),
                badgeH: DesignTokens.scaledRowHeight(16),
                searchNoticeH: DesignTokens.scaledRowHeight(15),
                searchNoticeStep: DesignTokens.scaledRowHeight(16),
                rowH: max(DesignTokens.minPointerTarget, DesignTokens.scaledRowHeight(26)),
                checkRowH: max(DesignTokens.minPointerTarget, DesignTokens.scaledRowHeight(24)),
                headingH: DesignTokens.scaledRowHeight(18),
                sliderH: max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24)),
                btnH: max(DesignTokens.minPointerTarget, DesignTokens.scaledRowHeight(28)),
                labelW: DesignTokens.scaledDimension(86),
                valueW: DesignTokens.scaledDimension(56),
                minPopupW: DesignTokens.scaledDimension(100),
                colGap: DesignTokens.scaledDimension(10),
                useDefW: DesignTokens.scaledDimension(122),
                minResetW: DesignTokens.scaledDimension(120),
                gapXS: DesignTokens.scaledDimension(2),
                gapS: DesignTokens.scaledDimension(4),
                gapM: DesignTokens.scaledDimension(6),
                gapL: DesignTokens.scaledDimension(8),
                gapXL: DesignTokens.scaledDimension(10)
            )
        }
    }

    private func requiredContentSize(includeSearchNotice: Bool) -> NSSize {
        let m = LayoutMetrics.current()
        let columnRows = (columnCheckBoxes.count + 1) / 2
        let minWidth = max(
            DesignTokens.scaledDimension(Self.panelWidth),
            m.padX * 2 + max(m.labelW + m.gapL + m.minPopupW, m.minResetW + m.gapL + m.useDefW)
        )
        var totalH = m.topPad
        totalH += m.badgeH
        if includeSearchNotice {
            totalH += m.searchNoticeStep
        }
        totalH += m.gapM + m.checkRowH
        totalH += m.gapM + m.rowH
        totalH += m.gapXL
        totalH += m.gapXL + m.rowH
        totalH += m.gapM + m.rowH
        totalH += m.gapM + m.rowH
        totalH += m.gapXL
        totalH += m.gapL + m.headingH
        totalH += m.gapS + m.sliderH
        totalH += m.gapXL
        totalH += m.gapL + m.headingH
        totalH += CGFloat(columnRows) * (m.gapXS + m.checkRowH)
        totalH += m.gapL
        totalH += m.gapL + m.checkRowH
        totalH += m.gapXL
        totalH += m.gapXL + m.btnH + m.bottomPad
        let minHeight = max(DesignTokens.scaledDimension(Self.panelHeight), totalH)
        return NSSize(width: minWidth, height: minHeight)
    }

    private func updatePanelGeometryForCurrentScale(allowShrink: Bool) {
        let desiredContentSize = requiredContentSize(includeSearchNotice: !searchNoticeLabel.isHidden)
        let visibleFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let clampedContentSize: NSSize
        if let visible = visibleFrame {
            let sampleFrame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: desiredContentSize))
            let chromeW = max(0, sampleFrame.width - desiredContentSize.width)
            let chromeH = max(0, sampleFrame.height - desiredContentSize.height)
            let maxContentW = max(Self.panelWidth, visible.width - chromeW - 24)
            let maxContentH = max(Self.panelHeight, visible.height - chromeH - 24)
            clampedContentSize = NSSize(
                width: min(desiredContentSize.width, maxContentW),
                height: min(desiredContentSize.height, maxContentH)
            )
        } else {
            clampedContentSize = desiredContentSize
        }

        panel.contentMinSize = clampedContentSize

        let currentContentSize = panel.contentRect(forFrameRect: panel.frame).size
        let targetContentSize: NSSize
        if allowShrink {
            targetContentSize = clampedContentSize
        } else {
            targetContentSize = NSSize(
                width: max(currentContentSize.width, clampedContentSize.width),
                height: max(currentContentSize.height, clampedContentSize.height)
            )
        }

        let needsResize =
            abs(currentContentSize.width - targetContentSize.width) > 0.5
            || abs(currentContentSize.height - targetContentSize.height) > 0.5
        guard needsResize else { return }

        let targetFrameSize = panel.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize)).size
        var newFrame = panel.frame
        let oldTopY = newFrame.maxY
        newFrame.size = targetFrameSize
        newFrame.origin.y = oldTopY - newFrame.height
        if let visible = visibleFrame {
            newFrame.origin.x = max(visible.minX + 12, min(visible.maxX - newFrame.width - 12, newFrame.origin.x))
            newFrame.origin.y = max(visible.minY + 12, min(visible.maxY - newFrame.height - 12, newFrame.origin.y))
        }
        panel.setFrame(newFrame, display: panel.isVisible)
    }

    private func layoutControls() {
        let m = LayoutMetrics.current()
        let fallbackSize = requiredContentSize(includeSearchNotice: !searchNoticeLabel.isHidden)
        let width = rootView.bounds.width > 0 ? rootView.bounds.width : fallbackSize.width
        let height = rootView.bounds.height > 0 ? rootView.bounds.height : fallbackSize.height
        let contentW = max(m.minPopupW, width - m.padX * 2)
        let dividerH: CGFloat = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let popupX = m.padX + m.labelW + m.gapL
        let popupW = max(m.minPopupW, contentW - m.labelW - m.gapL)

        var y = height - m.topPad

        y -= m.badgeH
        folderBadgeLabel.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.badgeH)

        if !searchNoticeLabel.isHidden {
            y -= m.searchNoticeStep
            searchNoticeLabel.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.searchNoticeH)
        } else {
            searchNoticeLabel.frame = .zero
        }

        y -= m.gapM + m.checkRowH
        alwaysOpenCheckBox.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.checkRowH)

        y -= m.gapM + m.rowH
        viewModeLabel.frame = NSRect(x: m.padX, y: y, width: m.labelW, height: m.rowH)
        viewModePopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: m.rowH)

        y -= m.gapXL
        dividerAfterView.frame = NSRect(x: m.padX, y: y, width: contentW, height: dividerH)

        y -= m.gapXL + m.rowH
        groupByLabel.frame = NSRect(x: m.padX, y: y, width: m.labelW, height: m.rowH)
        groupByPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: m.rowH)

        y -= m.gapM + m.rowH
        sortKeyLabel.frame = NSRect(x: m.padX, y: y, width: m.labelW, height: m.rowH)
        sortKeyPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: m.rowH)

        y -= m.gapM + m.rowH
        sortOrderLabel.frame = NSRect(x: m.padX, y: y, width: m.labelW, height: m.rowH)
        sortOrderPopUp.frame = NSRect(x: popupX, y: y, width: popupW, height: m.rowH)

        y -= m.gapXL
        dividerAfterSort.frame = NSRect(x: m.padX, y: y, width: contentW, height: dividerH)

        y -= m.gapL + m.headingH
        iconSizeLabel.frame = NSRect(x: m.padX, y: y, width: max(0, contentW - m.valueW), height: m.headingH)
        iconSizeValueLabel.frame = NSRect(x: m.padX + max(0, contentW - m.valueW), y: y, width: m.valueW, height: m.headingH)

        y -= m.gapS + m.sliderH
        iconSizeSlider.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.sliderH)

        y -= m.gapXL
        dividerAfterIconSize.frame = NSRect(x: m.padX, y: y, width: contentW, height: dividerH)

        y -= m.gapL + m.headingH
        columnsHeadingLabel.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.headingH)

        let colW = floor((contentW - m.colGap) / 2)
        for idx in stride(from: 0, to: columnCheckBoxes.count, by: 2) {
            y -= m.gapXS + m.checkRowH
            columnCheckBoxes[idx].checkBox.frame = NSRect(x: m.padX, y: y, width: colW, height: m.checkRowH)
            if idx + 1 < columnCheckBoxes.count {
                columnCheckBoxes[idx + 1].checkBox.frame = NSRect(x: m.padX + colW + m.colGap, y: y, width: colW, height: m.checkRowH)
            }
        }

        y -= m.gapL
        dividerAfterColumns.frame = NSRect(x: m.padX, y: y, width: contentW, height: dividerH)

        y -= m.gapL + m.checkRowH
        calculateAllSizesCheckBox.frame = NSRect(x: m.padX, y: y, width: contentW, height: m.checkRowH)

        y -= m.gapXL
        dividerBeforeFooter.frame = NSRect(x: m.padX, y: y, width: contentW, height: dividerH)

        let btnY = max(m.bottomPad, y - m.gapXL - m.btnH)
        let resetW = max(m.minResetW, contentW - m.useDefW - m.gapL)
        let actualUseDefW = max(0, contentW - resetW - m.gapL)
        resetFolderButton.frame = NSRect(x: m.padX, y: btnY, width: resetW, height: m.btnH)
        useAsDefaultsButton.frame = NSRect(x: m.padX + resetW + m.gapL, y: btnY, width: actualUseDefW, height: m.btnH)
    }

    @objc private func iconSizeSliderChanged(_ sender: NSSlider) {
        guard !isSyncingControls, !isSearchMode else { return }
        let level = max(-2, min(4, sender.integerValue))
        let extentText = Self.iconExtentText(forScaleLevel: level)
        iconSizeValueLabel.stringValue = extentText
        iconSizeSlider.setAccessibilityValueDescription(extentText)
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
    internal var searchNoticeLabelForTesting: NSTextField { searchNoticeLabel }
    internal var viewModeLabelForTesting: NSTextField { viewModeLabel }
    internal var groupByLabelForTesting: NSTextField { groupByLabel }
    internal var sortKeyLabelForTesting: NSTextField { sortKeyLabel }
    internal var sortOrderLabelForTesting: NSTextField { sortOrderLabel }
    internal var iconSizeLabelForTesting: NSTextField { iconSizeLabel }
    internal var orderedColumnCheckBoxesForTesting: [GotooCheckBox] { columnCheckBoxes.map(\.checkBox) }
    internal var sliderDrawsFocusRingForTesting: Bool {
        (iconSizeSlider.cell as? ViewOptionsSliderCell)?.shouldDrawFocusRing == true
    }
    internal var dividersForTesting: [BackgroundView] {
        [dividerAfterView, dividerAfterSort, dividerAfterIconSize, dividerAfterColumns, dividerBeforeFooter]
    }
    internal var rootChromeViewForTesting: BackgroundView { rootView }
}

@MainActor
private final class ViewOptionsSliderCell: NSSliderCell {
    var shouldDrawFocusRing: Bool {
        guard isEnabled,
            let slider = controlView,
            let window = slider.window,
            window.isKeyWindow,
            window.firstResponder === slider
        else {
            return false
        }
        return true
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame, in: controlView)
        guard shouldDrawFocusRing else { return }
        let focusRect = cellFrame.insetBy(dx: 1, dy: 1)
        guard focusRect.width > 1, focusRect.height > 1 else { return }
        let theme = AppState.shared.resolvedTheme
        let radius = min(DesignTokens.radiusControl, focusRect.height / 2)
        let focusPath = NSBezierPath(roundedRect: focusRect, xRadius: radius, yRadius: radius)
        theme.accent.setStroke()
        focusPath.lineWidth = 1.5
        focusPath.stroke()
    }

    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint, in controlView: NSView, mouseIsUp flag: Bool) {
        super.stopTracking(last: lastPoint, current: stopPoint, in: controlView, mouseIsUp: flag)
        controlView.needsDisplay = true
    }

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
