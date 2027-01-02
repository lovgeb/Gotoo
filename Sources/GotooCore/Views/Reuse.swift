import AppKit
import CoreText
import QuartzCore

/// AppKit 复用辅助：绝不强解包或触发跨类型强转。
@MainActor
public enum Reuse {
    public static func cell<T: NSTableCellView>(_ table: NSTableView, _ type: T.Type) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = table.makeView(withIdentifier: id, owner: nil) as? T {
            return v
        }
        let v = T(frame: .zero)
        v.identifier = id
        return v
    }

    public static func row<T: NSTableRowView>(_ table: NSTableView, _ type: T.Type) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = table.makeView(withIdentifier: id, owner: nil) as? T {
            return v
        }
        let v = T(frame: .zero)
        v.identifier = id
        return v
    }

    public static func item<T: NSCollectionViewItem>(_ view: NSCollectionView, _ type: T.Type, at indexPath: IndexPath) -> T {
        let id = NSUserInterfaceItemIdentifier(String(describing: type))
        if let v = view.makeItem(withIdentifier: id, for: indexPath) as? T {
            return v
        }
        let v = T()
        v.identifier = id
        return v
    }
}

/// 可配置背景色、圆角与描边的轻量自绘容器（用于卡片、图标项、状态条、分割线）。
public class BackgroundView: NSView {

    public var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    public var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    public var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    public var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    public var ignoresHitTest: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        ignoresHitTest ? nil : super.hitTest(point)
    }

    public override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            if cornerRadius > 0 {
                NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            } else {
                bounds.fill()
            }
        }
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path =
                cornerRadius > 0
                ? NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
                : NSBezierPath(rect: rect)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

/// 极细分隔线（0.5pt 实线）。
public final class HairlineView: NSView {
    public var lineColor: NSColor = AppState.shared.resolvedTheme.hairline { didSet { needsDisplay = true } }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func draw(_ dirtyRect: NSRect) {
        lineColor.setFill()
        bounds.fill()
    }
}

/// 顶左原点（翻转坐标系）的轻量容器视图，用于滚动文档视图与自顶向下布局宿主。
@MainActor
internal final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 键盘提示胶囊（如 Command Palette 右侧的 ⌘D / ⇧⌘P）。
@MainActor
public final class ShortcutBadgeView: NSView, TextScaleResponsive {
    private let label = NSTextField(labelWithString: "")

    public var isHighlighted: Bool = false {
        didSet {
            if isHighlighted != oldValue {
                needsDisplay = true
            }
        }
    }

    public var text: String = "" {
        didSet {
            label.stringValue = text
            isHidden = text.isEmpty
            needsDisplay = true
            invalidateIntrinsicContentSize()
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let cell = VerticallyCenteredTextFieldCell(textCell: "")
        cell.isEditable = false
        cell.isSelectable = false
        cell.isBezeled = false
        cell.drawsBackground = false
        label.cell = cell
        label.font = DesignTokens.fontMonoDigits(10, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        let s = label.intrinsicContentSize
        let font = label.font ?? DesignTokens.fontMonoDigits(10, weight: .medium)
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 18
            : max(DesignTokens.scaledDimension(18), max(ceil(s.height), lineH) + 4)
        return NSSize(width: max(22, ceil(s.width) + 12), height: h)
    }

    public func applyTheme() {
        applyTextScale()
    }

    public func applyTextScale() {
        label.font = DesignTokens.fontMonoDigits(10, weight: .medium)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
        if isHighlighted {
            label.textColor = theme.inkPrimary
            theme.inkPrimary.withAlphaComponent(theme.isDark ? 0.16 : 0.09).setFill()
            path.fill()
            theme.inkPrimary.withAlphaComponent(theme.isDark ? 0.22 : 0.14).setStroke()
        } else {
            label.textColor = theme.inkSecondary
            theme.controlBg.setFill()
            path.fill()
            theme.hairline.setStroke()
        }
        path.lineWidth = 0.5
        path.stroke()
    }
}

/// 空文件夹 / 无匹配结果占位视图。
@MainActor
public final class EmptyFolderView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(14),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private let subLabel = NSTextField(wrappingLabelWithString: "")
    private let actionsStack = NSStackView()
    private var actionButtons: [GotooPillButton] = []
    private var currentActions: [PaneEmptyAction] = []

    public var onAction: ((PaneEmptyAction) -> Void)?
    public private(set) var currentState: PaneEmptyState?

    public var displayedTitle: String { titleLabel.stringValue }
    public var displayedActions: [PaneEmptyAction] { currentActions }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        updateSymbolImage("folder")

        titleLabel.stringValue = GotooL10n.text("emptyState.emptyFolder.title", defaultValue: "This Folder Is Empty")
        subLabel.stringValue = GotooL10n.text(
            "emptyState.emptyFolder.subtitle",
            defaultValue: "Create a folder or file, or drag items here to get started."
        )
        subLabel.font = DesignTokens.fontSmall(11.5)
        subLabel.alignment = .center
        subLabel.lineBreakMode = .byWordWrapping
        subLabel.maximumNumberOfLines = 0

        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.distribution = .gravityAreas
        actionsStack.spacing = 8
        actionsStack.isHidden = true

        for v: NSView in [iconView, titleLabel, subLabel, actionsStack] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -34),
            iconView.widthAnchor.constraint(equalToConstant: 42),
            iconView.heightAnchor.constraint(equalToConstant: 42),
            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 10),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            subLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            subLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            actionsStack.topAnchor.constraint(equalTo: subLabel.bottomAnchor, constant: 14),
            actionsStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            actionsStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            actionsStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01, !actionsStack.isHidden, !actionButtons.isEmpty else {
            return nil
        }
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint) else { return nil }
        let pointInStack = convert(localPoint, to: actionsStack)
        for button in actionButtons where !button.isHidden {
            if button.frame.contains(pointInStack) {
                return button.hitTest(pointInStack) ?? button
            }
        }
        return nil
    }

    public func configure(state: PaneEmptyState) {
        if currentState == state {
            return
        }
        currentState = state
        updateSymbolImage(state.symbolName)
        titleLabel.stringValue = state.title
        subLabel.stringValue = state.subtitle
        setAccessibilityLabel(state.accessibilityLabel)
        rebuildActionButtons(for: state.actions)
        applyTheme()
        needsLayout = true
    }

    public func setTitle(_ title: String, subtitle: String) {
        currentState = nil
        updateSymbolImage("folder")
        titleLabel.stringValue = title
        subLabel.stringValue = subtitle
        setAccessibilityLabel("\(title). \(subtitle)")
        rebuildActionButtons(for: [])
        applyTheme()
        needsLayout = true
    }

    public func actionButton(for action: PaneEmptyAction) -> GotooPillButton? {
        guard let idx = currentActions.firstIndex(of: action) else { return nil }
        return actionButtons[safe: idx]
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconView.contentTintColor = theme.inkTertiary
        titleLabel.textColor = theme.inkSecondary
        subLabel.textColor = theme.inkTertiary
        for button in actionButtons {
            button.needsDisplay = true
        }
    }

    private func updateSymbolImage(_ symbolName: String) {
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
    }

    private func rebuildActionButtons(for actions: [PaneEmptyAction]) {
        currentActions = actions
        for button in actionButtons {
            actionsStack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        actionButtons.removeAll(keepingCapacity: true)

        guard !actions.isEmpty else {
            actionsStack.isHidden = true
            return
        }

        for (idx, action) in actions.enumerated() {
            let button = GotooPillButton(frame: .zero)
            button.title = action.title
            button.symbolName = action.symbolName
            button.symbolPointSize = 11.5
            button.style = action.isPrimary ? .accent : .neutral
            button.font = DesignTokens.fontMedium(11.5)
            button.horizontalPadding = 11
            button.verticalPadding = 5
            button.toolTip = action.tooltipText
            button.setAccessibilityLabel(action.accessibilityDescription)
            button.tag = idx
            button.target = self
            button.action = #selector(handleActionButton(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
            actionsStack.addArrangedSubview(button)
            actionButtons.append(button)
        }
        actionsStack.isHidden = false
    }

    @objc private func handleActionButton(_ sender: GotooPillButton) {
        guard let action = currentActions[safe: sender.tag] else { return }
        onAction?(action)
    }
}

/// 原生悬浮行内重命名编辑器（用于图标网格与 Miller 分栏视图的就地重命名）。
@MainActor
public final class InlineRenameOverlayField: NSTextField, NSTextFieldDelegate {

    private var originalName: String = ""
    private var finishCallback: ((String?) -> Void)?
    public var onTextChanged: ((String) -> Void)?
    public var onFormatCycle: ((Int) -> Bool)?

    nonisolated public static func stemSelectionRange(for name: String, isDirectory: Bool) -> NSRange {
        let ns = name as NSString
        if !isDirectory && !ns.pathExtension.isEmpty {
            let stem = ns.deletingPathExtension
            return NSRange(location: 0, length: max(0, stem.utf16.count))
        }
        return NSRange(location: 0, length: ns.length)
    }

    public func begin(
        entry: FileEntry,
        multiLineCentered: Bool,
        font: NSFont,
        onFinish: @escaping (String?) -> Void
    ) {
        originalName = entry.name
        finishCallback = onFinish
        stringValue = entry.name
        self.font = font
        isEditable = true
        isSelectable = true
        isBezeled = false
        focusRingType = .none
        drawsBackground = true
        let theme = AppState.shared.resolvedTheme
        backgroundColor = theme.surfaceRaised
        textColor = theme.inkPrimary
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusMicro
        layer?.borderWidth = 1.5
        layer?.borderColor = theme.accent.cgColor

        if multiLineCentered {
            alignment = .center
            usesSingleLineMode = false
            maximumNumberOfLines = 2
            lineBreakMode = .byWordWrapping
        } else {
            alignment = .left
            usesSingleLineMode = true
            lineBreakMode = .byTruncatingMiddle
        }

        delegate = self
        window?.makeFirstResponder(self)
        if let editor = currentEditor() {
            editor.selectedRange = Self.stemSelectionRange(for: entry.name, isDirectory: entry.isDirectory)
        }
    }

    public func applyFormatPreset(_ preset: NewFileFormatPreset) {
        guard isEditable else { return }
        let currentText = (currentEditor() as? NSTextView)?.string ?? stringValue
        let (updated, stemRange) = NewFileFormatPreset.applying(preset, to: currentText)
        if let editor = currentEditor() as? NSTextView {
            editor.string = updated
            editor.selectedRange = stemRange
        } else {
            stringValue = updated
        }
        onTextChanged?(updated)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            complete(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            complete(commit: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if onFormatCycle?(1) == true {
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            if onFormatCycle?(-1) == true {
                return true
            }
        }
        return false
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard isEditable else { return }
        onTextChanged?(stringValue)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        complete(commit: true)
    }

    private func complete(commit: Bool) {
        guard let callback = finishCallback else { return }
        finishCallback = nil
        onTextChanged = nil
        onFormatCycle = nil
        isEditable = false
        let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if commit && !trimmed.isEmpty && trimmed != originalName {
            callback(trimmed)
        } else {
            callback(nil)
        }
    }
}

/// 不抢占焦点的行内新建文件格式选择条（展示 Text / Markdown / Rich Text / HTML / JSON / CSV 快捷胶囊）。
@MainActor
public final class InlineNewFileFormatBar: NSView, TextScaleResponsive {

    public static let barHeight: CGFloat = 30
    public static let chipHeight: CGFloat = 22
    public static let horizontalPadding: CGFloat = 5
    public static let chipSpacing: CGFloat = 4

    public var onSelectPreset: ((NewFileFormatPreset) -> Void)?

    public var selectedPreset: NewFileFormatPreset? {
        didSet {
            guard oldValue != selectedPreset else { return }
            syncChipSelection()
            NSAccessibility.post(element: self, notification: .valueChanged)
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
    }

    private var chips: [InlineNewFileFormatChipView] = []
    private var typographyTier: TypographyTier = .standard

    public override var acceptsFirstResponder: Bool { false }
    public override var needsPanelToBecomeKey: Bool { false }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusControl
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(
            GotooL10n.text("newFile.formatBar.accessibilityLabel", defaultValue: "File format")
        )

        for preset in NewFileFormatPreset.allCases {
            let chip = InlineNewFileFormatChipView(preset: preset)
            chip.onSelect = { [weak self] selected in
                self?.selectedPreset = selected
                self?.onSelectPreset?(selected)
            }
            addSubview(chip)
            chips.append(chip)
        }
        applyTheme()
        syncChipSelection()
    }

    public override func accessibilityValue() -> Any? {
        selectedPreset?.localizedTitle
    }

    public override func accessibilityChildren() -> [Any]? {
        chips
    }

    public func stepPreset(delta: Int) {
        let all = NewFileFormatPreset.allCases
        guard !all.isEmpty, delta != 0 else { return }
        let next: NewFileFormatPreset
        if let current = selectedPreset, let idx = all.firstIndex(of: current) {
            let count = all.count
            let nextIndex = ((idx + delta) % count + count) % count
            next = all[nextIndex]
        } else {
            next = delta > 0 ? all[0] : all[all.count - 1]
        }
        selectedPreset = next
        onSelectPreset?(next)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        // Absorb clicks on padding so the underlying browser view does not steal focus from the rename field.
    }

    private var resolvedChipHeight: CGFloat {
        let chipFont = resolvedChipFont()
        let lineHeight = ceil(chipFont.ascender - chipFont.descender)
        let scaledBase = DesignTokens.scaledDimension(Self.chipHeight)
        return DesignTokens.activeTextScale <= 1.0 ? Self.chipHeight : max(scaledBase, lineHeight + 8)
    }

    private var resolvedBarHeight: CGFloat {
        let verticalPadding = DesignTokens.scaledDimension(Self.barHeight - Self.chipHeight)
        let scaledBase = DesignTokens.scaledDimension(Self.barHeight)
        return DesignTokens.activeTextScale <= 1.0 ? Self.barHeight : max(scaledBase, resolvedChipHeight + verticalPadding)
    }

    public var preferredSize: NSSize {
        let totalChipsWidth = chips.reduce(CGFloat(0)) { $0 + $1.preferredWidth }
        let totalSpacing = CGFloat(max(0, chips.count - 1)) * Self.chipSpacing
        let width = totalChipsWidth + totalSpacing + Self.horizontalPadding * 2
        return NSSize(width: ceil(width), height: resolvedBarHeight)
    }

    public func applyTextScale() {
        let chipFont = resolvedChipFont()
        for chip in chips {
            chip.chipFont = chipFont
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let chipFont = resolvedChipFont()
        for chip in chips {
            chip.chipFont = chipFont
        }
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let chipFont = resolvedChipFont()
        for chip in chips {
            chip.chipFont = chipFont
            chip.needsDisplay = true
        }
        layer?.backgroundColor = theme.surfaceRaised.cgColor
        layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.withAlphaComponent(theme.isDark ? 0.36 : 0.14).cgColor
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let availableWidth = max(0, bounds.width - Self.horizontalPadding * 2)
        let preferredChipsWidth = chips.reduce(CGFloat(0)) { $0 + $1.preferredWidth }
        let totalSpacing = CGFloat(max(0, chips.count - 1)) * Self.chipSpacing
        let scale: CGFloat
        if preferredChipsWidth + totalSpacing > availableWidth, preferredChipsWidth > 0 {
            scale = max(0.5, (availableWidth - totalSpacing) / preferredChipsWidth)
        } else {
            scale = 1.0
        }
        let chipH = resolvedChipHeight
        var x = Self.horizontalPadding
        let y = floor((bounds.height - chipH) / 2)
        for chip in chips {
            let w = floor(chip.preferredWidth * scale)
            chip.frame = NSRect(x: x, y: y, width: w, height: chipH)
            x += w + Self.chipSpacing
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let strokeWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let inset = strokeWidth / 2
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            xRadius: DesignTokens.radiusControl,
            yRadius: DesignTokens.radiusControl
        )
        theme.surfaceRaised.setFill()
        path.fill()
        (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).setStroke()
        path.lineWidth = strokeWidth
        path.stroke()
    }

    /// 计算格式选择条在非翻转坐标系（`FileBrowserView`）中的锚定位置：默认紧贴重命名输入框下方，靠近底边时自动翻转至上方。
    public static func resolvedFrame(
        anchorRect: NSRect,
        containerBounds: NSRect,
        barSize: NSSize,
        spacing: CGFloat = 4,
        margin: CGFloat = 6
    ) -> NSRect {
        let maxWidth = max(0, containerBounds.width - margin * 2)
        let width = min(barSize.width, maxWidth)
        let height = barSize.height
        let minX = containerBounds.minX + margin
        let maxX = max(minX, containerBounds.maxX - margin - width)
        let x = min(max(anchorRect.minX, minX), maxX)

        let belowY = anchorRect.minY - spacing - height
        let y: CGFloat
        if belowY >= containerBounds.minY + margin {
            y = belowY
        } else {
            let aboveY = anchorRect.maxY + spacing
            let maxY = max(containerBounds.minY + margin, containerBounds.maxY - margin - height)
            y = min(maxY, aboveY)
        }
        return NSRect(x: round(x), y: round(y), width: ceil(width), height: height)
    }

    private func syncChipSelection() {
        for chip in chips {
            chip.isSelectedChip = (chip.preset == selectedPreset)
        }
    }

    private func resolvedChipFont() -> NSFont {
        let baseSize = DesignTokens.typography(for: typographyTier).listMetaSize
        return DesignTokens.fontMedium(max(10.5, min(12.5, baseSize)))
    }

    internal var chipCountForTesting: Int { chips.count }
    internal var chipFramesForTesting: [NSRect] { chips.map(\.frame) }

    internal func chipViewForTesting(_ preset: NewFileFormatPreset) -> NSControl? {
        chips.first { $0.preset == preset }
    }

    internal func clickChipForTesting(_ preset: NewFileFormatPreset) {
        guard let chip = chips.first(where: { $0.preset == preset }) else { return }
        chip.triggerSelectionForTesting()
    }
}

@MainActor
private final class InlineNewFileFormatChipView: NSControl {

    let preset: NewFileFormatPreset
    var onSelect: ((NewFileFormatPreset) -> Void)?

    var isSelectedChip: Bool = false {
        didSet {
            guard oldValue != isSelectedChip else { return }
            setAccessibilityValue(isSelectedChip ? 1 : 0)
            needsDisplay = true
        }
    }

    var chipFont: NSFont = DesignTokens.fontMedium(11) {
        didSet { needsDisplay = true }
    }

    private var isHovered = false
    private var isPressed = false
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    init(preset: NewFileFormatPreset) {
        self.preset = preset
        super.init(frame: .zero)
        refusesFirstResponder = true
        toolTip = preset.toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(preset.toolTip)
        setAccessibilityValue(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var preferredWidth: CGFloat {
        let textWidth = ceil((preset.localizedTitle as NSString).size(withAttributes: [.font: chipFont]).width)
        let horizontalPadding = DesignTokens.scaledDimension(14)
        let minWidth = DesignTokens.scaledDimension(38)
        return max(minWidth, textWidth + horizontalPadding)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {
            removeTrackingArea(hoverArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if isPressed != inside {
            isPressed = inside
            needsDisplay = true
        }
    }

    private func activateSelection() {
        onSelect?(preset)
    }

    override func accessibilityPerformPress() -> Bool {
        activateSelection()
        return true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if isPressed {
            isPressed = false
            needsDisplay = true
        }
        if inside {
            activateSelection()
        }
    }

    func triggerSelectionForTesting() {
        activateSelection()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let strokeWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let inset = strokeWidth / 2
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            xRadius: DesignTokens.radiusMicro,
            yRadius: DesignTokens.radiusMicro
        )

        let bg: NSColor
        let border: NSColor
        let fg: NSColor
        if isSelectedChip {
            bg = theme.accentSoft
            border = theme.accent.withAlphaComponent(theme.isIncreasedContrast ? 0.85 : 0.32)
            fg = theme.accent.blendedToEnsureContrast(
                over: theme.accentSoft.composited(over: theme.surfaceRaised),
                minimumRatio: 4.5,
                target: theme.inkPrimary
            )
        } else if isPressed {
            bg = theme.controlPressed
            border = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorderHover
            fg = theme.inkPrimary
        } else if isHovered {
            bg = theme.controlHover
            border = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorderHover
            fg = theme.inkPrimary
        } else {
            bg = theme.controlBg
            border = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder
            fg = theme.inkPrimary
        }

        bg.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = strokeWidth
        path.stroke()

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: chipFont,
            .foregroundColor: fg,
        ]
        GotooTextMetrics.drawOpticallyCenteredText(
            preset.localizedTitle,
            attributes: attrs,
            in: bounds,
            alignment: .center,
            isFlipped: isFlipped,
            backingScale: scale
        )
    }
}

// MARK: - Gotoo 轻量复用控件

@MainActor
private enum VerticallyCenteredCellGeometry {
    static func configureDefaults(on cell: NSTextFieldCell) {
        cell.isEditable = true
        cell.isSelectable = true
        cell.isBordered = false
        cell.drawsBackground = false
        cell.usesSingleLineMode = false
        cell.wraps = false
        cell.isScrollable = true
    }

    static func shiftedRect(
        for rect: NSRect,
        font: NSFont?,
        lineHeight: CGFloat,
        forEditor: Bool
    ) -> NSRect {
        let activeFont = font ?? DesignTokens.fontSmall(12)
        let offset =
            forEditor
            ? GotooTextMetrics.editorOpticalCenterOffsetFromTop(for: activeFont)
            : GotooTextMetrics.inputCellOpticalCenterOffsetFromTop(for: activeFont)
        let rawTop = floor((rect.midY - offset) * 2.0 + 0.5 - 1e-6) / 2.0
        let topY = forEditor ? max(rect.origin.y, rawTop) : rawTop
        return NSRect(x: rect.origin.x, y: topY, width: rect.width, height: max(lineHeight, rect.maxY - topY))
    }

    static func alignFieldEditor(_ editor: NSText, in controlView: NSView, font: NSFont?, lineHeight: CGFloat) {
        guard controlView.bounds.height > 2,
            let tv = editor as? NSTextView
        else { return }
        let base = (controlView as? NSTextField)?.cell?.drawingRect(forBounds: controlView.bounds) ?? controlView.bounds
        let target = shiftedRect(for: base, font: font, lineHeight: lineHeight, forEditor: true)
        guard let clip = tv.superview as? NSClipView else { return }
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude)
        if tv.maxSize.width < 10_000_000 {
            tv.maxSize = NSSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude)
        }
        // Keep AppKit's healthy field editor halo/bounds intact when tv's visual origin already matches target.
        let visualOriginY = clip.frame.origin.y + (tv.frame.origin.y - clip.bounds.origin.y)
        let widthOK = tv.frame.width >= target.width - 1.0 && clip.frame.width >= target.width - 0.5
        if abs(visualOriginY - target.origin.y) <= 0.25 && abs(tv.frame.height - target.height) <= 0.5 && widthOK {
            return
        }
        tv.textContainerInset = .zero
        if abs(clip.frame.origin.x - target.origin.x) > 0.25 || abs(clip.frame.origin.y - target.origin.y) > 0.25
            || abs(clip.frame.height - target.height) > 0.25 || abs(clip.frame.width - target.width) > 0.5
        {
            clip.frame = target
        }
        let resetX: CGFloat = tv.frame.width <= clip.bounds.width + 1 ? 0 : clip.bounds.origin.x
        if abs(tv.frame.origin.y) > 0.25 || abs(tv.frame.height - target.height) > 0.25 || tv.frame.width < target.width - 0.5 {
            tv.frame = NSRect(x: 0, y: 0, width: max(target.width, tv.frame.width), height: target.height)
        }
        if abs(clip.bounds.origin.y) > 0.25 || abs(clip.bounds.origin.x - resetX) > 0.25 {
            clip.setBoundsOrigin(NSPoint(x: resetX, y: 0))
        }
    }
}

/// 单行无边框输入框垂直居中单元格，消除 AppKit 默认贴顶绘制及 `usesSingleLineMode` 引发的占位字与光标错层。
@MainActor
public final class VerticallyCenteredTextFieldCell: NSTextFieldCell {

    private var isEditingOrSelecting = false

    public override var usesSingleLineMode: Bool {
        get { false }
        set {}
    }

    public override init(textCell string: String) {
        super.init(textCell: string)
        VerticallyCenteredCellGeometry.configureDefaults(on: self)
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        VerticallyCenteredCellGeometry.configureDefaults(on: self)
    }

    fileprivate func lineHeight(forWidth width: CGFloat) -> CGFloat {
        ceil(super.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat(100_000), height: .greatestFiniteMagnitude)).height)
    }

    public static func recenterActiveFieldEditor(in textField: NSTextField) {
        guard textField.bounds.height > 2,
            let editor = textField.currentEditor()
        else { return }
        let lh: CGFloat
        if let vCell = textField.cell as? VerticallyCenteredTextFieldCell {
            lh = vCell.lineHeight(forWidth: 100_000)
        } else if let sCell = textField.cell as? VerticallyCenteredSecureTextFieldCell {
            lh = sCell.lineHeight(forWidth: 100_000)
        } else {
            lh = ceil(textField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat(100_000), height: .greatestFiniteMagnitude)).height ?? 16)
        }
        VerticallyCenteredCellGeometry.alignFieldEditor(editor, in: textField, font: textField.font, lineHeight: lh)
    }

    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let targetFrame =
            isEditingOrSelecting
            ? cellFrame
            : VerticallyCenteredCellGeometry.shiftedRect(
                for: cellFrame,
                font: font,
                lineHeight: lineHeight(forWidth: cellFrame.width),
                forEditor: false
            )
        super.drawInterior(withFrame: targetFrame, in: controlView)
    }

    public override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let base = super.drawingRect(forBounds: rect)
        let lh = lineHeight(forWidth: base.width)
        let centered = VerticallyCenteredCellGeometry.shiftedRect(
            for: base,
            font: font,
            lineHeight: lh,
            forEditor: true
        )
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: font, lineHeight: lh)
        DispatchQueue.main.async { [weak controlView, weak textObj, weak self] in
            guard let self, let controlView, let textObj else { return }
            let curBase = self.drawingRect(forBounds: controlView.bounds)
            VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: self.font, lineHeight: self.lineHeight(forWidth: curBase.width))
        }
        isEditingOrSelecting = false
    }

    public override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let base = super.drawingRect(forBounds: rect)
        let lh = lineHeight(forWidth: base.width)
        let centered = VerticallyCenteredCellGeometry.shiftedRect(
            for: base,
            font: font,
            lineHeight: lh,
            forEditor: true
        )
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: font, lineHeight: lh)
        isEditingOrSelecting = false
    }
}

/// 密码输入场景的垂直居中单元格（NSSecureTextField 必须搭配 NSSecureTextFieldCell）。
@MainActor
public final class VerticallyCenteredSecureTextFieldCell: NSSecureTextFieldCell {

    private var isEditingOrSelecting = false

    public override var usesSingleLineMode: Bool {
        get { false }
        set {}
    }

    public override init(textCell string: String) {
        super.init(textCell: string)
        VerticallyCenteredCellGeometry.configureDefaults(on: self)
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        VerticallyCenteredCellGeometry.configureDefaults(on: self)
    }

    fileprivate func lineHeight(forWidth width: CGFloat) -> CGFloat {
        ceil(super.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat(100_000), height: .greatestFiniteMagnitude)).height)
    }

    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let targetFrame =
            isEditingOrSelecting
            ? cellFrame
            : VerticallyCenteredCellGeometry.shiftedRect(
                for: cellFrame,
                font: font,
                lineHeight: lineHeight(forWidth: cellFrame.width),
                forEditor: false
            )
        super.drawInterior(withFrame: targetFrame, in: controlView)
    }

    public override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let base = super.drawingRect(forBounds: rect)
        let lh = lineHeight(forWidth: base.width)
        let centered = VerticallyCenteredCellGeometry.shiftedRect(
            for: base,
            font: font,
            lineHeight: lh,
            forEditor: true
        )
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: font, lineHeight: lh)
        DispatchQueue.main.async { [weak controlView, weak textObj, weak self] in
            guard let self, let controlView, let textObj else { return }
            let curBase = self.drawingRect(forBounds: controlView.bounds)
            VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: self.font, lineHeight: self.lineHeight(forWidth: curBase.width))
        }
        isEditingOrSelecting = false
    }

    public override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let base = super.drawingRect(forBounds: rect)
        let lh = lineHeight(forWidth: base.width)
        let centered = VerticallyCenteredCellGeometry.shiftedRect(
            for: base,
            font: font,
            lineHeight: lh,
            forEditor: true
        )
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        VerticallyCenteredCellGeometry.alignFieldEditor(textObj, in: controlView, font: font, lineHeight: lh)
        isEditingOrSelecting = false
    }
}

/// 单行无边框文本光学垂直居中单元格：基于 `GotooTextMetrics.cellOpticalCenterOffsetFromTop`
/// 对齐真实字形墨迹中心，消除任意系统/自定义字体的行框与基线偏差。
@MainActor
public final class OpticallyCenteredTextFieldCell: NSTextFieldCell {

    public var centerByInkContent: Bool = false
    private var isEditingOrSelecting = false

    public override var usesSingleLineMode: Bool {
        get { false }
        set {}
    }

    public override init(textCell string: String) {
        super.init(textCell: string)
        configureDefaults()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = false
        wraps = false
        isScrollable = false
        lineBreakMode = .byTruncatingTail
    }

    private func shiftedRect(for rect: NSRect, clampTop: Bool = false, forEditor: Bool = false) -> NSRect {
        if wraps && forEditor {
            return rect
        }
        let activeFont = self.font ?? DesignTokens.fontBody(13)
        let offset: CGFloat =
            if forEditor {
                GotooTextMetrics.editorOpticalCenterOffsetFromTop(for: activeFont)
            } else if centerByInkContent {
                GotooTextMetrics.cellOpticalCenterOffsetFromTop(for: activeFont, text: stringValue)
            } else {
                GotooTextMetrics.cellOpticalCenterOffsetFromTop(for: activeFont)
            }
        let rawTop = floor((rect.midY - offset) * 2.0 + 0.5 - 1e-6) / 2.0
        let topY = clampTop ? max(rect.origin.y, rawTop) : rawTop
        let lineH = ceil(
            super.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: max(1, rect.width), height: .greatestFiniteMagnitude)
            ).height)
        return NSRect(x: rect.origin.x, y: topY, width: rect.width, height: max(lineH, rect.maxY - topY))
    }

    internal func shiftedRectForTesting(for rect: NSRect, clampTop: Bool = false, forEditor: Bool = false) -> NSRect {
        shiftedRect(for: rect, clampTop: clampTop, forEditor: forEditor)
    }

    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let targetFrame = isEditingOrSelecting ? cellFrame : shiftedRect(for: cellFrame)
        super.drawInterior(withFrame: targetFrame, in: controlView)
    }

    public override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        let centered = shiftedRect(for: super.drawingRect(forBounds: rect), clampTop: true, forEditor: true)
        isEditingOrSelecting = true
        super.select(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        isEditingOrSelecting = false
    }

    public override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        let centered = shiftedRect(for: super.drawingRect(forBounds: rect), clampTop: true, forEditor: true)
        isEditingOrSelecting = true
        super.edit(withFrame: centered, in: controlView, editor: textObj, delegate: delegate, event: event)
        isEditingOrSelecting = false
    }
}

extension NSTextField {
    /// 创建装配了 `OpticallyCenteredTextFieldCell` 的单行只读标签，使文字在任意自定义字体下严格光学垂直居中。
    @MainActor
    public static func gotooOpticallyCenteredLabel(
        _ text: String = "",
        font: NSFont? = nil,
        textColor: NSColor? = nil,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byTruncatingTail,
        centerByInkContent: Bool = false
    ) -> NSTextField {
        let field = NSTextField(frame: .zero)
        let cell = OpticallyCenteredTextFieldCell(textCell: text)
        cell.alignment = alignment
        cell.lineBreakMode = lineBreakMode
        cell.centerByInkContent = centerByInkContent
        field.cell = cell
        field.stringValue = text
        field.alignment = alignment
        field.lineBreakMode = lineBreakMode
        field.maximumNumberOfLines = 1
        if let font {
            field.font = font
        }
        if let textColor {
            field.textColor = textColor
        }
        return field
    }
}

/// SF Symbol 实际墨迹包围盒测量与光学居中绘制辅助（消除不同字重/符号自带基线留白导致的上下跳动）。
@MainActor
public enum GotooSymbolMetrics {

    private struct CacheKey: Hashable {
        let name: String
        let pt10: Int
        let weightRaw: CGFloat
    }

    private static var cache: [CacheKey: NSRect] = [:]

    public static func configuredImage(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        if name.hasPrefix("gotoo.pane.split.") {
            return makePaneSplitSymbol(
                name: name,
                pointSize: pointSize,
                weight: weight,
                accessibilityDescription: accessibilityDescription
            )
        }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription) else {
            return nil
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return base.withSymbolConfiguration(cfg) ?? base
    }

    private static func makePaneSplitSymbol(
        name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        accessibilityDescription: String?
    ) -> NSImage? {
        let suffix = String(name.dropFirst("gotoo.pane.split.".count))
        switch suffix {
        case "1", "2v", "2h", "2x2", "1l2r", "2l1r", "1t2b", "2t1b":
            break
        default:
            return nil
        }

        let fallbackInkW = max(8, round(pointSize * 1.18))
        let fallbackInkH = max(8, round(pointSize * 0.95))
        let refInk: NSRect? = configuredImage("rectangle", pointSize: pointSize, weight: weight).flatMap { ref in
            let b = inkBounds(for: "rectangle", pointSize: pointSize, weight: weight, image: ref)
            return (b.width >= 8 && b.height >= 6) ? b : nil
        }
        let inkW = max(8, round(refInk?.width ?? fallbackInkW))
        let inkH = max(8, round(refInk?.height ?? fallbackInkH))
        let padX: CGFloat = pointSize >= 12 ? 2.0 : 1.0
        let padY: CGFloat = 1.0
        let canvasW = inkW + padX * 2
        let canvasH = inkH + padY * 2

        let weightScale: CGFloat
        if weight.rawValue >= NSFont.Weight.semibold.rawValue {
            weightScale = 1.12
        } else if weight.rawValue <= NSFont.Weight.light.rawValue {
            weightScale = 0.85
        } else {
            weightScale = 1.0
        }
        let strokeW = max(1.0, min(1.5, round(pointSize * 0.096 * 4) / 4)) * weightScale
        let cornerR = max(1.5, min(3.0, round(pointSize * 0.17 * 2) / 2))

        let img = NSImage(size: NSSize(width: canvasW, height: canvasH), flipped: false) { _ in
            let targetInkRect = NSRect(x: padX, y: padY, width: inkW, height: inkH)
            let box = targetInkRect.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)
            let midX = round(box.midX * 2) / 2
            let midY = round(box.midY * 2) / 2
            NSColor.black.setStroke()

            let outer = NSBezierPath(roundedRect: box, xRadius: cornerR, yRadius: cornerR)
            outer.lineWidth = strokeW
            outer.stroke()

            let dividers = NSBezierPath()
            dividers.lineWidth = strokeW
            // AppKit 非翻转坐标系：minY 为底部，maxY 为顶部
            switch suffix {
            case "1":
                break
            case "2v":
                dividers.move(to: NSPoint(x: midX, y: box.minY))
                dividers.line(to: NSPoint(x: midX, y: box.maxY))
            case "2h":
                dividers.move(to: NSPoint(x: box.minX, y: midY))
                dividers.line(to: NSPoint(x: box.maxX, y: midY))
            case "2x2":
                dividers.move(to: NSPoint(x: midX, y: box.minY))
                dividers.line(to: NSPoint(x: midX, y: box.maxY))
                dividers.move(to: NSPoint(x: box.minX, y: midY))
                dividers.line(to: NSPoint(x: box.maxX, y: midY))
            case "1l2r":
                // 左一右二：垂直中线 + 右半区水平中线
                dividers.move(to: NSPoint(x: midX, y: box.minY))
                dividers.line(to: NSPoint(x: midX, y: box.maxY))
                dividers.move(to: NSPoint(x: midX, y: midY))
                dividers.line(to: NSPoint(x: box.maxX, y: midY))
            case "2l1r":
                // 左二右一：垂直中线 + 左半区水平中线
                dividers.move(to: NSPoint(x: midX, y: box.minY))
                dividers.line(to: NSPoint(x: midX, y: box.maxY))
                dividers.move(to: NSPoint(x: box.minX, y: midY))
                dividers.line(to: NSPoint(x: midX, y: midY))
            case "1t2b":
                // 上一下二：水平中线 + 下半区居中竖线
                dividers.move(to: NSPoint(x: box.minX, y: midY))
                dividers.line(to: NSPoint(x: box.maxX, y: midY))
                dividers.move(to: NSPoint(x: midX, y: box.minY))
                dividers.line(to: NSPoint(x: midX, y: midY))
            case "2t1b":
                // 上二下一：水平中线 + 上半区居中竖线
                dividers.move(to: NSPoint(x: box.minX, y: midY))
                dividers.line(to: NSPoint(x: box.maxX, y: midY))
                dividers.move(to: NSPoint(x: midX, y: midY))
                dividers.line(to: NSPoint(x: midX, y: box.maxY))
            default:
                break
            }
            if !dividers.isEmpty {
                dividers.stroke()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    public static func inkBounds(
        for name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        image: NSImage
    ) -> NSRect {
        let key = CacheKey(name: name, pt10: Int(round(pointSize * 10)), weightRaw: weight.rawValue)
        if let hit = cache[key] {
            return hit
        }
        let s = image.size
        guard s.width > 0, s.height > 0 else {
            return NSRect(origin: .zero, size: s)
        }
        let scale = 2
        let pw = max(1, Int(ceil(s.width * CGFloat(scale))))
        let ph = max(1, Int(ceil(s.height * CGFloat(scale))))
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else {
            return NSRect(origin: .zero, size: s)
        }
        rep.size = s
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: s), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        var minX = pw
        var maxX = -1
        var minY = ph
        var maxY = -1
        if let data = rep.bitmapData {
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            for y in 0..<ph {
                let row = data.advanced(by: y * bpr)
                for x in 0..<pw {
                    if row[x * spp + (spp - 1)] > 60 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        let rect: NSRect
        if maxX >= minX && maxY >= minY {
            let scaleX = CGFloat(pw) / s.width
            let scaleY = CGFloat(ph) / s.height
            let l = CGFloat(minX) / scaleX
            let r = CGFloat(maxX + 1) / scaleX
            let b = s.height - CGFloat(maxY + 1) / scaleY
            let t = s.height - CGFloat(minY) / scaleY
            rect = NSRect(x: l, y: b, width: r - l, height: t - b)
        } else {
            rect = NSRect(origin: .zero, size: s)
        }
        cache[key] = rect
        return rect
    }

    public static func drawCenteredSymbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        tint: NSColor,
        in targetRect: NSRect,
        accessibilityDescription: String? = nil,
        backingScale: CGFloat = 2.0,
        isFlipped: Bool = false
    ) {
        guard
            let styled = configuredImage(
                name,
                pointSize: pointSize,
                weight: weight,
                accessibilityDescription: accessibilityDescription
            )
        else {
            return
        }
        let s = styled.size
        let ink = inkBounds(for: name, pointSize: pointSize, weight: weight, image: styled)
        let scale = GotooTextMetrics.resolvedBackingScale(fallback: backingScale)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let drawX = align(targetRect.midX - ink.midX)
        let inkMidYInView = isFlipped ? (s.height - ink.midY) : ink.midY
        let drawY = align(targetRect.midY - inkMidYInView)
        let tinted = NSImage(size: s, flipped: false) { r in
            tint.set()
            r.fill()
            styled.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        tinted.draw(in: NSRect(x: drawX, y: drawY, width: s.width, height: s.height))
    }

    public static func opticallyCenteredTemplateImage(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        canvasSize: NSSize,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return nil }
        guard configuredImage(name, pointSize: pointSize, weight: weight, accessibilityDescription: accessibilityDescription) != nil else {
            return nil
        }
        let img = NSImage(size: canvasSize, flipped: false) { bounds in
            drawCenteredSymbol(
                name,
                pointSize: pointSize,
                weight: weight,
                tint: .black,
                in: bounds,
                accessibilityDescription: accessibilityDescription,
                backingScale: 2.0,
                isFlipped: false
            )
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = accessibilityDescription
        return img
    }
}

/// 文本与「图标 + 文本」组合控件的光学对齐工具：统一测量实绘字形墨迹中心，杜绝行框留白与正反坐标系导致的 1px 偏移。
@MainActor
public enum GotooTextMetrics {

    private struct FontMetricsKey: Hashable {
        let fontName: String
        let pt10: Int
        let weightRaw: CGFloat
    }

    private struct TextMetricsKey: Hashable {
        let font: FontMetricsKey
        let text: String
    }

    private static var offsetFromTopCache: [FontMetricsKey: CGFloat] = [:]
    private static var textOffsetFromTopCache: [TextMetricsKey: CGFloat] = [:]
    private static var cellOffsetFromTopCache: [FontMetricsKey: CGFloat] = [:]
    private static var cellTextOffsetFromTopCache: [TextMetricsKey: CGFloat] = [:]
    private static var inputCellOffsetFromTopCache: [FontMetricsKey: CGFloat] = [:]
    private static var editorOffsetFromTopCache: [FontMetricsKey: CGFloat] = [:]

    private static func fontMetricsKey(for font: NSFont) -> FontMetricsKey {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weightRaw = (traits?[.weight] as? CGFloat) ?? 0
        return FontMetricsKey(
            fontName: font.fontName,
            pt10: Int(round(font.pointSize * 10)),
            weightRaw: weightRaw
        )
    }

    /// 从当前绘制上下文的设备坐标变换矩阵解析真实光栅化倍率（如离屏 `@2x` 位图为 `2.0`），
    /// 避免在 `@1x` 显示器上向 `@2x` 位图绘制时被 `window.backingScaleFactor == 1.0` 误截断为整点取整，
    /// 同时保留调用方显式要求的更高精度对齐倍率（如无窗口视图默认的 `2.0` 网格）。
    public static func resolvedBackingScale(fallback: CGFloat = 2.0) -> CGFloat {
        let base = max(1.0, fallback)
        if let cg = NSGraphicsContext.current?.cgContext {
            let unit = cg.convertToDeviceSpace(CGSize(width: 1, height: 1))
            let detected = max(abs(unit.width), abs(unit.height))
            if detected.isFinite, detected >= 1.0 {
                return min(4.0, max(base, detected))
            }
        }
        return min(4.0, base)
    }

    public static func opticalInkBounds(for text: String, attributes: [NSAttributedString.Key: Any]) -> CGRect {
        guard !text.isEmpty else { return .zero }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetImageBounds(line, nil)
        return bounds.isNull || bounds.isEmpty ? .zero : bounds
    }

    /// 测量给定字体通过 `NSString.draw(with:options:[.usesLineFragmentOrigin,.truncatesLastVisibleLine])` 绘制时，
    /// 实际墨迹视觉中心距离行框顶部（Flipped minY / Unflipped maxY）的点数，保证图标与文字共享同一条光学水平中线。
    public static func opticalCenterOffsetFromTop(for font: NSFont) -> CGFloat {
        let key = fontMetricsKey(for: font)
        if let hit = offsetFromTopCache[key] {
            return hit
        }
        let result = measureOpticalCenterOffsetFromTop(for: font, sample: "去重时间轴H0")  // l10n-ignore: CJK+Latin optical calibration sample
        offsetFromTopCache[key] = result
        return result
    }

    /// 测量给定字体通过 `NSTextFieldCell.drawInterior` 绘制时，实际墨迹中心距离 cell 顶部的点数。
    public static func cellOpticalCenterOffsetFromTop(for font: NSFont) -> CGFloat {
        let key = fontMetricsKey(for: font)
        if let hit = cellOffsetFromTopCache[key] {
            return hit
        }
        if cellOffsetFromTopCache.count >= 512 {
            cellOffsetFromTopCache.removeAll(keepingCapacity: true)
        }
        let result = measureCellOpticalCenterOffsetFromTop(
            for: font,
            sample: "去重时间轴H0",  // l10n-ignore: CJK+Latin optical calibration sample
            singleLineMode: false
        )
        cellOffsetFromTopCache[key] = result
        return result
    }

    /// 针对纯西文/数字独立单行标签测量具体文案的 cell 光学墨迹中心偏移，避免无 CJK 字符的降部文案相对混合参考串下沉；含 CJK 文案统一使用混合参考串以保证同排基线稳定。
    public static func cellOpticalCenterOffsetFromTop(for font: NSFont, text: String) -> CGFloat {
        guard !text.isEmpty else {
            return cellOpticalCenterOffsetFromTop(for: font)
        }
        let sample = text.count <= 32 ? text : String(text.prefix(32))
        let hasCJK = sample.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
        if hasCJK {
            return cellOpticalCenterOffsetFromTop(for: font)
        }
        let key = TextMetricsKey(font: fontMetricsKey(for: font), text: sample)
        if let hit = cellTextOffsetFromTopCache[key] {
            return hit
        }
        if cellTextOffsetFromTopCache.count >= 512 {
            cellTextOffsetFromTopCache.removeAll(keepingCapacity: true)
        }
        let result = measureCellOpticalCenterOffsetFromTop(
            for: font,
            sample: sample,
            singleLineMode: false,
            alphaThreshold: 16
        )
        cellTextOffsetFromTopCache[key] = result
        return result
    }

    /// 测量 `usesSingleLineMode == false` 的单行输入框 cell 展示态（含占位字）的光学中心偏移。
    public static func inputCellOpticalCenterOffsetFromTop(for font: NSFont) -> CGFloat {
        let key = fontMetricsKey(for: font)
        if let hit = inputCellOffsetFromTopCache[key] {
            return hit
        }
        if inputCellOffsetFromTopCache.count >= 512 {
            inputCellOffsetFromTopCache.removeAll(keepingCapacity: true)
        }
        let result = measureCellOpticalCenterOffsetFromTop(
            for: font,
            sample: "去重时间轴H0",  // l10n-ignore: CJK+Latin optical calibration sample
            singleLineMode: false
        )
        inputCellOffsetFromTopCache[key] = result
        return result
    }

    /// 测量输入态 field editor (`NSTextView`) 的单行墨迹光学中心偏移，避免光标与占位字错层。
    public static func editorOpticalCenterOffsetFromTop(for font: NSFont) -> CGFloat {
        let key = fontMetricsKey(for: font)
        if let hit = editorOffsetFromTopCache[key] {
            return hit
        }
        if editorOffsetFromTopCache.count >= 512 {
            editorOffsetFromTopCache.removeAll(keepingCapacity: true)
        }
        let result = measureEditorOpticalCenterOffsetFromTop(for: font, sample: "去重时间轴H0")  // l10n-ignore: CJK+Latin optical calibration sample
        editorOffsetFromTopCache[key] = result
        return result
    }

    private static func measureEditorOpticalCenterOffsetFromTop(for font: NSFont, sample: String) -> CGFloat {
        let wPt: CGFloat = 160
        let hPt: CGFloat = 32
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: wPt, height: hPt))
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.font = font
        tv.textColor = .black
        tv.string = sample
        if let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds) {
            tv.cacheDisplay(in: tv.bounds, to: rep)
            let scale = max(1.0, CGFloat(rep.pixelsHigh) / hPt)
            if let data = rep.bitmapData {
                let bpr = rep.bytesPerRow
                let spp = rep.samplesPerPixel
                var lo = rep.pixelsHigh
                var hi = -1
                for y in 0..<rep.pixelsHigh {
                    let row = data.advanced(by: y * bpr)
                    for x in 0..<rep.pixelsWide where row[x * spp + (spp - 1)] > 60 {
                        if y < lo { lo = y }
                        if y > hi { hi = y }
                    }
                }
                if hi >= lo {
                    return CGFloat(lo + hi + 1) / (2.0 * scale)
                }
            }
        }
        return opticalCenterOffsetFromTop(for: font)
    }

    private static func measureCellOpticalCenterOffsetFromTop(
        for font: NSFont,
        sample: String,
        singleLineMode: Bool,
        alphaThreshold: UInt8 = 60
    ) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let sz = (sample as NSString).size(withAttributes: attrs)
        let wPt = max(32, ceil(sz.width) + 12)
        let hPt = max(24, ceil(sz.height) + 12)
        let scale = 2
        let pw = Int(wPt) * scale
        let ph = Int(hPt) * scale
        let fallback = opticalCenterOffsetFromTop(for: font)

        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else {
            return fallback
        }
        rep.size = NSSize(width: wPt, height: hPt)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
            ctx.cgContext.translateBy(x: 0, y: hPt)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            let cell = NSTextFieldCell(textCell: sample)
            cell.isBordered = false
            cell.drawsBackground = false
            cell.usesSingleLineMode = singleLineMode
            cell.wraps = false
            cell.font = font
            cell.textColor = .black
            cell.drawInterior(
                withFrame: NSRect(x: 0, y: 0, width: wPt, height: hPt),
                in: FlippedView(frame: NSRect(x: 0, y: 0, width: wPt, height: hPt))
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        var lo = ph
        var hi = -1
        if let data = rep.bitmapData {
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            for y in 0..<ph {
                let row = data.advanced(by: y * bpr)
                for x in 0..<pw where row[x * spp + (spp - 1)] > alphaThreshold {
                    if y < lo { lo = y }
                    if y > hi { hi = y }
                }
            }
        }
        if hi >= lo {
            return CGFloat(lo + hi + 1) / CGFloat(2 * scale)
        }
        return fallback
    }

    /// 针对纯西文/数字独立胶囊标题测量具体文案的光学墨迹中心偏移，避免无 CJK 字符的纯小写/降部标题（如目录名）相对混合参考串下沉；含 CJK 文案统一使用混合参考串以保证同排基线稳定。
    public static func opticalCenterOffsetFromTop(for font: NSFont, text: String) -> CGFloat {
        guard !text.isEmpty else {
            return opticalCenterOffsetFromTop(for: font)
        }
        let sample = text.count <= 32 ? text : String(text.prefix(32))
        let hasCJK = sample.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
        if hasCJK {
            return opticalCenterOffsetFromTop(for: font)
        }
        let key = TextMetricsKey(font: fontMetricsKey(for: font), text: sample)
        if let hit = textOffsetFromTopCache[key] {
            return hit
        }
        if textOffsetFromTopCache.count >= 256 {
            textOffsetFromTopCache.removeAll(keepingCapacity: true)
        }
        let result = measureOpticalCenterOffsetFromTop(for: font, sample: sample)
        textOffsetFromTopCache[key] = result
        return result
    }

    private static func measureOpticalCenterOffsetFromTop(for font: NSFont, sample: String) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let ref = sample as NSString
        let sz = ref.size(withAttributes: attrs)
        let wPt = max(16, ceil(sz.width) + 8)
        let hPt = max(16, ceil(sz.height) + 8)
        let scale = 2
        let pw = Int(wPt) * scale
        let ph = Int(hPt) * scale

        let fallback = max(1, font.ascender - font.capHeight / 2.0)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else {
            return fallback
        }
        rep.size = NSSize(width: wPt, height: hPt)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
            ctx.cgContext.translateBy(x: 0, y: hPt)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            ref.draw(
                with: NSRect(x: 4, y: 4, width: wPt - 4, height: sz.height + 1),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attrs
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        var lo = ph
        var hi = -1
        if let data = rep.bitmapData {
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            for y in 0..<ph {
                let row = data.advanced(by: y * bpr)
                for x in 0..<pw where row[x * spp + (spp - 1)] > 60 {
                    if y < lo { lo = y }
                    if y > hi { hi = y }
                }
            }
        }
        if hi >= lo {
            return (CGFloat(lo + hi + 1) / CGFloat(2 * scale)) - 4.0
        }
        return fallback
    }

    @discardableResult
    public static func drawOpticallyCenteredText(
        _ text: String,
        attributes: [NSAttributedString.Key: Any],
        in rect: NSRect,
        alignment: NSTextAlignment = .left,
        isFlipped: Bool,
        backingScale: CGFloat = 2.0,
        centerByInkContent: Bool = false
    ) -> CGFloat {
        guard !text.isEmpty else { return rect.midY }
        let scale = resolvedBackingScale(fallback: backingScale)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let font = (attributes[.font] as? NSFont) ?? DesignTokens.fontMedium(11)
        let textSize = (text as NSString).size(withAttributes: attributes)
        let optOff = centerByInkContent ? opticalCenterOffsetFromTop(for: font, text: text) : opticalCenterOffsetFromTop(for: font)
        let drawH = textSize.height + 1

        let drawY: CGFloat
        let renderedMidY: CGFloat
        let topFromTop = align(rect.height / 2 - optOff)
        if isFlipped {
            let topY = align(rect.minY) + topFromTop
            drawY = topY
            renderedMidY = topY + optOff
        } else {
            let topY = align(rect.maxY) - topFromTop
            drawY = topY - drawH
            renderedMidY = topY - optOff
        }

        var drawAttrs = attributes
        let existingLineBreak = (attributes[.paragraphStyle] as? NSParagraphStyle)?.lineBreakMode ?? .byTruncatingTail
        var drawX = rect.minX
        var drawW = max(8, rect.width)

        if alignment == .center {
            let textInk = opticalInkBounds(for: text, attributes: attributes)
            if textInk.width > 0 && textSize.width <= rect.width {
                drawX = align(rect.midX - textInk.width / 2 - textInk.origin.x)
                drawW = max(ceil(textSize.width) + 2, rect.maxX - drawX)
                let p = NSMutableParagraphStyle()
                p.alignment = .left
                p.lineBreakMode = existingLineBreak
                drawAttrs[.paragraphStyle] = p
            } else {
                let p = NSMutableParagraphStyle()
                p.alignment = .center
                p.lineBreakMode = existingLineBreak
                drawAttrs[.paragraphStyle] = p
            }
        } else if alignment == .right {
            let p = NSMutableParagraphStyle()
            p.alignment = .right
            p.lineBreakMode = existingLineBreak
            drawAttrs[.paragraphStyle] = p
        } else {
            let p = NSMutableParagraphStyle()
            p.alignment = alignment
            p.lineBreakMode = existingLineBreak
            drawAttrs[.paragraphStyle] = p
        }

        (text as NSString).draw(
            with: NSRect(x: drawX, y: drawY, width: drawW, height: drawH),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: drawAttrs
        )
        return renderedMidY
    }

    public static func drawOpticallyCenteredIconAndText(
        symbolName: String?,
        symbolPointSize: CGFloat,
        symbolWeight: NSFont.Weight,
        title: String,
        attributes: [NSAttributedString.Key: Any],
        tint: NSColor,
        in rect: NSRect,
        horizontalInset: CGFloat = 4,
        spacing baseSpacing: CGFloat = 5,
        symbolTrailing: Bool = false,
        accessibilityDescription: String? = nil,
        isFlipped: Bool,
        backingScale: CGFloat = 2.0
    ) {
        let scale = resolvedBackingScale(fallback: backingScale)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }

        var iconVisualW: CGFloat = 0
        if let symbolName,
            let styled = GotooSymbolMetrics.configuredImage(
                symbolName,
                pointSize: symbolPointSize,
                weight: symbolWeight,
                accessibilityDescription: accessibilityDescription
            )
        {
            iconVisualW =
                GotooSymbolMetrics.inkBounds(
                    for: symbolName,
                    pointSize: symbolPointSize,
                    weight: symbolWeight,
                    image: styled
                ).width
        }
        let hasIcon = symbolName != nil && iconVisualW > 0
        let hasTitle = !title.isEmpty

        if !hasTitle {
            if hasIcon, let symbolName {
                GotooSymbolMetrics.drawCenteredSymbol(
                    symbolName,
                    pointSize: symbolPointSize,
                    weight: symbolWeight,
                    tint: tint,
                    in: rect,
                    accessibilityDescription: accessibilityDescription,
                    backingScale: scale,
                    isFlipped: isFlipped
                )
            }
            return
        }

        let font = (attributes[.font] as? NSFont) ?? DesignTokens.fontMedium(11)
        let textSize = (title as NSString).size(withAttributes: attributes)
        let optOff = opticalCenterOffsetFromTop(for: font, text: title)
        let drawH = textSize.height + 1

        let drawYText: CGFloat
        let renderedTextMidY: CGFloat
        // Use half-down pixel rounding matching `OpticallyCenteredTextFieldCell.shiftedRect`
        // so mixed EN/CJK titles with quarter-point `optOff` stay aligned with sibling labels and icons.
        let topFromTop = floor((rect.height / 2 - optOff) * scale + 0.5 - 1e-6) / scale
        if isFlipped {
            let topY = align(rect.minY) + topFromTop
            drawYText = topY
            renderedTextMidY = topY + optOff
        } else {
            let topY = align(rect.maxY) - topFromTop
            drawYText = topY - drawH
            renderedTextMidY = topY - optOff
        }

        func iconYRect(x: CGFloat, width: CGFloat) -> NSRect {
            NSRect(x: x, y: renderedTextMidY - rect.height / 2, width: width, height: rect.height)
        }

        let spacing: CGFloat = hasIcon ? baseSpacing : 0
        let textInk = opticalInkBounds(for: title, attributes: attributes)
        let maxContentW = max(8, rect.width - horizontalInset * 2)
        let useOpticalX = (textInk.width > 0) && ((iconVisualW + spacing + textSize.width) <= maxContentW)

        if useOpticalX {
            let totalW = iconVisualW + spacing + textInk.width
            let startX = max(rect.minX + horizontalInset, align(rect.midX - totalW / 2))
            if symbolTrailing {
                let textX = align(startX - textInk.origin.x)
                let availW = max(ceil(textSize.width) + 2, rect.maxX - textX - 2)
                (title as NSString).draw(
                    with: NSRect(x: textX, y: drawYText, width: availW, height: drawH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attributes
                )
                if hasIcon, let symbolName {
                    GotooSymbolMetrics.drawCenteredSymbol(
                        symbolName,
                        pointSize: symbolPointSize,
                        weight: symbolWeight,
                        tint: tint,
                        in: iconYRect(x: align(startX + textInk.width + spacing), width: iconVisualW),
                        accessibilityDescription: accessibilityDescription,
                        backingScale: scale,
                        isFlipped: isFlipped
                    )
                }
            } else {
                if hasIcon, let symbolName {
                    GotooSymbolMetrics.drawCenteredSymbol(
                        symbolName,
                        pointSize: symbolPointSize,
                        weight: symbolWeight,
                        tint: tint,
                        in: iconYRect(x: startX, width: iconVisualW),
                        accessibilityDescription: accessibilityDescription,
                        backingScale: scale,
                        isFlipped: isFlipped
                    )
                }
                let textX = align(startX + (hasIcon ? (iconVisualW + spacing) : 0) - textInk.origin.x)
                let availW = max(ceil(textSize.width) + 2, rect.maxX - textX - 2)
                (title as NSString).draw(
                    with: NSRect(x: textX, y: drawYText, width: availW, height: drawH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attributes
                )
            }
        } else {
            let totalW = min(maxContentW, iconVisualW + spacing + textSize.width)
            var drawX = max(rect.minX + horizontalInset, align(rect.midX - totalW / 2))
            if symbolTrailing {
                let maxTextW = max(8, rect.maxX - drawX - horizontalInset - (hasIcon ? (iconVisualW + spacing) : 0))
                let drawnTextW = min(textSize.width, maxTextW)
                (title as NSString).draw(
                    with: NSRect(x: drawX, y: drawYText, width: maxTextW, height: drawH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attributes
                )
                if hasIcon, let symbolName {
                    GotooSymbolMetrics.drawCenteredSymbol(
                        symbolName,
                        pointSize: symbolPointSize,
                        weight: symbolWeight,
                        tint: tint,
                        in: iconYRect(x: drawX + drawnTextW + spacing, width: iconVisualW),
                        accessibilityDescription: accessibilityDescription,
                        backingScale: scale,
                        isFlipped: isFlipped
                    )
                }
            } else {
                if hasIcon, let symbolName {
                    GotooSymbolMetrics.drawCenteredSymbol(
                        symbolName,
                        pointSize: symbolPointSize,
                        weight: symbolWeight,
                        tint: tint,
                        in: iconYRect(x: drawX, width: iconVisualW),
                        accessibilityDescription: accessibilityDescription,
                        backingScale: scale,
                        isFlipped: isFlipped
                    )
                    drawX += iconVisualW + spacing
                }
                let availW = max(8, rect.maxX - drawX - horizontalInset)
                (title as NSString).draw(
                    with: NSRect(x: drawX, y: drawYText, width: availW, height: drawH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attributes
                )
            }
        }
    }
}

/// 基于实际墨迹包围盒光学居中的纯符号视图（替代易受 SF Symbol 留白影响的 NSImageView）。
@MainActor
public final class GotooCenteredSymbolView: NSView {

    public var symbolName: String { didSet { needsDisplay = true } }
    public var pointSize: CGFloat { didSet { needsDisplay = true } }
    public var weight: NSFont.Weight { didSet { needsDisplay = true } }
    public var tintColor: NSColor { didSet { needsDisplay = true } }
    public var accessibilityLabel: String? {
        didSet {
            syncAccessibility()
            needsDisplay = true
        }
    }

    public init(
        symbol: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .medium,
        tintColor: NSColor = .secondaryLabelColor,
        accessibilityLabel: String? = nil
    ) {
        self.symbolName = symbol
        self.pointSize = pointSize
        self.weight = weight
        self.tintColor = tintColor
        self.accessibilityLabel = accessibilityLabel
        super.init(frame: .zero)
        wantsLayer = true
        syncAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func syncAccessibility() {
        let trimmed = accessibilityLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
        } else {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(trimmed)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        GotooSymbolMetrics.drawCenteredSymbol(
            symbolName,
            pointSize: pointSize,
            weight: weight,
            tint: tintColor,
            in: bounds,
            accessibilityDescription: accessibilityLabel,
            backingScale: window?.backingScaleFactor ?? 2.0,
            isFlipped: false
        )
    }
}

/// 基于实际字形墨迹中心光学居中的单行标签视图（替代易受行框留白影响的 NSTextField(labelWithString:)）。
@MainActor
public final class GotooCenteredLabel: NSView {

    public var stringValue: String {
        didSet {
            guard oldValue != stringValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var font: NSFont {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var textColor: NSColor {
        didSet { needsDisplay = true }
    }
    public var alignment: NSTextAlignment {
        didSet { needsDisplay = true }
    }
    public var lineBreakMode: NSLineBreakMode {
        didSet { needsDisplay = true }
    }
    public var minHeight: CGFloat = 20 {
        didSet { invalidateIntrinsicContentSize() }
    }

    public init(
        string: String = "",
        font: NSFont = DesignTokens.fontSmall(11),
        textColor: NSColor = .secondaryLabelColor,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byTruncatingTail
    ) {
        self.stringValue = string
        self.font = font
        self.textColor = textColor
        self.alignment = alignment
        self.lineBreakMode = lineBreakMode
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        guard !stringValue.isEmpty else {
            return NSSize(width: 0, height: minHeight)
        }
        let sz = (stringValue as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(sz.width) + 2, height: max(minHeight, ceil(sz.height) + 4))
    }

    public override func isAccessibilityElement() -> Bool { !stringValue.isEmpty }
    public override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    public override func accessibilityLabel() -> String? {
        if let explicit = super.accessibilityLabel(), !explicit.isEmpty {
            return explicit
        }
        return stringValue
    }
    public override func accessibilityValue() -> Any? { stringValue }

    public override func draw(_ dirtyRect: NSRect) {
        guard !stringValue.isEmpty else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = lineBreakMode
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: para,
        ]
        _ = GotooTextMetrics.drawOpticallyCenteredText(
            stringValue,
            attributes: attrs,
            in: bounds,
            alignment: alignment,
            isFlipped: isFlipped,
            backingScale: window?.backingScaleFactor ?? 2.0
        )
    }
}

/// Gotoo 胶囊按钮（NSButton 子类，严格遵循 inkPrimary 低 alpha 派生规则，保留完整 NSButton 点击与查找兼容）。
@MainActor
public final class GotooPillButton: NSButton {

    public enum Style: Sendable {
        case neutral
        case accent
        case ghost
        case destructive
        case destructivePrimary
    }

    public enum SymbolPosition: Sendable {
        case leading
        case trailing
    }

    public var style: Style = .neutral { didSet { needsDisplay = true } }
    public var symbolPosition: SymbolPosition = .leading { didSet { needsDisplay = true } }
    public var symbolName: String? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var symbolPointSize: CGFloat = 11.5 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var isToggleable: Bool = false
    public var isToggledOn: Bool = false {
        didSet {
            guard isToggledOn != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
            onAccessibilityNotificationPostedForTesting?(.valueChanged)
        }
    }
    internal var onAccessibilityNotificationPostedForTesting: ((NSAccessibility.Notification) -> Void)?
    public var cornerRadius: CGFloat = DesignTokens.radiusControl { didSet { needsDisplay = true } }
    public var horizontalPadding: CGFloat = 10 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var verticalPadding: CGFloat = 4 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var compactIconOnly: Bool = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    /// 可选的视觉胶囊高度（当小于 bounds.height 时垂直居中绘制，保留完整 24pt+ 点击热区）。
    public var visualHeight: CGFloat? = nil {
        didSet { needsDisplay = true }
    }
    public var badgeCount: Int = 0 {
        didSet {
            guard badgeCount != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var badgeTone: GotooIndicatorTone = .accent {
        didSet {
            guard badgeTone != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var showsIndicatorDot: Bool = false {
        didSet {
            guard showsIndicatorDot != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }
    public var indicatorDotTone: GotooIndicatorTone = .success {
        didSet {
            guard indicatorDotTone != oldValue else { return }
            notifyBadgeStateChanged()
        }
    }

    private func notifyBadgeStateChanged() {
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .titleChanged)
        onAccessibilityNotificationPostedForTesting?(.titleChanged)
    }

    public var themeOverride: ResolvedTheme? {
        didSet { needsDisplay = true }
    }

    internal var borderWidthForTesting: CGFloat {
        let theme = themeOverride ?? AppState.shared.resolvedTheme
        return theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }

    public func applyTheme(_ overrideTheme: ResolvedTheme? = nil) {
        themeOverride = overrideTheme
        needsDisplay = true
    }

    public var suppressesHoverTooltip: Bool = false {
        didSet {
            if suppressesHoverTooltip {
                GotooTooltipController.shared.hide(for: self)
            }
        }
    }
    public var tracksHoverWhenInactive: Bool = false {
        didSet {
            if tracksHoverWhenInactive != oldValue {
                updateTrackingAreas()
            }
        }
    }
    public var onHoverChanged: ((Bool) -> Void)?
    public var onRightClick: ((NSEvent) -> Void)?
    public var onFocusChanged: ((Bool) -> Void)?

    private var isHovered = false
    public private(set) var showsKeyboardFocusRing = false
    private var customTooltipText: String?

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            if !suppressesHoverTooltip {
                GotooTooltipController.shared.updateIfShowing(text: resolvedHoverTooltip, for: self)
            }
        }
    }

    private var resolvedHoverTooltip: String? {
        let custom = customTooltipText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    public convenience init(
        title: String = "",
        symbol: String? = nil,
        style: Style = .neutral,
        compactIconOnly: Bool = false,
        tooltip: String? = nil,
        isToggleable: Bool = false
    ) {
        self.init(frame: .zero)
        self.title = title
        self.symbolName = symbol
        self.style = style
        self.compactIconOnly = compactIconOnly
        self.toolTip = tooltip
        self.isToggleable = isToggleable
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isBordered = false
        bezelStyle = .flexiblePush
        setButtonType(.momentaryPushIn)
        focusRingType = .none
        font = DesignTokens.fontMedium(11)
        wantsLayer = true
    }

    public override var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var font: NSFont? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    public override var intrinsicContentSize: NSSize {
        let isSmall = (controlSize == .small || controlSize == .mini)
        let minH: CGFloat = DesignTokens.minPointerTarget
        let iconSize: CGFloat = symbolName != nil ? ceil(symbolPointSize + 2) : 0
        if compactIconOnly || (title.isEmpty && symbolName != nil) {
            let side = max(minH, iconSize + horizontalPadding * 1.4)
            return NSSize(width: side, height: max(minH, iconSize + verticalPadding * 2))
        }
        let textFont = font ?? DesignTokens.fontMedium(isSmall ? 11 : 12)
        let textSize = (title as NSString).size(withAttributes: [.font: textFont])
        let spacing: CGFloat = (symbolName != nil && !title.isEmpty) ? 5 : 0
        let hPad = isSmall ? max(7, horizontalPadding - 2) : horizontalPadding
        let w = max(minH, ceil(hPad * 2 + iconSize + spacing + textSize.width))
        let h = max(minH, ceil(max(textSize.height, iconSize) + verticalPadding * 2))
        return NSSize(width: w, height: h)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let activeOption: NSTrackingArea.Options = tracksHoverWhenInactive ? .activeAlways : .activeInKeyWindow
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, activeOption, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onHoverChanged?(true)
        if !suppressesHoverTooltip {
            GotooTooltipController.shared.schedule(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        onHoverChanged?(false)
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        GotooTooltipController.shared.hide(for: self)
        super.mouseDown(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if isEnabled && mods.isEmpty && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            GotooTooltipController.shared.hide(for: self)
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        tracksHoverWhenInactive || (window is NSPanel)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            if isHovered {
                isHovered = false
                needsDisplay = true
                onHoverChanged?(false)
            }
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        let isKeyboardFocus = !isCurrentEventMouseClick()
        showsKeyboardFocusRing = isKeyboardFocus && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
        needsDisplay = true
        if isKeyboardFocus {
            scrollIntoEnclosingScrollViewIfNeeded()
            if !suppressesHoverTooltip {
                GotooTooltipController.shared.showForFocus(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
            }
        }
        onFocusChanged?(true)
        return true
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        GotooTooltipController.shared.hideForFocus(for: self)
        let ok = super.resignFirstResponder()
        if ok {
            onFocusChanged?(false)
        }
        return ok
    }

    public override func accessibilityRole() -> NSAccessibility.Role? {
        .button
    }

    public override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        (isToggleable || isToggledOn) ? .toggle : nil
    }

    public override func accessibilityValue() -> Any? {
        (isToggleable || isToggledOn) ? (isToggledOn ? 1 : 0) : nil
    }

    public override func accessibilityLabel() -> String? {
        let baseLabel = GotooAccessibilityHelpers.resolvedLabel(
            title: title,
            tooltip: customTooltipText,
            explicitLabel: super.accessibilityLabel()
        )
        return GotooButtonBadgePresenter.accessibilityLabel(
            baseLabel: baseLabel,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }

    public override func accessibilityHelp() -> String? {
        let baseHelp = GotooAccessibilityHelpers.resolvedHelp(
            tooltip: customTooltipText,
            fallback: super.accessibilityHelp()
        )
        return GotooButtonBadgePresenter.accessibilityHelp(
            baseHelp: baseHelp,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = themeOverride ?? AppState.shared.resolvedTheme
        let pillBounds: NSRect
        if let vh = visualHeight, vh > 0, vh < bounds.height {
            let py = floor((bounds.height - vh) / 2)
            pillBounds = NSRect(x: bounds.minX, y: py, width: bounds.width, height: vh)
        } else {
            pillBounds = bounds
        }
        let rect = pillBounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let pressed = isEnabled && isHighlighted
        let hovered = isEnabled && isHovered

        let bg: NSColor?
        let border: NSColor?
        let fg: NSColor

        switch style {
        case .accent:
            if !isEnabled {
                bg = theme.accentSoft
                border = theme.accent.withAlphaComponent(theme.isDark ? 0.28 : 0.24)
                fg = theme.accent.blendedToEnsureContrast(
                    over: theme.accentSoft.composited(over: theme.windowBackground),
                    minimumRatio: 4.5,
                    target: theme.inkSecondary
                )
            } else if pressed {
                bg = theme.accent.withAlphaComponent(0.82)
                border = nil
                fg = theme.accentForeground
            } else if hovered {
                bg = theme.accent.withAlphaComponent(0.92)
                border = nil
                fg = theme.accentForeground
            } else {
                bg = theme.accent
                border = nil
                fg = theme.accentForeground
            }
        case .neutral:
            if !isEnabled {
                bg = theme.controlBg.scalingAlpha(by: 0.72)
                border = theme.controlBorderDisabled
                let surface = theme.isDark ? theme.surfaceBackground : theme.windowBackground
                fg = theme.inkTertiary.blendedToEnsureContrast(
                    over: bg!.composited(over: surface),
                    minimumRatio: 4.6,
                    target: theme.inkSecondary
                )
            } else if isToggledOn {
                bg = theme.accentSoft
                border = theme.accent.withAlphaComponent(0.32)
                fg = theme.accent.blendedToEnsureContrast(
                    over: theme.accentSoft.composited(over: theme.surfaceRaised),
                    minimumRatio: 4.5,
                    target: theme.inkPrimary
                )
            } else if pressed {
                bg = theme.controlPressed
                border = theme.strokeStrong
                fg = theme.inkPrimary
            } else if hovered {
                bg = theme.controlHover
                border = theme.controlBorderHover
                fg = theme.inkPrimary
            } else {
                bg = theme.controlBg
                border = theme.controlBorder
                fg = theme.inkPrimary
            }
        case .ghost:
            if !isEnabled {
                bg = nil
                border = nil
                fg = theme.inkTertiary
            } else if isToggledOn {
                bg = theme.accentSoft
                border = theme.accent.withAlphaComponent(0.28)
                fg = theme.accent
            } else if pressed {
                bg = theme.controlPressed
                border = theme.hairline
                fg = theme.inkPrimary
            } else if hovered {
                bg = theme.controlHover
                border = theme.hairline.scalingAlpha(by: 0.6)
                fg = theme.inkPrimary
            } else {
                bg = nil
                border = nil
                fg = theme.inkSecondary
            }
        case .destructive:
            if !isEnabled {
                bg = theme.controlBg.scalingAlpha(by: 0.55)
                border = theme.controlBorderDisabled.scalingAlpha(by: 0.75)
                fg = theme.inkTertiary
            } else if pressed {
                bg = theme.danger
                border = nil
                fg = theme.dangerForeground
            } else if hovered {
                bg = theme.danger.withAlphaComponent(theme.isDark ? 0.24 : 0.16)
                border = theme.danger.withAlphaComponent(0.38)
                fg = theme.danger
            } else {
                let dBg = theme.danger.withAlphaComponent(theme.isDark ? 0.16 : 0.10)
                bg = dBg
                border = theme.danger.withAlphaComponent(0.32)
                fg = theme.danger.blendedToEnsureContrast(
                    over: dBg.composited(over: theme.windowBackground),
                    minimumRatio: 4.6,
                    target: theme.inkPrimary
                )
            }
        case .destructivePrimary:
            if !isEnabled {
                bg = theme.danger.withAlphaComponent(theme.isDark ? 0.28 : 0.30)
                border = nil
                fg = theme.dangerForeground.withAlphaComponent(0.75)
            } else if pressed {
                bg = theme.danger.withAlphaComponent(0.84)
                border = nil
                fg = theme.dangerForeground
            } else if hovered {
                bg = theme.danger.withAlphaComponent(0.92)
                border = nil
                fg = theme.dangerForeground
            } else {
                bg = theme.danger
                border = nil
                fg = theme.dangerForeground
            }
        }

        if let bg {
            bg.setFill()
            path.fill()
        }
        if let border {
            border.setStroke()
            path.lineWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            path.stroke()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let showTitle = !compactIconOnly && !title.isEmpty
        let textFont = font ?? DesignTokens.fontMedium(11)
        let textAttrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: fg]

        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: symbolName,
            symbolPointSize: symbolPointSize,
            symbolWeight: .medium,
            title: showTitle ? title : "",
            attributes: textAttrs,
            tint: fg,
            in: pillBounds,
            horizontalInset: 4,
            spacing: 5,
            symbolTrailing: symbolPosition == .trailing,
            accessibilityDescription: toolTip ?? title,
            isFlipped: true,
            backingScale: scale
        )

        if badgeCount > 0 {
            GotooButtonBadgePresenter.drawBadge(
                count: badgeCount,
                tone: badgeTone,
                in: pillBounds,
                baseFont: DesignTokens.fontMonoDigits(8.0, weight: .bold),
                theme: theme,
                haloColor: theme.statusBarBackground.withAlphaComponent(0.90),
                maxDisplayCount: 9,
                minHeight: 11,
                trailingInset: 0,
                topInset: 0,
                isFlipped: true,
                backingScale: scale
            )
        } else if showsIndicatorDot && indicatorDotTone != .none {
            GotooButtonBadgePresenter.drawIndicatorDot(
                tone: indicatorDotTone,
                in: pillBounds,
                theme: theme,
                haloColor: theme.statusBarBackground.withAlphaComponent(0.90),
                baseSize: 6.5,
                trailingInset: 1.5,
                topInset: 1.5,
                isFlipped: true
            )
        }

        if showsKeyboardFocusRing && isEnabled && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(roundedRect: pillBounds.insetBy(dx: 1, dy: 1), xRadius: max(1, cornerRadius - 1), yRadius: max(1, cornerRadius - 1))
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}

@MainActor
func isCurrentEventMouseClick() -> Bool {
    let event = GotooKeyboardNavigation.currentEventOverrideForTesting ?? NSApp?.currentEvent
    guard let type = event?.type else { return false }
    switch type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseUp, .rightMouseUp, .otherMouseUp:
        return true
    default:
        return false
    }
}

extension NSView {
    /// Scrolls the enclosing `NSScrollView` so this view and its keyboard focus ring
    /// remain completely visible inside the viewport (WCAG 2.2 SC 2.4.11 / SC 2.4.7).
    @MainActor
    func scrollIntoEnclosingScrollViewIfNeeded(
        paddingX: CGFloat = 8,
        paddingY: CGFloat = 12
    ) {
        guard !bounds.isEmpty,
            let scrollView = enclosingScrollView,
            let documentView = scrollView.documentView,
            isDescendant(of: documentView)
        else { return }
        let targetRect = convert(bounds.insetBy(dx: -paddingX, dy: -paddingY), to: documentView)
        documentView.scrollToVisible(targetRect)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

/// 键盘导航状态辅助工具（遵循 macOS 全键盘控制设置，支持测试环境确定性覆盖）。
@MainActor
public enum GotooKeyboardNavigation {
    /// 供自动化测试覆盖系统「全键盘控制」状态，生产环境保持 `nil`。
    public static var fullKeyboardAccessOverrideForTesting: Bool?
    /// 供自动化测试覆盖当前 `NSEvent`，生产环境保持 `nil`。
    public static var currentEventOverrideForTesting: NSEvent?

    /// 当前是否允许非文本控件进入键盘 Tab 焦点环。
    public static var isFullKeyboardAccessEnabled: Bool {
        if let override = fullKeyboardAccessOverrideForTesting {
            return override
        }
        guard let app = NSApp else { return true }
        return app.isFullKeyboardAccessEnabled
    }
}

/// 所有自定义键盘可聚焦 NSView 控件的共享基类（统一 responder 生命周期、焦点环绘制与键盘激活）。
@MainActor
open class GotooFocusableView: NSView {

    public private(set) var showsKeyboardFocusRing: Bool = false
    public var onFocusChanged: ((Bool) -> Void)?

    /// 子类可覆写以根据启用态或数据非空态控制是否允许键盘聚焦。
    open var isKeyboardFocusable: Bool { true }

    /// 是否遵循 macOS 全键盘控制设置（按钮类控件默认 true，核心导航视图可按需覆写）。
    open var requiresFullKeyboardAccess: Bool { true }

    /// 默认焦点环圆角半径。
    open var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    /// 默认焦点环绘制区域。
    open var focusRingRect: NSRect { bounds.insetBy(dx: 1, dy: 1) }

    /// 当前是否处于可见的键盘焦点状态。
    open var isKeyboardFocused: Bool {
        showsKeyboardFocusRing
            && isKeyboardFocusable
            && window?.isKeyWindow == true
            && window?.firstResponder === self
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    open override var acceptsFirstResponder: Bool {
        isKeyboardFocusable && !isHiddenOrHasHiddenAncestor && !isCurrentEventMouseClick()
    }

    open override var canBecomeKeyView: Bool {
        guard isKeyboardFocusable, !isHiddenOrHasHiddenAncestor, alphaValue > 0.01 else {
            return false
        }
        if requiresFullKeyboardAccess {
            return GotooKeyboardNavigation.isFullKeyboardAccessEnabled
        }
        return true
    }

    open override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            if showsKeyboardFocusRing, enclosingScrollView != nil {
                scrollToVisible(bounds)
            }
            needsDisplay = true
            onFocusChanged?(true)
        }
        return accepted
    }

    open override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            needsDisplay = true
            onFocusChanged?(false)
        }
        return resigned
    }

    open override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        super.mouseDown(with: event)
    }

    public func clearKeyboardFocusRing() {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            needsDisplay = true
        }
    }

    open override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Space (49) / Return (36) / Keypad Enter (76) -> 主操作
        if mods.isEmpty && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            if handleKeyboardPrimaryAction() {
                return
            }
        }
        // Down arrow (125) 或 Shift+F10 (109) -> 右键/上下文/悬浮菜单操作
        if (mods.isEmpty && event.keyCode == 125) || (mods == [.shift] && event.keyCode == 109) {
            if handleKeyboardSecondaryAction(event: event) {
                return
            }
        }
        super.keyDown(with: event)
    }

    /// 键盘 Space / Return 触发的主动作；返回 true 表示事件已消费。
    open func handleKeyboardPrimaryAction() -> Bool {
        false
    }

    /// 键盘 Down Arrow / Shift+F10 触发的次级/菜单动作；返回 true 表示事件已消费。
    open func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        false
    }

    open override func accessibilityPerformPress() -> Bool {
        if handleKeyboardPrimaryAction() {
            return true
        }
        return super.accessibilityPerformPress()
    }

    /// 在 `draw(_:)` 末尾调用，按统一设计令牌绘制 WCAG 2.4.7 可见键盘焦点环。
    public func drawKeyboardFocusRingIfNeeded(in rect: NSRect? = nil, cornerRadius: CGFloat? = nil) {
        guard isKeyboardFocused else { return }
        let targetRect = rect ?? focusRingRect
        guard targetRect.width > 1, targetRect.height > 1 else { return }
        let radius = max(1, cornerRadius ?? focusRingCornerRadius)
        Self.drawFocusRing(in: targetRect, cornerRadius: radius)
    }

    public static func drawFocusRing(in rect: NSRect, cornerRadius: CGFloat, lineWidth: CGFloat = 1.75) {
        let theme = AppState.shared.resolvedTheme
        let focusPath = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        theme.accent.setStroke()
        focusPath.lineWidth = lineWidth
        focusPath.stroke()
    }
}

/// 窗口确定性 Key-View Loop 重建器（按视觉顺序串接所有可聚焦控件，满足 WCAG 2.2 SC 2.4.3）。
@MainActor
public enum GotooKeyViewLoop {

    /// 返回指定子树中按视觉顺序收集的全部可聚焦控件（不修改窗口焦点或键视图循环）。
    public static func focusableViews(in root: NSView) -> [NSView] {
        var collected: [NSView] = []
        var seen = Set<ObjectIdentifier>()
        collectFocusableViews(
            in: root,
            isRoot: true,
            orderedRootIDs: [ObjectIdentifier(root)],
            excludedIDs: [],
            allowZeroAlphaIDs: [],
            insideZeroAlphaSubtree: false,
            into: &collected,
            seen: &seen
        )
        return collected
    }

    @discardableResult
    public static func rebuild(
        in window: NSWindow?,
        orderedRoots: [NSView],
        excludedSubtrees: [NSView] = [],
        allowZeroAlphaSubtrees: [NSView] = [],
        preferredInitialFirstResponder: NSView? = nil
    ) -> [NSView] {
        var collected: [NSView] = []
        var seen = Set<ObjectIdentifier>()
        let orderedRootIDs = Set(orderedRoots.map(ObjectIdentifier.init))
        let excludedIDs = Set(excludedSubtrees.map(ObjectIdentifier.init))
        let allowZeroAlphaIDs = Set(allowZeroAlphaSubtrees.map(ObjectIdentifier.init))

        for root in orderedRoots {
            let rootID = ObjectIdentifier(root)
            guard !excludedIDs.contains(rootID) else { continue }
            collectFocusableViews(
                in: root,
                isRoot: true,
                orderedRootIDs: orderedRootIDs,
                excludedIDs: excludedIDs,
                allowZeroAlphaIDs: allowZeroAlphaIDs,
                insideZeroAlphaSubtree: false,
                into: &collected,
                seen: &seen
            )
        }

        if let window {
            window.autorecalculatesKeyViewLoop = false
        }

        guard !collected.isEmpty else {
            window?.initialFirstResponder = nil
            return []
        }
        for idx in collected.indices {
            let nextIdx = (idx + 1) % collected.count
            collected[idx].nextKeyView = collected[nextIdx]
        }
        if let window {
            if let preferred = preferredInitialFirstResponder,
                collected.contains(where: { $0 === preferred })
            {
                window.initialFirstResponder = preferred
            } else if window.initialFirstResponder == nil
                || !collected.contains(where: { $0 === window.initialFirstResponder })
            {
                window.initialFirstResponder = collected.first
            }
        }
        return collected
    }

    @discardableResult
    public static func chain(_ views: [NSView], closeLoop: Bool = false) -> [NSView] {
        let eligible = views.filter { !$0.isHidden && $0.alphaValue > 0.01 }
        guard eligible.count >= 2 else { return eligible }
        for idx in 0..<(eligible.count - 1) {
            eligible[idx].nextKeyView = eligible[idx + 1]
        }
        if closeLoop, let last = eligible.last, let first = eligible.first {
            last.nextKeyView = first
        }
        return eligible
    }

    private static func collectFocusableViews(
        in view: NSView,
        isRoot: Bool,
        orderedRootIDs: Set<ObjectIdentifier>,
        excludedIDs: Set<ObjectIdentifier>,
        allowZeroAlphaIDs: Set<ObjectIdentifier>,
        insideZeroAlphaSubtree: Bool,
        into result: inout [NSView],
        seen: inout Set<ObjectIdentifier>
    ) {
        let id = ObjectIdentifier(view)
        let allowsZeroAlpha = insideZeroAlphaSubtree || allowZeroAlphaIDs.contains(id)
        guard !view.isHidden, allowsZeroAlpha || view.alphaValue > 0.01 else { return }

        if !isRoot && (orderedRootIDs.contains(id) || excludedIDs.contains(id)) {
            return
        }
        if !seen.contains(id) && isEligibleKeyView(view) {
            seen.insert(id)
            result.append(view)
        }

        // 叶控件内部子视图（如 field editor / cell 内部视图）无需展开
        if isLeafFocusableControl(view) {
            return
        }

        for sub in view.subviews {
            collectFocusableViews(
                in: sub,
                isRoot: false,
                orderedRootIDs: orderedRootIDs,
                excludedIDs: excludedIDs,
                allowZeroAlphaIDs: allowZeroAlphaIDs,
                insideZeroAlphaSubtree: allowsZeroAlpha,
                into: &result,
                seen: &seen
            )
        }
    }

    private static func isEligibleKeyView(_ view: NSView) -> Bool {
        if let focusable = view as? GotooFocusableView {
            return focusable.isKeyboardFocusable
        }
        if let seg = view as? GotooSegmentedPill {
            return seg.isEnabled && seg.segmentCount > 0
        }
        if let pop = view as? GotooPopUpButton {
            return pop.isEnabled && !pop.items.isEmpty
        }
        if view is GotooFontPickerButton {
            return true
        }
        if let tf = view as? NSTextField {
            return tf.isEditable && tf.isEnabled
        }
        if let table = view as? NSTableView {
            return table.isEnabled
        }
        if view is NSCollectionView {
            return true
        }
        if view is NSScroller {
            return false
        }
        if let control = view as? NSControl {
            return control.isEnabled && (control.canBecomeKeyView || control.acceptsFirstResponder)
        }
        return view.canBecomeKeyView
    }

    private static func isLeafFocusableControl(_ view: NSView) -> Bool {
        if view is NSTextField || view is NSButton || view is NSSlider || view is NSTableView || view is NSCollectionView {
            return true
        }
        if view is GotooToggleSwitch || view is GotooCheckBox || view is GotooSegmentedPill || view is GotooPopUpButton || view is GotooFontPickerButton
            || view is GotooFocusableScrollContainer
        {
            return true
        }
        return false
    }
}

/// 辅助窗口与 Sheet 统一无障碍基类：自动维护确定性 Key-View Loop 与初始焦点（WCAG 2.2 SC 2.4.3 / SC 2.1.1）。
@MainActor
open class GotooAccessibleWindowController: NSWindowController {

    open func keyViewLoopRoots() -> [NSView] {
        guard let contentView = window?.contentView else { return [] }
        return [contentView]
    }

    open func preferredInitialFirstResponder() -> NSView? {
        nil
    }

    @discardableResult
    open func rebuildKeyViewLoop() -> [NSView] {
        let roots = keyViewLoopRoots()
        guard !roots.isEmpty else {
            window?.autorecalculatesKeyViewLoop = false
            return []
        }
        return GotooKeyViewLoop.rebuild(
            in: window,
            orderedRoots: roots,
            preferredInitialFirstResponder: preferredInitialFirstResponder()
        )
    }

    @discardableResult
    open func rebuildKeyViewLoopPreservingFirstResponder(
        fallbackFirstResponder: NSView? = nil,
        previousFirstResponder: NSResponder? = nil
    ) -> [NSView] {
        let activeResponder = previousFirstResponder ?? window?.firstResponder
        let activeField: NSTextField? = {
            if let editor = activeResponder as? NSTextView,
                let delegateField = editor.delegate as? NSTextField
            {
                return delegateField
            }
            return activeResponder as? NSTextField
        }()
        let collected = rebuildKeyViewLoop()
        guard let win = window else { return collected }
        if let field = activeField,
            !field.isHiddenOrHasHiddenAncestor,
            collected.contains(where: { $0 === field })
        {
            if win.firstResponder !== activeResponder && win.firstResponder !== field {
                win.makeFirstResponder(field)
            }
        } else if let view = activeResponder as? NSView,
            !view.isHiddenOrHasHiddenAncestor,
            collected.contains(where: { $0 === view })
        {
            if win.firstResponder !== view {
                win.makeFirstResponder(view)
            }
        } else if let removedView = activeResponder as? NSView,
            removedView !== win.contentView,
            let fallback = fallbackFirstResponder,
            !fallback.isHiddenOrHasHiddenAncestor,
            collected.contains(where: { $0 === fallback }),
            win.firstResponder !== fallback
        {
            win.makeFirstResponder(fallback)
        }
        return collected
    }

    @discardableResult
    open func rebuildKeyViewLoopPreservingFirstResponder(
        fallbackFirstResponders: [NSView],
        previousFirstResponder: NSResponder? = nil
    ) -> [NSView] {
        let activeResponder = previousFirstResponder ?? window?.firstResponder
        let collected = rebuildKeyViewLoopPreservingFirstResponder(
            fallbackFirstResponder: nil,
            previousFirstResponder: activeResponder
        )
        guard let win = window else { return collected }
        let activeField: NSTextField? = {
            if let editor = activeResponder as? NSTextView,
                let delegateField = editor.delegate as? NSTextField
            {
                return delegateField
            }
            return activeResponder as? NSTextField
        }()
        let preservedField =
            activeField.map { field in
                !field.isHiddenOrHasHiddenAncestor && collected.contains(where: { $0 === field })
            } ?? false
        let preservedView =
            (activeResponder as? NSView).map { view in
                !view.isHiddenOrHasHiddenAncestor && collected.contains(where: { $0 === view })
            } ?? false
        if !preservedField && !preservedView,
            let removedView = activeResponder as? NSView,
            removedView !== win.contentView
        {
            for candidate in fallbackFirstResponders {
                guard !candidate.isHiddenOrHasHiddenAncestor,
                    collected.contains(where: { $0 === candidate })
                else { continue }
                if win.firstResponder === candidate || win.makeFirstResponder(candidate) {
                    break
                }
            }
        }
        return collected
    }

    /// 执行会改变控件可用性或可见性的 UI 变更，在变更后重建 Key-View Loop 并保留或回退焦点，
    /// 可选地通过 `AccessibilityAnnouncementService` 播报状态消息（WCAG 2.2 SC 2.4.3 / SC 4.1.3）。
    @discardableResult
    open func performFocusPreservingMutation(
        fallbackFirstResponders: [NSView] = [],
        announcement: String? = nil,
        announcementPriority: NSAccessibilityPriorityLevel = .medium,
        announcementChannel: AccessibilityAnnouncementChannel = .fileTools,
        announcementService: AccessibilityAnnouncementService = .shared,
        announcementDebounceInterval: TimeInterval? = nil,
        _ mutation: () -> Void
    ) -> [NSView] {
        let previousResponder = window?.firstResponder
        mutation()
        let collected = rebuildKeyViewLoopPreservingFirstResponder(
            fallbackFirstResponders: fallbackFirstResponders,
            previousFirstResponder: previousResponder
        )
        if let announcement {
            let trimmed = announcement.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                announcementService.announce(
                    trimmed,
                    priority: announcementPriority,
                    channel: announcementChannel,
                    debounceInterval: announcementDebounceInterval,
                    element: window
                )
            }
        }
        return collected
    }

    open override func showWindow(_ sender: Any?) {
        rebuildKeyViewLoop()
        super.showWindow(sender)
    }
}

/// Shared keyboard-focusable NSTableView that draws visible focus rings only during keyboard navigation (WCAG 2.2 SC 2.4.7).
@MainActor
open class GotooAccessibleTableView: NSTableView {
    public var onSpacePressed: ((Int) -> Void)?
    public private(set) var showsKeyboardFocusRing: Bool = false

    public var isKeyboardFocused: Bool {
        showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didBecomeKeyNotification,
                object: win
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didResignKeyNotification,
                object: win
            )
        } else {
            showsKeyboardFocusRing = false
        }
        invalidateVisibleRowFocusRings()
    }

    @objc private func handleWindowKeyStateChanged() {
        invalidateVisibleRowFocusRings()
    }

    open override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            if showsKeyboardFocusRing && selectedRow < 0 && numberOfRows > 0 {
                if let firstSelectable = (0..<numberOfRows).first(where: {
                    delegate?.tableView?(self, shouldSelectRow: $0) ?? true
                }) {
                    selectRowIndexes(IndexSet(integer: firstSelectable), byExtendingSelection: false)
                }
            }
            invalidateVisibleRowFocusRings()
        }
        return accepted
    }

    open override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        return resigned
    }

    open override func mouseDown(with event: NSEvent) {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        super.mouseDown(with: event)
    }

    open override func keyDown(with event: NSEvent) {
        if !showsKeyboardFocusRing && window?.firstResponder === self {
            showsKeyboardFocusRing = true
            invalidateVisibleRowFocusRings()
        }
        if handleKeyboardKeyDown(event) {
            return
        }
        if event.keyCode == 49 && selectedRow >= 0, let onSpacePressed {
            onSpacePressed(selectedRow)
            return
        }
        super.keyDown(with: event)
    }

    open func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        false
    }

    public func setKeyboardFocusRingForRestoration(_ show: Bool) {
        showsKeyboardFocusRing = show
        invalidateVisibleRowFocusRings()
    }

    open override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        super.selectRowIndexes(indexes, byExtendingSelection: extend)
        invalidateVisibleRowFocusRings()
    }

    public func invalidateVisibleRowFocusRings() {
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }
}

/// Shared NSTableRowView paired with `GotooAccessibleTableView` that draws a 1.5pt `theme.accent` keyboard focus ring.
@MainActor
open class GotooAccessibleTableRowView: NSTableRowView {
    public var focusRingCornerRadius: CGFloat = DesignTokens.radiusRow
    public var focusRingInset: NSSize = NSSize(width: 2, height: 1)
    public var drawsSelectionBackground: Bool = false

    open override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    public var shouldDrawKeyboardFocusRing: Bool {
        guard isSelected, let tableView = superview as? GotooAccessibleTableView else { return false }
        return tableView.isKeyboardFocused
    }

    open func pillFillColor(for theme: ResolvedTheme) -> NSColor? {
        if drawsSelectionBackground && isSelected {
            return theme.rowSelected
        }
        return nil
    }

    open override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let fillColor = pillFillColor(for: theme)
        let drawFocusRing = shouldDrawKeyboardFocusRing
        guard fillColor != nil || drawFocusRing else { return }

        let rect = bounds.insetBy(dx: focusRingInset.width, dy: focusRingInset.height)
        if let fillColor {
            let path = NSBezierPath(roundedRect: rect, xRadius: focusRingCornerRadius, yRadius: focusRingCornerRadius)
            fillColor.setFill()
            path.fill()
        }
        if drawFocusRing {
            GotooFocusableView.drawFocusRing(in: rect, cornerRadius: focusRingCornerRadius, lineWidth: 1.5)
        }
    }

    open override func drawSelection(in dirtyRect: NSRect) {}
}

/// 模态表单与辅助 Sheet 共享的文本缩放布局计算器（WCAG 2.2 SC 1.4.4 / SC 2.5.8）。
@MainActor
public enum GotooScaledSheetLayout {

    /// 计算交互控件缩放后的高度，始终不低于 `DesignTokens.minPointerTargetSize`（24pt）。
    public static func controlHeight(_ base: CGFloat, textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(base, for: scale))
    }

    /// 计算文本或非交互尺寸按文本缩放比例放大后的值。
    public static func textHeight(_ base: CGFloat, textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(base, for: scale)
    }

    /// 计算单行文本在当前字体下不发生垂直裁切的最小高度。
    public static func singleLineHeight(
        for font: NSFont,
        minimum: CGFloat = 0,
        extraPadding: CGFloat = 4
    ) -> CGFloat {
        let metricHeight = ceil(font.ascender - font.descender + abs(font.leading)) + extraPadding
        return max(minimum, metricHeight)
    }

    /// 计算自动换行文本在给定宽度下不发生垂直裁切的高度。
    public static func wrappingTextHeight(
        for text: String,
        font: NSFont,
        width: CGFloat,
        minimum: CGFloat = 0,
        extraPadding: CGFloat = 4
    ) -> CGFloat {
        let effectiveWidth = max(1, width)
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: effectiveWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(minimum, ceil(rect.height) + extraPadding)
    }

    /// 计算表单左侧标签列宽度，兼顾缩放最小宽度与当前字体下的实际文本宽度。
    public static func labelWidth(
        for labels: [NSTextField],
        minimum: CGFloat,
        padding: CGFloat = 6,
        textScale: CGFloat? = nil
    ) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        let scaledMinimum = DesignTokens.scaledDimension(minimum, for: scale)
        let maxIntrinsic = labels.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0
        return max(scaledMinimum, maxIntrinsic + padding)
    }

    /// 计算胶囊按钮宽度，确保至少满足 24pt 最小点击热区并容纳当前字号下的标题。
    public static func buttonWidth(
        for button: GotooPillButton,
        minimum: CGFloat,
        extraPadding: CGFloat = 10,
        textScale: CGFloat? = nil
    ) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        let scaledMinimum = DesignTokens.scaledDimension(minimum, for: scale)
        let intrinsic = ceil(button.intrinsicContentSize.width) + extraPadding
        return max(DesignTokens.minPointerTargetSize, max(scaledMinimum, intrinsic))
    }

    /// 计算自定义下拉按钮（`GotooPopUpButton`）在当前文本缩放比例下的宽度，确保最长选项文本与右侧箭头不被裁切。
    public static func popUpWidth(
        for popUp: GotooPopUpButton,
        minimum: CGFloat,
        availableWidth: CGFloat? = nil,
        extraPadding: CGFloat = 8,
        textScale: CGFloat? = nil
    ) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        let scaledMinimum = DesignTokens.scaledDimension(minimum, for: scale)
        let font: NSFont =
            textScale == nil
            ? DesignTokens.fontSmall(12)
            : NSFont.systemFont(ofSize: DesignTokens.scaledDimension(12, for: scale))
        let maxTextW =
            popUp.items
            .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        let chromeWidth: CGFloat = 32
        let desired = max(DesignTokens.minPointerTargetSize, max(scaledMinimum, maxTextW + chromeWidth + extraPadding))
        if let availableWidth {
            return min(desired, max(DesignTokens.minPointerTargetSize, availableWidth))
        }
        return desired
    }

    /// 计算数值输入框在当前文本缩放比例下的宽度，并按可用宽度钳制以防溢出。
    public static func numericFieldWidth(
        base: CGFloat,
        availableWidth: CGFloat? = nil,
        sampleText: String? = nil,
        font: NSFont? = nil,
        extraPadding: CGFloat = 24,
        textScale: CGFloat? = nil
    ) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        var desired = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(base, for: scale))
        if let sampleText, !sampleText.isEmpty {
            let resolvedFont =
                font
                ?? (textScale == nil
                    ? DesignTokens.fontBody(12)
                    : NSFont.systemFont(ofSize: DesignTokens.scaledDimension(12, for: scale)))
            let sampleW = ceil((sampleText as NSString).size(withAttributes: [.font: resolvedFont]).width) + extraPadding
            desired = max(desired, sampleW)
        }
        if let availableWidth {
            return min(desired, max(DesignTokens.minPointerTargetSize, availableWidth))
        }
        return desired
    }

    /// 计算 `NSTableView` 在当前文本缩放比例下的行高，确保不低于最小点击热区且不裁切单元格字体。
    public static func tableRowHeight(
        base: CGFloat,
        font: NSFont? = nil,
        verticalPadding: CGFloat = 6,
        textScale: CGFloat? = nil
    ) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        let scaledBase = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledRowHeight(base, for: scale))
        guard let font else {
            return scaledBase
        }
        return singleLineHeight(for: font, minimum: scaledBase, extraPadding: verticalPadding)
    }

    /// 计算表单行间垂直间距。
    public static func rowSpacing(_ base: CGFloat, textScale: CGFloat? = nil) -> CGFloat {
        let scale = DesignTokens.clampedTextScale(textScale ?? DesignTokens.activeTextScale)
        return DesignTokens.scaledDimension(base, for: scale)
    }

    /// 将期望的 Sheet 内容尺寸钳制在当前屏幕可见区域内，避免高缩放下页脚溢出屏幕。
    public static func boundedSheetSize(
        desired: NSSize,
        minSize: NSSize = .zero,
        screenVisibleFrame: NSRect? = nil,
        margin: CGFloat = 48
    ) -> NSSize {
        let clampedDesired = NSSize(
            width: max(desired.width, minSize.width),
            height: max(desired.height, minSize.height)
        )
        guard let visible = screenVisibleFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame,
            visible.width > 0,
            visible.height > 0
        else {
            return clampedDesired
        }
        let maxWidth = max(minSize.width, floor(visible.width - margin))
        let maxHeight = max(minSize.height, floor(visible.height - margin))
        return NSSize(
            width: min(clampedDesired.width, maxWidth),
            height: min(clampedDesired.height, maxHeight)
        )
    }

    /// 按窗口所在屏幕的 `visibleFrame` 钳制期望的 Sheet 内容尺寸。
    public static func boundedSheetSize(
        desired: NSSize,
        minSize: NSSize = .zero,
        for window: NSWindow?,
        margin: CGFloat = 48
    ) -> NSSize {
        let visibleFrame = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
        return boundedSheetSize(desired: desired, minSize: minSize, screenVisibleFrame: visibleFrame, margin: margin)
    }

    /// 仅在尺寸变化超过 0.5pt 时更新窗口内容区尺寸，避免无谓重绘。
    public static func applyContentSize(_ size: NSSize, to window: NSWindow) {
        let current = window.contentRect(forFrameRect: window.frame).size
        if abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 {
            window.setContentSize(size)
        }
    }
}

/// Shared scaled accessory form view for `NSAlert` and `NSSavePanel` modal dialogs.
/// Centralizes text-scale responsive geometry (`GotooScaledSheetLayout` / `DesignTokens.scaledDimension`)
/// and programmatic accessibility label association (`GotooAccessibilityHelpers.associateLabel`).
@MainActor
public final class GotooAccessoryFormView: NSView, TextScaleResponsive {

    public struct FormRow {
        public let label: NSTextField
        public let control: NSView
        public let baseControlHeight: CGFloat
    }

    public private(set) var rows: [FormRow] = []
    public private(set) var preferredFormSize: NSSize

    public let baseWidth: CGFloat
    public let maxWidth: CGFloat
    public let baseLabelWidth: CGFloat
    public let baseMinControlWidth: CGFloat
    public let baseControlHeight: CGFloat
    public let baseRowSpacing: CGFloat
    public let baseColumnGap: CGFloat
    public let baseHorizontalPadding: CGFloat
    public let baseVerticalPadding: CGFloat
    public let baseFontSize: CGFloat
    public let labelAlignment: NSTextAlignment
    public var labelTextColor: NSColor?

    public init(
        baseWidth: CGFloat = 380,
        maxWidth: CGFloat = 520,
        baseLabelWidth: CGFloat = 112,
        baseMinControlWidth: CGFloat = 160,
        baseControlHeight: CGFloat = 26,
        baseRowSpacing: CGFloat = 8,
        baseColumnGap: CGFloat = 8,
        baseHorizontalPadding: CGFloat = 0,
        baseVerticalPadding: CGFloat = 8,
        baseFontSize: CGFloat = 11.5,
        labelAlignment: NSTextAlignment = .right,
        labelTextColor: NSColor? = nil
    ) {
        self.baseWidth = baseWidth
        self.maxWidth = max(baseWidth, maxWidth)
        self.baseLabelWidth = baseLabelWidth
        self.baseMinControlWidth = baseMinControlWidth
        self.baseControlHeight = baseControlHeight
        self.baseRowSpacing = baseRowSpacing
        self.baseColumnGap = baseColumnGap
        self.baseHorizontalPadding = baseHorizontalPadding
        self.baseVerticalPadding = baseVerticalPadding
        self.baseFontSize = baseFontSize
        self.labelAlignment = labelAlignment
        self.labelTextColor = labelTextColor
        self.preferredFormSize = NSSize(width: baseWidth, height: 0)
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: baseWidth, height: 0)))
        applyTextScale()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: NSSize { preferredFormSize }

    public override func layout() {
        super.layout()
        let effectiveWidth = max(preferredFormSize.width, bounds.width)
        layoutRows(inWidth: effectiveWidth)
    }

    /// Registers a labeled control row, binds its accessibility label, and updates the form's frame.
    @discardableResult
    public func addRow(
        labelText: String,
        control: NSView,
        baseControlHeight: CGFloat? = nil
    ) -> FormRow {
        let label = makeLabel(labelText)
        GotooAccessibilityHelpers.associateLabel(label, with: control)
        addSubview(label)
        addSubview(control)

        let row = FormRow(
            label: label,
            control: control,
            baseControlHeight: baseControlHeight ?? self.baseControlHeight
        )
        rows.append(row)
        applyTextScale()
        return row
    }

    /// Registers a labeled editable `NSTextField` row.
    @discardableResult
    public func addLabeledTextField(
        labelText: String,
        value: String = "",
        placeholder: String = "",
        baseControlHeight: CGFloat? = nil
    ) -> NSTextField {
        let field = NSTextField(string: value)
        field.font = DesignTokens.fontSmall(baseFontSize)
        field.placeholderString = placeholder
        addRow(labelText: labelText, control: field, baseControlHeight: baseControlHeight)
        return field
    }

    /// Registers a labeled `GotooCapsuleTextField` row.
    @discardableResult
    public func addLabeledCapsuleTextField(
        labelText: String,
        field: GotooCapsuleTextField = GotooCapsuleTextField(frame: .zero),
        placeholder: String? = nil,
        baseControlHeight: CGFloat? = nil
    ) -> GotooCapsuleTextField {
        if let placeholder {
            field.placeholderString = placeholder
        }
        field.applyTheme()
        addRow(labelText: labelText, control: field, baseControlHeight: baseControlHeight)
        return field
    }

    /// Registers a labeled native `NSPopUpButton` row.
    @discardableResult
    public func addLabeledPopUp(
        labelText: String,
        titles: [String],
        selectedIndex: Int = 0,
        target: AnyObject? = nil,
        action: Selector? = nil,
        baseControlHeight: CGFloat? = nil
    ) -> NSPopUpButton {
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.font = DesignTokens.fontSmall(baseFontSize)
        popUp.addItems(withTitles: titles)
        if !titles.isEmpty {
            popUp.selectItem(at: max(0, min(selectedIndex, titles.count - 1)))
        }
        popUp.target = target
        popUp.action = action
        addRow(labelText: labelText, control: popUp, baseControlHeight: baseControlHeight)
        return popUp
    }

    /// Registers a labeled `GotooPopUpButton` row.
    @discardableResult
    public func addLabeledGotooPopUp(
        labelText: String,
        popUp: GotooPopUpButton = GotooPopUpButton(frame: .zero),
        baseControlHeight: CGFloat? = nil
    ) -> GotooPopUpButton {
        addRow(labelText: labelText, control: popUp, baseControlHeight: baseControlHeight)
        return popUp
    }

    public func applyTextScale() {
        let scaledFont = DesignTokens.fontSmall(baseFontSize)
        for row in rows {
            row.label.font = scaledFont
            if let labelTextColor {
                row.label.textColor = labelTextColor
            }
            if let responsiveControl = row.control as? any TextScaleResponsive {
                responsiveControl.applyTextScale()
            } else if let textField = row.control as? NSTextField {
                textField.font = scaledFont
            } else if let popUp = row.control as? NSPopUpButton {
                popUp.font = scaledFont
            }
        }

        let desiredWidth = min(maxWidth, max(baseWidth, DesignTokens.scaledDimension(baseWidth)))
        let effectiveWidth = superview != nil ? max(desiredWidth, bounds.width) : desiredWidth
        let metrics = computeLayoutMetrics(forWidth: effectiveWidth, labelFont: scaledFont)
        preferredFormSize = NSSize(width: effectiveWidth, height: metrics.totalHeight)

        if abs(frame.size.width - preferredFormSize.width) > 0.5
            || abs(frame.size.height - preferredFormSize.height) > 0.5
        {
            frame.size = preferredFormSize
        }
        applyLayoutMetrics(metrics)
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = DesignTokens.fontSmall(baseFontSize)
        label.alignment = labelAlignment
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        if let labelTextColor {
            label.textColor = labelTextColor
        }
        return label
    }

    private struct LayoutMetrics {
        let padX: CGFloat
        let padY: CGFloat
        let columnGap: CGFloat
        let rowGap: CGFloat
        let labelWidth: CGFloat
        let controlX: CGFloat
        let controlWidth: CGFloat
        let labelHeights: [CGFloat]
        let controlHeights: [CGFloat]
        let rowHeights: [CGFloat]
        let totalHeight: CGFloat
    }

    private func computeLayoutMetrics(forWidth totalWidth: CGFloat, labelFont: NSFont) -> LayoutMetrics {
        let padX = DesignTokens.scaledDimension(baseHorizontalPadding)
        let padY = DesignTokens.scaledDimension(baseVerticalPadding)
        let columnGap = DesignTokens.scaledDimension(baseColumnGap)
        let rowGap = GotooScaledSheetLayout.rowSpacing(baseRowSpacing)

        let availableInnerW = max(120, totalWidth - padX * 2)
        let labels = rows.map(\.label)
        for label in labels {
            label.preferredMaxLayoutWidth = 0
        }

        let rawLabelW = GotooScaledSheetLayout.labelWidth(for: labels, minimum: baseLabelWidth, padding: 6)
        let desiredMinControlW = max(120, DesignTokens.scaledDimension(baseMinControlWidth))
        let effectiveMinControlW = min(desiredMinControlW, floor(availableInnerW * 0.58))
        let maxLabelW = max(60, floor(availableInnerW - columnGap - effectiveMinControlW))
        let labelW = min(rawLabelW, maxLabelW)
        let controlX = padX + labelW + columnGap
        let controlW = max(80, totalWidth - controlX - padX)

        let singleLineLabelH = GotooScaledSheetLayout.singleLineHeight(for: labelFont)
        let minControlTextH = GotooScaledSheetLayout.singleLineHeight(for: labelFont, extraPadding: 8)

        var labelHeights: [CGFloat] = []
        var controlHeights: [CGFloat] = []
        var rowHeights: [CGFloat] = []
        labelHeights.reserveCapacity(rows.count)
        controlHeights.reserveCapacity(rows.count)
        rowHeights.reserveCapacity(rows.count)

        for row in rows {
            row.label.preferredMaxLayoutWidth = labelW
            let wrappedH = GotooScaledSheetLayout.wrappingTextHeight(
                for: row.label.stringValue,
                font: labelFont,
                width: labelW,
                minimum: singleLineLabelH
            )
            let labelH = max(singleLineLabelH, wrappedH)
            let controlH = max(
                GotooScaledSheetLayout.controlHeight(row.baseControlHeight),
                minControlTextH
            )
            let rowH = max(labelH, controlH)
            labelHeights.append(labelH)
            controlHeights.append(controlH)
            rowHeights.append(rowH)
        }

        let rowsTotalH = rowHeights.reduce(0, +)
        let gapsTotalH = CGFloat(max(0, rows.count - 1)) * rowGap
        let totalHeight = rows.isEmpty ? padY * 2 : padY * 2 + rowsTotalH + gapsTotalH

        return LayoutMetrics(
            padX: padX,
            padY: padY,
            columnGap: columnGap,
            rowGap: rowGap,
            labelWidth: labelW,
            controlX: controlX,
            controlWidth: controlW,
            labelHeights: labelHeights,
            controlHeights: controlHeights,
            rowHeights: rowHeights,
            totalHeight: totalHeight
        )
    }

    private func layoutRows(inWidth totalWidth: CGFloat) {
        let labelFont = DesignTokens.fontSmall(baseFontSize)
        let metrics = computeLayoutMetrics(forWidth: totalWidth, labelFont: labelFont)
        applyLayoutMetrics(metrics)
    }

    private func applyLayoutMetrics(_ metrics: LayoutMetrics) {
        guard !rows.isEmpty else { return }
        let topHeight = max(bounds.height, metrics.totalHeight)
        var cursorY = topHeight - metrics.padY
        for idx in rows.indices {
            let rowH = metrics.rowHeights[idx]
            let labelH = metrics.labelHeights[idx]
            let controlH = metrics.controlHeights[idx]
            cursorY -= rowH

            let labelY = cursorY + floor((rowH - labelH) / 2)
            let controlY = cursorY + floor((rowH - controlH) / 2)
            rows[idx].label.frame = NSRect(x: metrics.padX, y: labelY, width: metrics.labelWidth, height: labelH)
            rows[idx].control.frame = NSRect(x: metrics.controlX, y: controlY, width: metrics.controlWidth, height: controlH)

            cursorY -= metrics.rowGap
        }
    }
}

/// Gotoo 分段胶囊切换器（支持图标模式与文字标签模式）。
@MainActor
public final class GotooSegmentedPill: NSView, NSViewToolTipOwner, TextScaleResponsive {

    public struct Item: Sendable {
        public let title: String?
        public let symbol: String?
        public let tooltip: String
        public init(symbol: String, tooltip: String) {
            self.title = nil
            self.symbol = symbol
            self.tooltip = tooltip
        }
        public init(title: String, symbol: String? = nil, tooltip: String = "") {
            self.title = title
            self.symbol = symbol
            self.tooltip = tooltip.isEmpty ? title : tooltip
        }
    }

    public var onSelect: ((Int) -> Void)?
    public var isEnabled: Bool = true {
        didSet {
            if isEnabled != oldValue {
                if !isEnabled {
                    hoveredIndex = nil
                    showsKeyboardFocusRing = false
                }
                needsDisplay = true
            }
        }
    }
    public var selectedIndex: Int = 0 {
        didSet {
            if selectedIndex != oldValue {
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
                NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            }
        }
    }

    private var items: [Item] = []
    public var segmentCount: Int { items.count }
    private var hoveredIndex: Int?
    private var showsKeyboardFocusRing = false
    public var iconItemWidth: CGFloat = 28 {
        didSet {
            if iconItemWidth != oldValue {
                invalidateIntrinsicContentSize()
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    public convenience init(titles: [String], onSelect: ((Int) -> Void)? = nil) {
        self.init(frame: .zero)
        self.onSelect = onSelect
        configure(titles: titles)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(items: [Item]) {
        self.items = items
        if !items.isEmpty, selectedIndex >= items.count {
            selectedIndex = 0
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func configure(titles: [String]) {
        configure(items: titles.map { Item(title: $0) })
    }

    public func setTitle(_ title: String, at index: Int) {
        guard items.indices.contains(index) else { return }
        let old = items[index]
        let newTooltip = old.tooltip == old.title ? title : old.tooltip
        items[index] = Item(title: title, symbol: old.symbol, tooltip: newTooltip)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTextScale() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private var hasTextItems: Bool {
        items.contains { ($0.title?.isEmpty == false) }
    }

    public override var intrinsicContentSize: NSSize {
        let count = max(1, items.count)
        let scaledBaseH = DesignTokens.scaledDimension(26)
        if !hasTextItems {
            return NSSize(width: CGFloat(count) * iconItemWidth + 4, height: scaledBaseH)
        }
        let font = DesignTokens.fontMedium(11.5)
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 26 : max(scaledBaseH, lineH + 10)
        var maxSegW: CGFloat = 68
        for item in items {
            let textW = ((item.title ?? "") as NSString).size(withAttributes: [.font: font]).width
            let iconW: CGFloat = item.symbol != nil ? 17 : 0
            maxSegW = max(maxSegW, ceil(textW + iconW + 24))
        }
        return NSSize(width: maxSegW * CGFloat(count) + 4, height: h)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        let idx = index(at: convert(event.locationInWindow, from: nil))
        hoveredIndex = idx
        needsDisplay = true
        if let idx, let item = items[safe: idx] {
            GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: segmentRect(at: idx))
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        guard isEnabled else { return }
        let idx = index(at: convert(event.locationInWindow, from: nil))
        if idx != hoveredIndex {
            hoveredIndex = idx
            needsDisplay = true
            if let idx, let item = items[safe: idx] {
                GotooTooltipController.shared.schedule(text: item.tooltip, for: self, anchorRect: segmentRect(at: idx))
            } else {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        showsKeyboardFocusRing = false
        GotooTooltipController.shared.hide(for: self)
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = index(at: pt), items.indices.contains(idx) {
            selectedIndex = idx
            needsDisplay = true
            onSelect?(idx)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override var acceptsFirstResponder: Bool {
        isEnabled && !items.isEmpty && !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override var canBecomeKeyView: Bool {
        isEnabled && !items.isEmpty && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    private func showTooltipForFocusedSegment() {
        guard let item = items[safe: selectedIndex] else {
            GotooTooltipController.shared.hideForFocus(for: self)
            return
        }
        GotooTooltipController.shared.showForFocus(
            text: item.tooltip,
            for: self,
            anchorRect: segmentRect(at: selectedIndex)
        )
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        guard ok else { return false }
        let isKeyboardFocus = !isCurrentEventMouseClick()
        showsKeyboardFocusRing = isKeyboardFocus
        needsDisplay = true
        if isKeyboardFocus {
            scrollIntoEnclosingScrollViewIfNeeded()
            showTooltipForFocusedSegment()
        }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        GotooTooltipController.shared.hideForFocus(for: self)
        return super.resignFirstResponder()
    }

    public override func keyDown(with event: NSEvent) {
        guard isEnabled, !items.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 123 {  // Left arrow
            let next = max(0, selectedIndex - 1)
            if next != selectedIndex {
                selectedIndex = next
                onSelect?(next)
            }
            showTooltipForFocusedSegment()
            return
        }
        if event.keyCode == 124 {  // Right arrow
            let next = min(items.count - 1, selectedIndex + 1)
            if next != selectedIndex {
                selectedIndex = next
                onSelect?(next)
            }
            showTooltipForFocusedSegment()
            return
        }
        super.keyDown(with: event)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    public override func accessibilityValue() -> Any? {
        guard let item = items[safe: selectedIndex] else { return nil }
        return item.title ?? item.tooltip
    }

    public override func accessibilityChildren() -> [Any]? {
        items.enumerated().map { idx, item in
            let parsedTooltip = GotooTooltipController.parseTooltipLine(item.tooltip).label
            let segmentLabel: String
            if let title = item.title, !title.isEmpty {
                segmentLabel = title
            } else if !parsedTooltip.isEmpty {
                segmentLabel = parsedTooltip
            } else {
                segmentLabel = item.tooltip
            }
            return GotooAccessibilityProxyElement(
                hostView: self,
                role: .radioButton,
                localFrame: { [weak self] in self?.segmentRect(at: idx) ?? .zero },
                label: { segmentLabel },
                help: { item.tooltip.isEmpty ? nil : item.tooltip },
                value: { [weak self] in (self?.selectedIndex == idx) ? 1 : 0 },
                isSelected: { [weak self] in self?.selectedIndex == idx },
                onPress: { [weak self] in
                    guard let self, self.isEnabled, self.items.indices.contains(idx) else { return false }
                    self.selectedIndex = idx
                    self.needsDisplay = true
                    self.onSelect?(idx)
                    return true
                }
            )
        }
    }

    private func index(at point: NSPoint) -> Int? {
        guard bounds.contains(point), !items.isEmpty else { return nil }
        let innerW = max(1, bounds.width - 4)
        let segW = innerW / CGFloat(items.count)
        let raw = Int(floor((point.x - 2) / segW))
        return items.indices.contains(raw) ? raw : nil
    }

    private func segmentRect(at idx: Int) -> NSRect {
        let count = max(1, items.count)
        let innerW = max(1, bounds.width - 4)
        let segW = innerW / CGFloat(count)
        return NSRect(x: 2 + CGFloat(idx) * segW, y: 2, width: segW, height: max(10, bounds.height - 4))
    }

    public func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        if let idx = index(at: point), let item = items[safe: idx] {
            return item.tooltip
        }
        return ""
    }

    public override func layout() {
        super.layout()
        removeAllToolTips()
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        theme.tabTrackBackground.setFill()
        trackPath.fill()

        for (idx, item) in items.enumerated() {
            let rect = segmentRect(at: idx)
            let isSelected = (idx == selectedIndex)
            let isHovered = (idx == hoveredIndex)
            if isSelected {
                let pillRect = rect.insetBy(dx: 0.5, dy: 0.5)
                let pill = NSBezierPath(roundedRect: pillRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.30 : 0.10)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                (theme.isDark
                    ? (theme.surfaceRaised.blended(withFraction: 0.14, of: .white) ?? theme.surfaceRaised)
                    : theme.surfaceRaised).setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
                (theme.isDark ? theme.strokeStrong.withAlphaComponent(0.75) : theme.tabActiveBorder).setStroke()
                pill.lineWidth = DesignTokens.strokeHairline
                pill.stroke()
            } else if isHovered {
                theme.controlHover.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl).fill()
            }

            let scale = max(1.0, window?.backingScaleFactor ?? 2.0)

            let baseTint = isSelected ? theme.inkPrimary : theme.inkSecondary
            let tint = isEnabled ? baseTint : theme.inkTertiary
            let titleText = item.title ?? ""
            let hasTitle = !titleText.isEmpty
            let weight: NSFont.Weight = isSelected ? .semibold : .medium

            if hasTitle {
                let textFont = isSelected ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.5)
                let attrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: tint]
                GotooTextMetrics.drawOpticallyCenteredIconAndText(
                    symbolName: item.symbol,
                    symbolPointSize: isSelected ? 11.5 : 11,
                    symbolWeight: weight,
                    title: titleText,
                    attributes: attrs,
                    tint: tint,
                    in: rect,
                    horizontalInset: 5,
                    spacing: 5,
                    accessibilityDescription: item.tooltip,
                    isFlipped: false,
                    backingScale: scale
                )
            } else if let sym = item.symbol {
                GotooSymbolMetrics.drawCenteredSymbol(
                    sym,
                    pointSize: 12,
                    weight: weight,
                    tint: tint,
                    in: rect,
                    accessibilityDescription: item.tooltip,
                    backingScale: scale,
                    isFlipped: false
                )
            }
        }

        if showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self {
            let focusPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}

/// Gotoo 统一浮层圆角卡片容器（10pt 圆角 + 双层内外描边 + 柔和投影，兼容 Frame 布局与 Auto Layout）。
@MainActor
public final class GotooCardView: NSView {

    public var cornerRadius: CGFloat = DesignTokens.paneCornerRadius {
        didSet {
            applyTheme()
            needsLayout = true
        }
    }
    public var showsShadow: Bool = true {
        didSet { applyTheme() }
    }
    public var useSheetCanvasSurface: Bool = false {
        didSet { applyTheme() }
    }

    private let shadowHost = NSView(frame: .zero)
    private let cardContainer = NSView(frame: .zero)
    private let innerRimLayer = CALayer()

    public var contentContainer: NSView { cardContainer }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true

        shadowHost.wantsLayer = true
        shadowHost.autoresizingMask = [.width, .height]
        addSubview(shadowHost)

        cardContainer.wantsLayer = true
        cardContainer.layer?.masksToBounds = true
        cardContainer.layer?.borderWidth = DesignTokens.strokeHairline
        cardContainer.autoresizingMask = [.width, .height]
        shadowHost.addSubview(cardContainer)

        innerRimLayer.borderWidth = DesignTokens.strokeHairline
        cardContainer.layer?.addSublayer(innerRimLayer)

        applyTheme()
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowHost.frame = bounds
        cardContainer.frame = shadowHost.bounds
        innerRimLayer.frame = cardContainer.bounds
        innerRimLayer.cornerRadius = cornerRadius
        if showsShadow, bounds.width > 2, bounds.height > 2 {
            shadowHost.layer?.shadowPath = CGPath(
                roundedRect: shadowHost.bounds,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
        } else {
            shadowHost.layer?.shadowPath = nil
        }
        CATransaction.commit()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        cardContainer.layer?.cornerRadius = cornerRadius
        cardContainer.layer?.backgroundColor = (useSheetCanvasSurface ? theme.surfaceBackground : theme.surfaceRaised).cgColor
        cardContainer.layer?.borderColor = (theme.isDark ? theme.paneBorderOuter : theme.hairline).cgColor

        innerRimLayer.cornerRadius = cornerRadius
        innerRimLayer.isHidden = !theme.isDark
        innerRimLayer.borderColor = theme.paneInnerRim.cgColor

        if showsShadow {
            shadowHost.layer?.shadowColor = theme.shadowColor.cgColor
            shadowHost.layer?.shadowOpacity = theme.isDark ? 0.18 : 0.035
            shadowHost.layer?.shadowRadius = 2.5
            shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -1)
        } else {
            shadowHost.layer?.shadowOpacity = 0
            shadowHost.layer?.shadowRadius = 0
        }
    }
}

/// 负责承载外投影且自身不裁剪子视图的卡片宿主视图；在自身 `layout()` 时无动画同步 `shadowPath`。
@MainActor
public final class ShadowCardHostView: NSView {
    public var cornerRadius: CGFloat = DesignTokens.paneCornerRadius {
        didSet {
            if cornerRadius != oldValue {
                layer?.cornerRadius = cornerRadius
                needsLayout = true
            }
        }
    }
    public var showsShadow: Bool = true {
        didSet {
            if showsShadow != oldValue {
                needsLayout = true
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerRadius = cornerRadius
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        if showsShadow, bounds.width > 2, bounds.height > 2 {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        } else {
            layer?.shadowPath = nil
        }
        CATransaction.commit()
    }
}

/// 负责裁剪圆角与同步内描边高光框（`innerRimLayer`）的卡片容器；在自身 `layout()` 时无动画同步 `innerRimLayer.frame`。
@MainActor
public final class InnerRimCardView: NSView {
    public let innerRimLayer = CALayer()
    public var cornerRadius: CGFloat = DesignTokens.paneCornerRadius {
        didSet {
            if cornerRadius != oldValue {
                layer?.cornerRadius = cornerRadius
                needsLayout = true
            }
        }
    }
    public var rimInset: CGFloat = 0.75 {
        didSet {
            if rimInset != oldValue {
                needsLayout = true
            }
        }
    }
    public var rimBorderWidth: CGFloat = 0.75 {
        didSet {
            if rimBorderWidth != oldValue {
                innerRimLayer.borderWidth = rimBorderWidth
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = cornerRadius
        innerRimLayer.borderWidth = rimBorderWidth
        innerRimLayer.cornerRadius = max(0, cornerRadius - rimInset)
        layer?.addSublayer(innerRimLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        innerRimLayer.frame = bounds.insetBy(dx: rimInset, dy: rimInset)
        innerRimLayer.cornerRadius = max(0, cornerRadius - rimInset)
        CATransaction.commit()
    }
}

/// 面板卡片外框与阴影样式预设，统一管理停靠面板与浮动弹层的描边宽度、明暗边框色、内高光显隐与投影参数。
public struct PanelChromeStyle: Equatable, Sendable {
    public enum BorderColorRule: Equatable, Sendable {
        case paneBorderOuter
        case darkOuterLightHairline

        public func resolve(for theme: ResolvedTheme) -> NSColor {
            switch self {
            case .paneBorderOuter:
                return theme.paneBorderOuter
            case .darkOuterLightHairline:
                return theme.isDark ? theme.paneBorderOuter : theme.hairline
            }
        }
    }

    public enum ShadowOpacityRule: Equatable, Sendable {
        case themePane
        case fixed(dark: Float, light: Float)

        public func resolve(for theme: ResolvedTheme) -> Float {
            switch self {
            case .themePane:
                return theme.paneShadowOpacity
            case .fixed(let dark, let light):
                return theme.isDark ? dark : light
            }
        }
    }

    public let borderWidth: CGFloat
    public let borderColorRule: BorderColorRule
    public let hidesInnerRimInLightMode: Bool
    public let shadowRadius: CGFloat
    public let shadowOffset: CGSize
    public let shadowOpacityRule: ShadowOpacityRule

    public init(
        borderWidth: CGFloat,
        borderColorRule: BorderColorRule,
        hidesInnerRimInLightMode: Bool,
        shadowRadius: CGFloat,
        shadowOffset: CGSize,
        shadowOpacityRule: ShadowOpacityRule
    ) {
        self.borderWidth = borderWidth
        self.borderColorRule = borderColorRule
        self.hidesInnerRimInLightMode = hidesInnerRimInLightMode
        self.shadowRadius = shadowRadius
        self.shadowOffset = shadowOffset
        self.shadowOpacityRule = shadowOpacityRule
    }

    /// 停靠细描边样式（用于插件宿主与检查器面板）。
    public static let dockedHairline = PanelChromeStyle(
        borderWidth: DesignTokens.strokeHairline,
        borderColorRule: .darkOuterLightHairline,
        hidesInnerRimInLightMode: true,
        shadowRadius: 2.5,
        shadowOffset: CGSize(width: 0, height: -1),
        shadowOpacityRule: .fixed(dark: 0.16, light: 0.035)
    )

    /// 停靠抬升面板样式（用于底部 AI 面板与内置终端面板）。
    public static let dockedElevatedPane = PanelChromeStyle(
        borderWidth: 0.75,
        borderColorRule: .paneBorderOuter,
        hidesInnerRimInLightMode: false,
        shadowRadius: 4.5,
        shadowOffset: CGSize(width: 0, height: -2),
        shadowOpacityRule: .themePane
    )

    /// 浮动弹层样式（用于终端命令补全与历史检索浮层）。
    public static let floatingPopup = PanelChromeStyle(
        borderWidth: 0.75,
        borderColorRule: .paneBorderOuter,
        hidesInnerRimInLightMode: false,
        shadowRadius: 10,
        shadowOffset: CGSize(width: 0, height: -4),
        shadowOpacityRule: .fixed(dark: 0.42, light: 0.20)
    )
}

/// 组合外投影宿主（`ShadowCardHostView`）与内高光裁剪容器（`InnerRimCardView`）的通用圆角面板卡片。
@MainActor
public final class FramedPanelCardView: NSView {
    private let shadowHost = ShadowCardHostView(frame: .zero)
    private let cardContainer = InnerRimCardView(frame: .zero)

    private var lastAppliedTheme: ResolvedTheme?
    private var lastAppliedStyle: PanelChromeStyle?
    private var lastAppliedSurfaceColor: NSColor?
    private var lastAppliedBorderColorOverride: NSColor?

    public var contentContainer: NSView { cardContainer }
    public var innerRimFrame: NSRect { cardContainer.innerRimLayer.frame }
    public var cardContainerBounds: NSRect { cardContainer.bounds }

    internal var shadowHostForTesting: ShadowCardHostView { shadowHost }
    internal var cardContainerForTesting: InnerRimCardView { cardContainer }

    public var cornerRadius: CGFloat = DesignTokens.paneCornerRadius {
        didSet {
            if cornerRadius != oldValue {
                shadowHost.cornerRadius = cornerRadius
                cardContainer.cornerRadius = cornerRadius
            }
        }
    }

    public var showsShadow: Bool = true {
        didSet {
            guard showsShadow != oldValue else { return }
            shadowHost.showsShadow = showsShadow
            if let theme = lastAppliedTheme,
                let style = lastAppliedStyle,
                let surfaceColor = lastAppliedSurfaceColor
            {
                applyTheme(
                    theme,
                    style: style,
                    surfaceColor: surfaceColor,
                    borderColorOverride: lastAppliedBorderColorOverride
                )
            } else if !showsShadow {
                shadowHost.layer?.shadowOpacity = 0
                shadowHost.layer?.shadowRadius = 0
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false

        shadowHost.cornerRadius = cornerRadius
        shadowHost.showsShadow = showsShadow
        shadowHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowHost)

        cardContainer.cornerRadius = cornerRadius
        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(cardContainer)

        NSLayoutConstraint.activate([
            shadowHost.topAnchor.constraint(equalTo: topAnchor),
            shadowHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            shadowHost.bottomAnchor.constraint(equalTo: bottomAnchor),

            cardContainer.topAnchor.constraint(equalTo: shadowHost.topAnchor),
            cardContainer.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),
        ])
    }

    public func applyTheme(
        _ theme: ResolvedTheme,
        style: PanelChromeStyle,
        surfaceColor: NSColor,
        borderColorOverride: NSColor? = nil
    ) {
        lastAppliedTheme = theme
        lastAppliedStyle = style
        lastAppliedSurfaceColor = surfaceColor
        lastAppliedBorderColorOverride = borderColorOverride

        layer?.backgroundColor = NSColor.clear.cgColor
        if showsShadow {
            shadowHost.layer?.shadowColor = theme.shadowColor.cgColor
            shadowHost.layer?.shadowOpacity = style.shadowOpacityRule.resolve(for: theme)
            shadowHost.layer?.shadowRadius = style.shadowRadius
            shadowHost.layer?.shadowOffset = style.shadowOffset
        } else {
            shadowHost.layer?.shadowOpacity = 0
            shadowHost.layer?.shadowRadius = 0
        }

        cardContainer.layer?.backgroundColor = surfaceColor.cgColor
        cardContainer.layer?.borderWidth = style.borderWidth
        let resolvedBorderColor = borderColorOverride ?? style.borderColorRule.resolve(for: theme)
        cardContainer.layer?.borderColor = resolvedBorderColor.cgColor
        cardContainer.innerRimLayer.isHidden = style.hidesInnerRimInLightMode ? !theme.isDark : false
        cardContainer.innerRimLayer.borderColor = theme.paneInnerRim.cgColor
    }
}

/// 焦点感知单行无边框输入框：
/// 1. 保持 `isScrollable == true` 与单行配置，装配 `VerticallyCenteredTextFieldCell`。
/// 2. 在 `becomeFirstResponder()` 即刻同步聚焦态（而非等输入首字符），在 `textDidEndEditing(_:)` 失焦并忽略占位符更新。
/// 3. 在聚焦、字体或尺寸变化后自动重校准 active field editor。
@MainActor
public final class GotooFocusAwareTextField: NSTextField {

    public var onFocusChanged: ((Bool) -> Void)?
    public private(set) var isUpdatingPlaceholder = false
    public var isSuppressingResignFocus = false

    public override var font: NSFont? {
        didSet {
            if currentEditor() != nil {
                recenterEditorIfNeeded()
            }
        }
    }

    public override var placeholderString: String? {
        get { super.placeholderString }
        set {
            isUpdatingPlaceholder = true
            defer { isUpdatingPlaceholder = false }
            super.placeholderString = newValue
            if currentEditor() != nil {
                recenterEditorIfNeeded()
            }
        }
    }

    public override var placeholderAttributedString: NSAttributedString? {
        get { super.placeholderAttributedString }
        set {
            isUpdatingPlaceholder = true
            defer { isUpdatingPlaceholder = false }
            super.placeholderAttributedString = newValue
            if currentEditor() != nil {
                recenterEditorIfNeeded()
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDefaults()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        cell = VerticallyCenteredTextFieldCell(textCell: "")
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        maximumNumberOfLines = 1
        cell?.wraps = false
        cell?.isScrollable = true
    }

    public func recenterEditorIfNeeded() {
        VerticallyCenteredTextFieldCell.recenterActiveFieldEditor(in: self)
    }

    public func setTruncatedPlaceholder(_ text: String, font: NSFont, color: NSColor) {
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = .byTruncatingTail
        placeholderAttributedString = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para,
            ]
        )
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocusChanged?(true)
            recenterEditorIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.recenterEditorIfNeeded()
            }
        }
        return ok
    }

    public override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        if !isUpdatingPlaceholder && !isSuppressingResignFocus {
            onFocusChanged?(false)
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if currentEditor() != nil {
            recenterEditorIfNeeded()
        }
    }

    public override func layout() {
        super.layout()
        if currentEditor() != nil {
            recenterEditorIfNeeded()
        }
    }
}

/// Gotoo 胶囊搜索输入框（8pt 圆角胶囊底 + 放大镜图标 + GotooFocusAwareTextField + 一键清除）。
@MainActor
public final class GotooCapsuleSearchField: NSView, NSTextFieldDelegate, TextScaleResponsive {

    public var onTextChanged: ((String) -> Void)?
    public var onCommandSelector: ((Selector) -> Bool)?
    public let textField = GotooFocusAwareTextField(frame: .zero)

    public var stringValue: String {
        get { textField.stringValue }
        set {
            textField.stringValue = newValue
            updateClearButtonVisibility()
        }
    }

    public var themeOverride: ResolvedTheme? {
        didSet {
            applyResolvedTheme()
        }
    }

    private var storedPlaceholderString: String?
    private var explicitAccessibilityLabel: String?

    public var placeholderString: String? {
        get { storedPlaceholderString ?? textField.placeholderString ?? textField.placeholderAttributedString?.string }
        set {
            storedPlaceholderString = newValue
            updatePlaceholderAppearance(with: themeOverride ?? AppState.shared.resolvedTheme)
            syncAccessibilityLabel()
        }
    }

    let bgView = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 11.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("search.compact.searchIconA11y", defaultValue: "Search")
    )
    private let clearBtn = GotooPillButton(
        symbol: "xmark.circle.fill",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("search.compact.clearA11y", defaultValue: "Clear Search")
    )
    private var isFocusedField = false

    internal var clearButtonForTesting: GotooPillButton { clearBtn }
    internal var textFieldForTesting: NSTextField { textField }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        bgView.cornerRadius = DesignTokens.radiusControl
        bgView.borderWidth = DesignTokens.strokeHairline
        addSubview(bgView)

        bgView.addSubview(iconView)

        textField.font = DesignTokens.fontSmall(12)
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        textField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isFocusedField = focused
            self.applyResolvedTheme()
        }
        bgView.addSubview(textField)

        clearBtn.symbolPointSize = 11
        clearBtn.horizontalPadding = 3
        clearBtn.verticalPadding = 2
        clearBtn.target = self
        clearBtn.action = #selector(clearClicked)
        clearBtn.isHidden = true
        bgView.addSubview(clearBtn)

        syncAccessibilityLabel()
        applyResolvedTheme()
    }

    public override var intrinsicContentSize: NSSize {
        let font = textField.font ?? DesignTokens.fontSmall(12)
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 26
            : max(DesignTokens.scaledDimension(26), lineH + 10)
        return NSSize(width: 240, height: h)
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        bgView.frame = bounds
        iconView.frame = NSRect(x: 9, y: 0, width: 13, height: h)
        let clearSize = DesignTokens.minPointerTargetSize
        let rightPad: CGFloat = clearBtn.isHidden ? 8 : 28
        clearBtn.frame = NSRect(x: max(28, w - clearSize - 2), y: floor((h - clearSize) / 2), width: clearSize, height: clearSize)
        textField.frame = NSRect(x: 27, y: 0, width: max(40, w - 27 - rightPad), height: h)
    }

    public func applyTextScale() {
        if let cur = textField.font {
            textField.font = DesignTokens.remappedFont(from: cur)
        } else {
            textField.font = DesignTokens.fontSmall(12)
        }
        updatePlaceholderAppearance(with: themeOverride ?? AppState.shared.resolvedTheme)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme(_ overrideTheme: ResolvedTheme? = nil) {
        themeOverride = overrideTheme
    }

    private func applyResolvedTheme() {
        let theme = themeOverride ?? AppState.shared.resolvedTheme
        bgView.backgroundColor = isFocusedField ? theme.surfaceRaised : theme.controlBg
        bgView.borderColor =
            isFocusedField
            ? theme.accent.withAlphaComponent(0.85)
            : (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline.scalingAlpha(by: 0.75))
        bgView.borderWidth = isFocusedField ? 1.5 : (theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline)
        iconView.tintColor = theme.inkTertiary
        textField.textColor = theme.inkPrimary
        textField.appearance = themeOverride?.appearance
        if let cur = textField.font {
            textField.font = DesignTokens.remappedFont(from: cur)
        } else {
            textField.font = DesignTokens.fontSmall(12)
        }
        updatePlaceholderAppearance(with: theme)
        clearBtn.applyTheme(themeOverride)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updatePlaceholderAppearance(with theme: ResolvedTheme) {
        let placeholderText = storedPlaceholderString ?? textField.placeholderString ?? textField.placeholderAttributedString?.string
        guard let placeholderText, !placeholderText.isEmpty else {
            textField.placeholderAttributedString = nil
            textField.placeholderString = placeholderText
            return
        }
        let font = textField.font ?? DesignTokens.fontSmall(12)
        textField.setTruncatedPlaceholder(placeholderText, font: font, color: theme.inkTertiary)
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        isFocusedField = true
        applyResolvedTheme()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if textField.isUpdatingPlaceholder { return }
        isFocusedField = false
        applyResolvedTheme()
    }

    public func controlTextDidChange(_ obj: Notification) {
        updateClearButtonVisibility()
        onTextChanged?(textField.stringValue)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        onCommandSelector?(commandSelector) ?? false
    }

    private func updateClearButtonVisibility() {
        let shouldHide = textField.stringValue.isEmpty
        if clearBtn.isHidden != shouldHide {
            clearBtn.isHidden = shouldHide
            needsLayout = true
        }
    }

    @objc private func clearClicked() {
        textField.stringValue = ""
        updateClearButtonVisibility()
        onTextChanged?("")
    }

    private func resolvedAccessibilityLabel() -> String {
        if let explicit = explicitAccessibilityLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let placeholder = placeholderString?.trimmingCharacters(in: .whitespacesAndNewlines), !placeholder.isEmpty {
            return placeholder
        }
        return GotooL10n.text("commandPalette.search.iconA11y", defaultValue: "Search")
    }

    private func syncAccessibilityLabel() {
        textField.setAccessibilityLabel(resolvedAccessibilityLabel())
    }

    public override func isAccessibilityElement() -> Bool { false }

    public override func accessibilityLabel() -> String? {
        textField.accessibilityLabel() ?? resolvedAccessibilityLabel()
    }

    public override func setAccessibilityLabel(_ accessibilityLabel: String?) {
        explicitAccessibilityLabel = accessibilityLabel
        syncAccessibilityLabel()
    }

    public override func accessibilityTitleUIElement() -> Any? {
        textField.accessibilityTitleUIElement()
    }

    public override func setAccessibilityTitleUIElement(_ accessibilityTitleUIElement: Any?) {
        textField.setAccessibilityTitleUIElement(accessibilityTitleUIElement)
    }

    public override func accessibilityHelp() -> String? {
        textField.accessibilityHelp()
    }

    public override func setAccessibilityHelp(_ accessibilityHelp: String?) {
        textField.setAccessibilityHelp(accessibilityHelp)
    }
}

/// Gotoo 透明画布间隙分割视图：提供顺滑可拖拽分栏热区、单指点击分栏菜单与步进/比例调节而不绘制生硬分隔黑线。
public final class GotooCanvasSplitView: NSSplitView {
    private enum DividerMenuAction {
        case step(dividerIndex: Int, delta: CGFloat)
        case ratio(dividerIndex: Int, ratio: CGFloat)
        case equalize
    }

    private let customThickness: CGFloat

    /// 当首栏（如左侧边栏）被折叠/隐藏时，用于提供左边缘拉出拖拽热区的区域计算回调（坐标在当前 splitView 坐标系中）。
    public var collapsedLeadingEdgeDragRectProvider: ((GotooCanvasSplitView) -> NSRect)?
    /// 用户通过鼠标交互开始拖拽分栏（参数为 dividerIndex）时的回调。
    public var onInteractiveDragDidBegin: ((Int) -> Void)?
    /// 用户通过鼠标交互结束拖拽分栏（参数为 dividerIndex）时的回调。
    public var onInteractiveDragDidEnd: ((Int) -> Void)?
    /// 在折叠状态下的左边缘热区双击时的回调。
    public var onCollapsedLeadingEdgeDoubleClick: (() -> Void)?
    /// 双击分栏分隔线时的回调（参数为 dividerIndex）。
    public var onDividerDoubleClick: ((Int) -> Void)?
    /// 通过单点控制方法（步进、预设比例、均分）调整分栏位置后的回调。
    public var onProgrammaticDividerDidChange: ((Int) -> Void)?
    /// 单步调节的增量（默认 40pt）。
    public var stepIncrement: CGFloat = 40

    public init(frame frameRect: NSRect = .zero, dividerThickness: CGFloat = DesignTokens.paneGutter) {
        self.customThickness = dividerThickness
        super.init(frame: frameRect)
        arrangesAllSubviews = false
    }

    required init?(coder: NSCoder) {
        self.customThickness = DesignTokens.paneGutter
        super.init(coder: coder)
        arrangesAllSubviews = false
    }

    public override var dividerThickness: CGFloat { customThickness }
    public override var dividerColor: NSColor { .clear }
    public override func drawDivider(in rect: NSRect) {}

    public func dividerRect(at dividerIndex: Int) -> NSRect {
        guard dividerIndex >= 0 && dividerIndex < arrangedSubviews.count - 1 else { return .zero }
        let leading = arrangedSubviews[dividerIndex]
        let trailing = arrangedSubviews[dividerIndex + 1]
        guard !leading.isHidden,
            !trailing.isHidden,
            !isSubviewCollapsed(leading),
            !isSubviewCollapsed(trailing),
            bounds.width > 0,
            bounds.height > 0
        else {
            return .zero
        }
        if isVertical {
            return NSRect(x: leading.frame.maxX, y: 0, width: max(1, dividerThickness), height: bounds.height)
        } else {
            return NSRect(x: 0, y: leading.frame.maxY, width: bounds.width, height: max(1, dividerThickness))
        }
    }

    private func dividerHitBandRect(at dividerIndex: Int) -> NSRect {
        let dRect = dividerRect(at: dividerIndex)
        guard dRect.width > 0 && dRect.height > 0 else { return .zero }
        let minBand: CGFloat = 16
        if isVertical {
            let w = max(dRect.width, minBand)
            return NSRect(x: dRect.midX - w / 2, y: 0, width: w, height: dRect.height)
        } else {
            let h = max(dRect.height, minBand)
            return NSRect(x: 0, y: dRect.midY - h / 2, width: dRect.width, height: h)
        }
    }

    public func dividerPosition(at dividerIndex: Int) -> CGFloat? {
        guard dividerIndex >= 0 && dividerIndex < arrangedSubviews.count - 1 else { return nil }
        let leading = arrangedSubviews[dividerIndex]
        return isVertical ? leading.frame.maxX : leading.frame.maxY
    }

    public func clampedDividerPosition(_ proposed: CGFloat, at dividerIndex: Int) -> CGFloat? {
        guard dividerIndex >= 0 && dividerIndex < arrangedSubviews.count - 1 else { return nil }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return nil }
        let leading = arrangedSubviews[dividerIndex]
        let trailing = arrangedSubviews[dividerIndex + 1]
        let minBase: CGFloat =
            dividerIndex == 0
            ? 0
            : (isVertical ? leading.frame.minX : leading.frame.minY)
        let trailingMax = isVertical ? trailing.frame.maxX : trailing.frame.maxY
        let maxBase =
            trailingMax > minBase + dividerThickness
            ? (trailingMax - dividerThickness)
            : max(minBase, total - dividerThickness)
        let minCoord = delegate?.splitView?(self, constrainMinCoordinate: minBase, ofSubviewAt: dividerIndex) ?? minBase
        let maxCoord = delegate?.splitView?(self, constrainMaxCoordinate: maxBase, ofSubviewAt: dividerIndex) ?? maxBase
        let low = min(minCoord, maxCoord)
        let high = max(minCoord, maxCoord)
        return min(high, max(low, proposed))
    }

    @discardableResult
    public func stepDivider(at dividerIndex: Int = 0, delta: CGFloat) -> CGFloat? {
        guard dividerIndex >= 0 && dividerIndex < arrangedSubviews.count - 1 else { return nil }
        let leading = arrangedSubviews[dividerIndex]
        let minBase: CGFloat =
            dividerIndex == 0
            ? 0
            : (isVertical ? leading.frame.minX : leading.frame.minY)
        let current: CGFloat
        if leading.isHidden || isSubviewCollapsed(leading) {
            current = minBase
        } else {
            current = isVertical ? leading.frame.maxX : leading.frame.maxY
        }
        guard let clamped = clampedDividerPosition(current + delta, at: dividerIndex) else { return nil }
        if (leading.isHidden || isSubviewCollapsed(leading)) && clamped > minBase {
            leading.isHidden = false
        }
        setPosition(clamped, ofDividerAt: dividerIndex)
        layoutSubtreeIfNeeded()
        onProgrammaticDividerDidChange?(dividerIndex)
        return clamped
    }

    @discardableResult
    public func setDividerRatio(_ ratio: CGFloat, at dividerIndex: Int = 0) -> CGFloat? {
        guard dividerIndex >= 0 && dividerIndex < arrangedSubviews.count - 1 else { return nil }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return nil }
        let clampedRatio = min(1.0, max(0.0, ratio))
        let leading = arrangedSubviews[dividerIndex]
        let trailing = arrangedSubviews[dividerIndex + 1]
        let minBase: CGFloat =
            dividerIndex == 0
            ? 0
            : (isVertical ? leading.frame.minX : leading.frame.minY)
        let trailingMax = isVertical ? trailing.frame.maxX : trailing.frame.maxY
        let maxBase =
            trailingMax > minBase + dividerThickness
            ? (trailingMax - dividerThickness)
            : max(minBase, total - dividerThickness)
        let proposed = minBase + round((maxBase - minBase) * clampedRatio)
        guard let clamped = clampedDividerPosition(proposed, at: dividerIndex) else { return nil }
        if (leading.isHidden || isSubviewCollapsed(leading)) && clamped > minBase {
            leading.isHidden = false
        }
        setPosition(clamped, ofDividerAt: dividerIndex)
        layoutSubtreeIfNeeded()
        onProgrammaticDividerDidChange?(dividerIndex)
        return clamped
    }

    public func equalizeDividers() {
        let count = arrangedSubviews.count
        guard count >= 2 else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return }
        let usable = max(0, total - dividerThickness * CGFloat(count - 1))
        let each = floor(usable / CGFloat(count))
        for idx in 0..<(count - 1) {
            let proposed = each * CGFloat(idx + 1) + dividerThickness * CGFloat(idx)
            if let clamped = clampedDividerPosition(proposed, at: idx) {
                setPosition(clamped, ofDividerAt: idx)
            }
        }
        layoutSubtreeIfNeeded()
        for idx in 0..<(count - 1) {
            onProgrammaticDividerDidChange?(idx)
        }
    }

    public func dividerActionMenu(forDividerAt dividerIndex: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let step = Int(stepIncrement.rounded())
        let shrinkTitle =
            isVertical
            ? String(
                format: GotooL10n.text("splitDivider.shrinkLeftFormat", defaultValue: "Shrink Left (%lldpt)"),
                Int64(step)
            )
            : String(
                format: GotooL10n.text("splitDivider.shrinkUpFormat", defaultValue: "Shrink Up (%lldpt)"),
                Int64(step)
            )
        let growTitle =
            isVertical
            ? String(
                format: GotooL10n.text("splitDivider.growRightFormat", defaultValue: "Widen Right (%lldpt)"),
                Int64(step)
            )
            : String(
                format: GotooL10n.text("splitDivider.growDownFormat", defaultValue: "Grow Down (%lldpt)"),
                Int64(step)
            )

        let shrinkItem = NSMenuItem(title: shrinkTitle, action: #selector(handleDividerMenuAction(_:)), keyEquivalent: "")
        shrinkItem.target = self
        shrinkItem.representedObject = DividerMenuAction.step(dividerIndex: dividerIndex, delta: -stepIncrement)
        shrinkItem.toolTip = shrinkTitle
        menu.addItem(shrinkItem)

        let growItem = NSMenuItem(title: growTitle, action: #selector(handleDividerMenuAction(_:)), keyEquivalent: "")
        growItem.target = self
        growItem.representedObject = DividerMenuAction.step(dividerIndex: dividerIndex, delta: stepIncrement)
        growItem.toolTip = growTitle
        menu.addItem(growItem)

        menu.addItem(.separator())

        let presets: [(String, CGFloat)] = [
            ("25% / 75%", 0.25),
            ("33% / 67%", 1.0 / 3.0),
            (GotooL10n.text("splitDivider.ratioEqual", defaultValue: "50% / 50% (Equal)"), 0.5),
            ("67% / 33%", 2.0 / 3.0),
            ("75% / 25%", 0.75),
        ]
        for (title, ratio) in presets {
            let item = NSMenuItem(title: title, action: #selector(handleDividerMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = DividerMenuAction.ratio(dividerIndex: dividerIndex, ratio: ratio)
            item.toolTip = String(
                format: GotooL10n.text("splitDivider.setRatioTooltipFormat", defaultValue: "Set split ratio to %@"),
                title
            )
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let eqItem = NSMenuItem(
            title: GotooL10n.text("splitDivider.resetEqual", defaultValue: "Equalize Panes"),
            action: #selector(handleDividerMenuAction(_:)),
            keyEquivalent: ""
        )
        eqItem.target = self
        eqItem.representedObject = DividerMenuAction.equalize
        eqItem.toolTip = GotooL10n.text("splitDivider.resetEqualTooltip", defaultValue: "Distribute all split panes evenly")
        menu.addItem(eqItem)

        return menu
    }

    @objc private func handleDividerMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? DividerMenuAction else { return }
        switch action {
        case .step(let dividerIndex, let delta):
            stepDivider(at: dividerIndex, delta: delta)
        case .ratio(let dividerIndex, let ratio):
            setDividerRatio(ratio, at: dividerIndex)
        case .equalize:
            equalizeDividers()
        }
    }

    public var collapsedLeadingEdgeDragRect: NSRect {
        guard isVertical,
            arrangedSubviews.count >= 2,
            let leading = arrangedSubviews.first,
            (isSubviewCollapsed(leading) || leading.isHidden),
            let rect = collapsedLeadingEdgeDragRectProvider?(self),
            rect.width > 0,
            rect.height > 0
        else {
            return .zero
        }
        return rect
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        let rect = collapsedLeadingEdgeDragRect
        if rect.width > 0 && rect.height > 0 {
            addCursorRect(rect, cursor: .resizeRight)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        let rect = collapsedLeadingEdgeDragRect
        if rect.width > 0 && rect.height > 0 {
            if rect.contains(localPoint) {
                return self
            }
        }
        return super.hitTest(point)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let localPoint = convert(event.locationInWindow, from: nil)
        for idx in 0..<max(0, arrangedSubviews.count - 1) {
            if dividerHitBandRect(at: idx).contains(localPoint) {
                return dividerActionMenu(forDividerAt: idx)
            }
        }
        return super.menu(for: event)
    }

    public func applyCollapsedLeadingEdgeDrag(toX x: CGFloat) {
        guard isVertical,
            arrangedSubviews.count >= 2,
            let leading = arrangedSubviews.first
        else { return }
        let minCoord = delegate?.splitView?(self, constrainMinCoordinate: 0, ofSubviewAt: 0) ?? DesignTokens.sidebarCompactRailWidth
        let maxCoord = delegate?.splitView?(self, constrainMaxCoordinate: bounds.width, ofSubviewAt: 0) ?? bounds.width
        let collapseThreshold = minCoord * 0.5
        if x >= collapseThreshold {
            if leading.isHidden || isSubviewCollapsed(leading) {
                leading.isHidden = false
            }
            let pos = min(maxCoord, max(minCoord, x))
            setPosition(pos, ofDividerAt: 0)
            layoutSubtreeIfNeeded()
        } else {
            if !leading.isHidden || !isSubviewCollapsed(leading) {
                setPosition(0, ofDividerAt: 0)
                leading.isHidden = true
                layoutSubtreeIfNeeded()
            }
        }
    }

    public override func mouseDown(with event: NSEvent) {
        let localDown = convert(event.locationInWindow, from: nil)
        let edgeRect = collapsedLeadingEdgeDragRect
        if edgeRect.width > 0 && edgeRect.contains(localDown) {
            guard let window else { return }
            let startX = localDown.x
            var didDrag = false
            onInteractiveDragDidBegin?(0)
            NSCursor.resizeRight.push()
            defer { NSCursor.pop() }
            window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { nextEvent, stop in
                guard let nextEvent else {
                    stop.pointee = true
                    return
                }
                switch nextEvent.type {
                case .leftMouseDragged:
                    let pt = self.convert(nextEvent.locationInWindow, from: nil)
                    if !didDrag && abs(pt.x - startX) >= 3 {
                        didDrag = true
                    }
                    if didDrag {
                        self.applyCollapsedLeadingEdgeDrag(toX: pt.x)
                        if let first = self.arrangedSubviews.first,
                            !self.isSubviewCollapsed(first),
                            !first.isHidden
                        {
                            NSCursor.resizeLeftRight.set()
                        } else {
                            NSCursor.resizeRight.set()
                        }
                    }
                case .leftMouseUp:
                    stop.pointee = true
                default:
                    break
                }
            }
            onInteractiveDragDidEnd?(0)
            if !didDrag && event.clickCount == 2 {
                onCollapsedLeadingEdgeDoubleClick?()
            }
            window.invalidateCursorRects(for: self)
            return
        }

        if isVertical,
            arrangedSubviews.count >= 2,
            event.clickCount == 2,
            let onDividerDoubleClick
        {
            for idx in 0..<(arrangedSubviews.count - 1) where dividerHitBandRect(at: idx).contains(localDown) {
                onDividerDoubleClick(idx)
                return
            }
        }

        if isVertical,
            arrangedSubviews.count >= 2,
            (onInteractiveDragDidBegin != nil || onInteractiveDragDidEnd != nil)
        {
            onInteractiveDragDidBegin?(0)
            super.mouseDown(with: event)
            onInteractiveDragDidEnd?(0)
            window?.invalidateCursorRects(for: self)
            return
        }

        super.mouseDown(with: event)
    }
}

/// 列表/分栏视图橡皮筋框选半透明矩形覆盖层。
@MainActor
private final class MarqueeSelectionOverlayView: NSView {
    override var frame: NSRect {
        didSet { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 0 && rect.height > 0 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
        theme.accent.withAlphaComponent(0.14).setFill()
        path.fill()
        theme.accent.withAlphaComponent(0.75).setStroke()
        path.lineWidth = 1.0
        path.stroke()
    }
}

/// 统一的 NSTableView Shift / Command 点击与橡皮筋框选控制器（适配列表视图与分栏视图）。
@MainActor
public final class TableMarqueeSelectionController {
    public private(set) var selectionAnchorRow: Int?
    private var marqueeOverlay: MarqueeSelectionOverlayView?

    public init() {}

    public func resetAnchor() {
        selectionAnchorRow = nil
    }

    public func noteSingleRowSelection(_ row: Int) {
        selectionAnchorRow = row >= 0 ? row : nil
    }

    private func isRowSelectable(_ tableView: NSTableView, row: Int) -> Bool {
        guard row >= 0, row < tableView.numberOfRows else { return false }
        return tableView.delegate?.tableView?(tableView, shouldSelectRow: row) ?? true
    }

    public func applyClickSelection(in tableView: NSTableView, row: Int, modifiers: NSEvent.ModifierFlags) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        guard isRowSelectable(tableView, row: row) else {
            if !flags.contains(.command) && !flags.contains(.shift) {
                tableView.deselectAll(nil)
                selectionAnchorRow = nil
            }
            return
        }

        if flags.contains(.shift) {
            let anchor =
                selectionAnchorRow.flatMap { isRowSelectable(tableView, row: $0) ? $0 : nil }
                ?? tableView.selectedRowIndexes.first
                ?? row
            var rangeSelection = IndexSet()
            for r in min(anchor, row)...max(anchor, row) where isRowSelectable(tableView, row: r) {
                rangeSelection.insert(r)
            }
            let next =
                flags.contains(.command)
                ? tableView.selectedRowIndexes.union(rangeSelection)
                : rangeSelection
            tableView.selectRowIndexes(next, byExtendingSelection: false)
            selectionAnchorRow = anchor
        } else if flags.contains(.command) {
            var next = tableView.selectedRowIndexes
            if next.contains(row) {
                next.remove(row)
            } else {
                next.insert(row)
            }
            tableView.selectRowIndexes(next, byExtendingSelection: false)
            selectionAnchorRow = row
        } else {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selectionAnchorRow = row
        }
    }

    public func applyMarqueeSelection(
        in tableView: NSTableView,
        from startPoint: NSPoint,
        to currentPoint: NSPoint,
        baseSelection: IndexSet,
        modifiers: NSEvent.ModifierFlags
    ) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        let rect = NSRect(
            x: min(startPoint.x, currentPoint.x),
            y: min(startPoint.y, currentPoint.y),
            width: max(1, abs(currentPoint.x - startPoint.x)),
            height: max(1, abs(currentPoint.y - startPoint.y))
        )
        let candidateRange = tableView.rows(in: rect)
        var hitRows = IndexSet()
        if candidateRange.length > 0 {
            let end = candidateRange.location + candidateRange.length
            for r in candidateRange.location..<end where isRowSelectable(tableView, row: r) {
                if tableView.rect(ofRow: r).intersects(rect) {
                    hitRows.insert(r)
                }
            }
        }

        let next: IndexSet
        if flags.contains(.command) {
            next = baseSelection.symmetricDifference(hitRows)
        } else if flags.contains(.shift) {
            next = baseSelection.union(hitRows)
        } else {
            next = hitRows
        }

        if tableView.selectedRowIndexes != next {
            tableView.selectRowIndexes(next, byExtendingSelection: false)
        }
        if selectionAnchorRow == nil {
            selectionAnchorRow = hitRows.first
        }
    }

    public func handleMouseDown(
        in tableView: NSTableView,
        event: NSEvent,
        isBlankRowPoint: (Int, NSPoint) -> Bool
    ) -> Bool {
        guard tableView.allowsMultipleSelection else { return false }

        let downPt = tableView.convert(event.locationInWindow, from: nil)
        let hitRow = tableView.row(at: downPt)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let selectable = isRowSelectable(tableView, row: hitRow)

        if event.clickCount >= 2 && selectable {
            return false
        }

        let isHitRowSelected = selectable && tableView.isRowSelected(hitRow)
        let shouldIntercept: Bool
        if !selectable {
            shouldIntercept = true
        } else if !isHitRowSelected {
            shouldIntercept = isBlankRowPoint(hitRow, downPt) || flags.contains(.command) || flags.contains(.shift)
        } else {
            shouldIntercept = flags.contains(.command) || flags.contains(.shift)
        }

        guard shouldIntercept else { return false }

        guard let window = tableView.window else {
            applyClickSelection(in: tableView, row: hitRow, modifiers: flags)
            return true
        }
        if window.firstResponder !== tableView {
            window.makeFirstResponder(tableView)
        }

        let baseSelection = tableView.selectedRowIndexes
        var didMarqueeDrag = false

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { nextEvent, stop in
            guard let nextEvent else {
                stop.pointee = true
                return
            }
            switch nextEvent.type {
            case .leftMouseDragged:
                tableView.autoscroll(with: nextEvent)
                let curPt = tableView.convert(nextEvent.locationInWindow, from: nil)
                if !didMarqueeDrag && hypot(curPt.x - downPt.x, curPt.y - downPt.y) >= 4.0 {
                    didMarqueeDrag = true
                    let overlay = MarqueeSelectionOverlayView(frame: .zero)
                    tableView.addSubview(overlay)
                    self.marqueeOverlay = overlay
                }
                if didMarqueeDrag {
                    let rawRect = NSRect(
                        x: min(downPt.x, curPt.x),
                        y: min(downPt.y, curPt.y),
                        width: max(1, abs(curPt.x - downPt.x)),
                        height: max(1, abs(curPt.y - downPt.y))
                    )
                    self.marqueeOverlay?.frame = rawRect.intersection(tableView.bounds)
                    self.applyMarqueeSelection(
                        in: tableView,
                        from: downPt,
                        to: curPt,
                        baseSelection: baseSelection,
                        modifiers: flags
                    )
                }
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        marqueeOverlay?.removeFromSuperview()
        marqueeOverlay = nil

        if !didMarqueeDrag {
            applyClickSelection(in: tableView, row: hitRow, modifiers: flags)
        }
        return true
    }
}

// MARK: - Gotoo 表单控件（开关、胶囊输入框、下拉选择器）

/// 二态切换控件基类：封装悬停/按压/键盘焦点环、追踪区域、鼠标与空格键交互、VoiceOver 与动作派发。
@MainActor
public class GotooBinaryToggleControl: NSControl {

    public var onToggle: ((Bool) -> Void)?

    fileprivate var binaryValue: Bool = false {
        didSet {
            if binaryValue != oldValue {
                needsDisplay = true
            }
        }
    }
    fileprivate var isHovered = false
    fileprivate var isPressed = false
    fileprivate var showsKeyboardFocusRing = false

    fileprivate var shouldDrawKeyboardFocusRing: Bool {
        showsKeyboardFocusRing && isEnabled && window?.isKeyWindow == true && window?.firstResponder === self
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var acceptsFirstResponder: Bool { isEnabled && !isCurrentEventMouseClick() }

    public override var canBecomeKeyView: Bool {
        isEnabled && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override func becomeFirstResponder() -> Bool {
        showsKeyboardFocusRing = !isCurrentEventMouseClick()
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    public override func accessibilityValue() -> Any? { binaryValue ? 1 : 0 }
    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        toggleValue()
        return true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        showsKeyboardFocusRing = false
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside {
            toggleValue()
        } else {
            needsDisplay = true
        }
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && isEnabled {  // Space
            toggleValue()
            return
        }
        super.keyDown(with: event)
    }

    fileprivate func toggleValue() {
        binaryValue.toggle()
        needsDisplay = true
        onToggle?(binaryValue)
        if let action, let target {
            NSApp.sendAction(action, to: target, from: self)
        }
    }
}

/// Gotoo 胶囊滑动开关（34 × 19pt）。
@MainActor
public final class GotooToggleSwitch: GotooBinaryToggleControl {

    public var isOn: Bool {
        get { binaryValue }
        set { binaryValue = newValue }
    }

    public convenience init(isOn: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        self.init(frame: NSRect(x: 0, y: 0, width: 36, height: DesignTokens.minPointerTarget))
        self.isOn = isOn
        self.onToggle = onToggle
    }

    public override var intrinsicContentSize: NSSize { NSSize(width: 36, height: DesignTokens.minPointerTarget) }

    public override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }

    public func applyTheme() {
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trackRect = NSRect(
            x: floor((bounds.width - 36) / 2),
            y: floor((bounds.height - 20) / 2),
            width: 36,
            height: 20
        )
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackRect.height / 2, yRadius: trackRect.height / 2)

        let bg: NSColor
        if !isEnabled {
            bg = isOn ? theme.accent.withAlphaComponent(0.45) : theme.controlBg.scalingAlpha(by: 0.6)
        } else if isOn {
            bg = isPressed ? theme.accent.withAlphaComponent(0.82) : (isHovered ? theme.accent.withAlphaComponent(0.92) : theme.accent)
        } else {
            let offAlpha: CGFloat = isPressed ? 0.22 : (isHovered ? 0.19 : (theme.isDark ? 0.16 : 0.14))
            bg = theme.inkPrimary.withAlphaComponent(offAlpha)
        }
        bg.setFill()
        trackPath.fill()

        if !isOn {
            (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline.scalingAlpha(by: 0.9)).setStroke()
            trackPath.lineWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
            trackPath.stroke()
        }

        let knobW: CGFloat = isPressed ? 18 : 16
        let knobH: CGFloat = 16
        let knobX = isOn ? (trackRect.maxX - 2 - knobW) : (trackRect.minX + 2)
        let knobRect = NSRect(x: knobX, y: trackRect.minY + 2, width: knobW, height: knobH)
        let knobPath = NSBezierPath(roundedRect: knobRect, xRadius: knobH / 2, yRadius: knobH / 2)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.35 : 0.18)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        let knobColor: NSColor = isEnabled ? theme.sliderKnobFill : theme.sliderKnobFillDisabled
        knobColor.setFill()
        knobPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        if shouldDrawKeyboardFocusRing {
            let focusPath = NSBezierPath(
                roundedRect: trackRect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: (trackRect.height - 1) / 2,
                yRadius: (trackRect.height - 1) / 2
            )
            theme.accent.setStroke()
            focusPath.lineWidth = 1.75
            focusPath.stroke()
        }
    }
}

/// Gotoo 8pt 圆角胶囊文本输入框（支持明文/密码、焦点高亮边与即时回调）。
@MainActor
public final class GotooCapsuleTextField: NSView, NSTextFieldDelegate, TextScaleResponsive {

    public var onTextChanged: ((String) -> Void)?
    public var onEndEditing: ((String) -> Void)?
    public var onSubmit: ((String) -> Void)?
    public let textField: NSTextField

    public var stringValue: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    public var placeholderString: String? {
        get { textField.placeholderString }
        set { textField.placeholderString = newValue }
    }

    public var font: NSFont? {
        get { textField.font }
        set { textField.font = newValue }
    }

    public var isEditable: Bool {
        get { desiredEditable }
        set {
            desiredEditable = newValue
            textField.isEditable = newValue && _isEnabled
            applyTheme()
        }
    }

    public var isTextSelectable: Bool {
        get { desiredSelectable }
        set {
            desiredSelectable = newValue
            textField.isSelectable = newValue && _isEnabled
        }
    }

    public var lineBreakMode: NSLineBreakMode {
        get { textField.lineBreakMode }
        set {
            textField.lineBreakMode = newValue
            textField.cell?.lineBreakMode = newValue
        }
    }

    public var alignment: NSTextAlignment {
        get { textField.alignment }
        set { textField.alignment = newValue }
    }

    public var isEnabled: Bool {
        get { _isEnabled }
        set {
            _isEnabled = newValue
            // Keep NSTextField enabled so AppKit doesn't double-dim inkTertiary below WCAG AA.
            textField.isEnabled = true
            textField.isEditable = desiredEditable && newValue
            textField.isSelectable = desiredSelectable && newValue
            textField.refusesFirstResponder = !newValue
            if let f = textField as? CapsuleInnerTextField {
                f.accessibilityEnabledOverride = newValue
            } else if let f = textField as? CapsuleInnerSecureTextField {
                f.accessibilityEnabledOverride = newValue
            }
            if !newValue && textField.currentEditor() != nil {
                window?.makeFirstResponder(nil)
            }
            alphaValue = 1.0
            applyTheme()
        }
    }

    public var borderlessReadOnly: Bool = false {
        didSet {
            if borderlessReadOnly != oldValue {
                applyTheme()
            }
        }
    }

    public var showsBorderOnlyWhenFocused: Bool = false {
        didSet {
            if showsBorderOnlyWhenFocused != oldValue {
                applyTheme()
            }
        }
    }

    public var showsValidationError: Bool = false {
        didSet {
            if showsValidationError != oldValue {
                applyTheme()
            }
        }
    }

    private let bgView = BackgroundView(frame: .zero)
    private var isFocusedField = false
    private var _isEnabled = true
    private var desiredEditable = true
    private var desiredSelectable = true

    public init(secure: Bool = false, frame frameRect: NSRect = .zero) {
        if secure {
            let f = CapsuleInnerSecureTextField(frame: .zero)
            self.textField = f
        } else {
            let f = CapsuleInnerTextField(frame: .zero)
            self.textField = f
        }
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        self.textField = CapsuleInnerTextField(frame: .zero)
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        bgView.cornerRadius = DesignTokens.radiusControl
        bgView.borderWidth = DesignTokens.strokeHairline
        addSubview(bgView)

        textField.cell =
            (textField is NSSecureTextField)
            ? VerticallyCenteredSecureTextFieldCell(textCell: "")
            : VerticallyCenteredTextFieldCell(textCell: "")
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = DesignTokens.fontSmall(12)
        textField.maximumNumberOfLines = 1
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        if let f = textField as? CapsuleInnerTextField {
            f.onFirstResponderChange = { [weak self] focused in
                self?.handleFirstResponderChange(focused)
            }
        } else if let f = textField as? CapsuleInnerSecureTextField {
            f.onFirstResponderChange = { [weak self] focused in
                self?.handleFirstResponderChange(focused)
            }
        }
        bgView.addSubview(textField)
        syncChildFrames()
        applyTheme()
    }

    private func handleFirstResponderChange(_ focused: Bool) {
        isFocusedField = focused
        syncChildFrames()
        applyTheme()
        if focused {
            recenterActiveFieldEditorIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.recenterActiveFieldEditorIfNeeded()
            }
        }
    }

    public override var intrinsicContentSize: NSSize {
        let font = textField.font ?? DesignTokens.fontSmall(12)
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 28
            : max(DesignTokens.scaledDimension(28), lineH + 10)
        return NSSize(width: 240, height: h)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncChildFrames()
    }

    public override func layout() {
        super.layout()
        syncChildFrames()
    }

    private func syncChildFrames() {
        bgView.frame = bounds
        let leadingPad: CGFloat = (showsBorderOnlyWhenFocused && !isFocusedField) ? 0 : 10
        let tfRect = NSRect(
            x: leadingPad,
            y: 0,
            width: max(40, bounds.width - leadingPad * 2),
            height: bounds.height
        )
        if textField.frame != tfRect {
            textField.frame = tfRect
        }
        recenterActiveFieldEditorIfNeeded()
    }

    private func recenterActiveFieldEditorIfNeeded() {
        VerticallyCenteredTextFieldCell.recenterActiveFieldEditor(in: textField)
    }

    public func applyTextScale() {
        if let cur = textField.font {
            textField.font = DesignTokens.remappedFont(from: cur)
        } else {
            textField.font = DesignTokens.fontSmall(12)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        if let cur = textField.font {
            textField.font = DesignTokens.remappedFont(from: cur)
        } else {
            textField.font = DesignTokens.fontSmall(12)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        let theme = AppState.shared.resolvedTheme
        let enabled = _isEnabled
        if borderlessReadOnly && !desiredEditable {
            bgView.backgroundColor = theme.controlBg
            bgView.borderColor = .clear
            bgView.borderWidth = 0
            textField.textColor = enabled ? theme.inkPrimary : theme.inkTertiary
            return
        }
        if showsBorderOnlyWhenFocused && !isFocusedField {
            bgView.backgroundColor = .clear
            bgView.borderColor = .clear
            bgView.borderWidth = 0
            textField.textColor = enabled ? theme.inkPrimary : theme.inkTertiary
            return
        }
        let editableBg = theme.inputBackground
        bgView.backgroundColor = (desiredEditable && enabled) ? editableBg : theme.surfaceBackground
        if !enabled {
            bgView.borderColor = theme.hairline.scalingAlpha(by: 0.65)
            bgView.borderWidth = DesignTokens.strokeHairline
            textField.textColor = theme.inkTertiary.blendedToEnsureContrast(
                over: theme.surfaceBackground,
                minimumRatio: 4.6,
                target: theme.inkSecondary
            )
        } else if showsValidationError {
            bgView.borderColor = theme.danger
            bgView.borderWidth = isFocusedField ? 1.25 : DesignTokens.strokeRegular
            textField.textColor = theme.inkPrimary
        } else if isFocusedField {
            bgView.borderColor = theme.accent.withAlphaComponent(0.78)
            bgView.borderWidth = 1.25
            textField.textColor = theme.inkPrimary
        } else {
            let idleStroke = theme.controlBorder
            bgView.borderColor = desiredEditable ? idleStroke : theme.hairline
            bgView.borderWidth = desiredEditable ? 0.75 : DesignTokens.strokeHairline
            textField.textColor = theme.inkPrimary
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?(textField.stringValue)
            return false
        }
        return false
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        isFocusedField = true
        applyTheme()
        recenterActiveFieldEditorIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.recenterActiveFieldEditorIfNeeded()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(textField.stringValue)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        isFocusedField = false
        applyTheme()
        onEndEditing?(textField.stringValue)
    }

    public override func isAccessibilityElement() -> Bool { false }
    public override func isAccessibilityEnabled() -> Bool { _isEnabled }
    public override func accessibilityLabel() -> String? { textField.accessibilityLabel() }
    public override func setAccessibilityLabel(_ accessibilityLabel: String?) {
        textField.setAccessibilityLabel(accessibilityLabel)
    }
    public override func accessibilityTitleUIElement() -> Any? { textField.accessibilityTitleUIElement() }
    public override func setAccessibilityTitleUIElement(_ accessibilityTitleUIElement: Any?) {
        textField.setAccessibilityTitleUIElement(accessibilityTitleUIElement)
    }
    public override func accessibilityHelp() -> String? { textField.accessibilityHelp() }
    public override func setAccessibilityHelp(_ accessibilityHelp: String?) {
        textField.setAccessibilityHelp(accessibilityHelp)
    }
}

/// Gotoo 8pt 圆角胶囊下拉选择器（弹出原生 NSMenu）。
@MainActor
public final class GotooPopUpButton: NSView, TextScaleResponsive {

    public var onSelect: ((Int, String) -> Void)?
    public var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }
    public private(set) var items: [String] = []
    public private(set) var selectedIndex: Int = -1
    public var disabledIndices: Set<Int> = []

    public var titleOfSelectedItem: String? {
        items[safe: selectedIndex]
    }
    public var indexOfSelectedItem: Int { selectedIndex }

    private var isHovered = false
    private var isPressed = false
    private var showsKeyboardFocusRing = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var intrinsicContentSize: NSSize {
        let font = DesignTokens.fontSmall(12)
        let lineH = ceil(font.ascender - font.descender)
        let h: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 26
            : max(DesignTokens.scaledDimension(26), lineH + 10)
        return NSSize(width: 220, height: h)
    }

    public func setItems(_ titles: [String], selectedIndex: Int = 0, disabledIndices: Set<Int> = []) {
        self.items = titles
        self.disabledIndices = disabledIndices
        if titles.isEmpty {
            self.selectedIndex = -1
        } else {
            self.selectedIndex = max(0, min(titles.count - 1, selectedIndex))
        }
        needsDisplay = true
    }

    public func selectItem(withTitle title: String) {
        if let idx = items.firstIndex(of: title) {
            selectedIndex = idx
            needsDisplay = true
        }
    }

    public func selectItem(at index: Int) {
        if items.indices.contains(index) {
            selectedIndex = index
            needsDisplay = true
        }
    }

    public func setCases<T: Equatable>(_ cases: [T], selected: T, title: (T) -> String) {
        let titles = cases.map(title)
        let index = cases.firstIndex(of: selected) ?? 0
        setItems(titles, selectedIndex: index)
    }

    public func selectedCase<T>(from cases: [T]) -> T? {
        cases[safe: selectedIndex]
    }

    public func selectCase<T: Equatable>(_ value: T, in cases: [T]) {
        if let idx = cases.firstIndex(of: value) {
            selectItem(at: idx)
        }
    }

    public func applyTheme() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public func applyTextScale() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override var acceptsFirstResponder: Bool {
        isEnabled && !items.isEmpty && !isCurrentEventMouseClick() && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override var canBecomeKeyView: Bool {
        isEnabled && !items.isEmpty && !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && GotooKeyboardNavigation.isFullKeyboardAccessEnabled
    }

    public override func becomeFirstResponder() -> Bool {
        showsKeyboardFocusRing = !isCurrentEventMouseClick()
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        showsKeyboardFocusRing = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    public override func keyDown(with event: NSEvent) {
        if isEnabled && !items.isEmpty && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 125) {
            openMenu()
            return
        }
        super.keyDown(with: event)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    public override func accessibilityValue() -> Any? { titleOfSelectedItem }
    public override func isAccessibilityEnabled() -> Bool { isEnabled }
    public override func accessibilityLabel() -> String? {
        if let explicit = super.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines),
            !explicit.isEmpty
        {
            return explicit
        }
        if let labelField = accessibilityTitleUIElement() as? NSTextField {
            let text = labelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return text
            }
        } else if let view = accessibilityTitleUIElement() as? NSView,
            let label = view.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines),
            !label.isEmpty
        {
            return label
        }
        return super.accessibilityLabel()
    }
    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !items.isEmpty else { return false }
        openMenu()
        return true
    }

    public override func mouseDown(with event: NSEvent) {
        showsKeyboardFocusRing = false
        guard isEnabled, !items.isEmpty else { return }
        openMenu()
    }

    private func openMenu() {
        isPressed = true
        needsDisplay = true

        let menu = NSMenu()
        menu.autoenablesItems = false
        for (idx, title) in items.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(menuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.isEnabled = !disabledIndices.contains(idx)
            item.state = (idx == selectedIndex) ? .on : .off
            menu.addItem(item)
        }
        menu.minimumWidth = max(140, bounds.width)
        menu.popUp(positioning: menu.items[safe: selectedIndex], at: NSPoint(x: 0, y: 2), in: self)
        isPressed = false
        needsDisplay = true
    }

    @objc private func menuItemPicked(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard !disabledIndices.contains(idx), let title = items[safe: idx] else { return }
        selectedIndex = idx
        needsDisplay = true
        onSelect?(idx, title)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let isFocused = showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self
        let rect = bounds.insetBy(dx: isFocused ? 1.0 : 0.5, dy: isFocused ? 1.0 : 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)

        let bg = isPressed ? theme.controlPressed : (isHovered ? theme.controlHover : theme.controlBg)
        bg.setFill()
        path.fill()

        if isFocused {
            theme.accent.setStroke()
            path.lineWidth = 1.5
        } else {
            theme.hairline.scalingAlpha(by: isHovered ? 1.0 : 0.8).setStroke()
            path.lineWidth = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        }
        path.stroke()

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let text = titleOfSelectedItem ?? "—"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontSmall(12),
            .foregroundColor: theme.inkPrimary,
        ]
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            text,
            attributes: attrs,
            in: NSRect(x: 10, y: 0, width: max(20, bounds.width - 32), height: bounds.height),
            isFlipped: false,
            backingScale: scale
        )

        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.up.chevron.down",
            pointSize: 10,
            weight: .medium,
            tint: theme.inkSecondary,
            in: NSRect(x: bounds.width - 22, y: textMidY - bounds.height / 2, width: 14, height: bounds.height),
            backingScale: scale,
            isFlipped: false
        )
    }
}

/// Gotoo 16×16pt 圆角复选框（可选带右侧文案）。
@MainActor
public final class GotooCheckBox: GotooBinaryToggleControl, TextScaleResponsive {

    public var isChecked: Bool {
        get { binaryValue }
        set { binaryValue = newValue }
    }
    public var title: String = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var titleFont: NSFont = DesignTokens.fontSmall(12) {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public convenience init(title: String = "", isChecked: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        let minTarget = DesignTokens.minPointerTarget
        self.init(frame: NSRect(x: 0, y: 0, width: minTarget, height: minTarget))
        self.title = title
        self.isChecked = isChecked
        self.onToggle = onToggle
        invalidateIntrinsicContentSize()
    }

    public override func accessibilityLabel() -> String? {
        title.isEmpty ? super.accessibilityLabel() : title
    }

    public override var intrinsicContentSize: NSSize {
        let minTarget = DesignTokens.minPointerTarget
        if title.isEmpty {
            return NSSize(width: minTarget, height: minTarget)
        }
        let w = (title as NSString).size(withAttributes: [.font: titleFont]).width
        let h = max(minTarget, ceil(titleFont.ascender - titleFont.descender) + 8)
        return NSSize(width: max(minTarget, ceil(w) + 26), height: h)
    }

    public func applyTheme() {
        applyTextScale()
    }

    public func applyTextScale() {
        titleFont = DesignTokens.remappedFont(from: titleFont)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let boxSize: CGFloat = 15
        let boxX: CGFloat = title.isEmpty ? floor((bounds.width - boxSize) / 2) : 1
        let boxY = floor((bounds.height - boxSize) / 2)
        let boxRect = NSRect(x: boxX, y: boxY, width: boxSize, height: boxSize)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)

        if isChecked {
            let fill: NSColor
            if !isEnabled {
                fill = theme.accent.withAlphaComponent(0.42)
            } else if isPressed {
                fill = theme.accent.withAlphaComponent(0.8)
            } else if isHovered {
                fill = theme.accent.withAlphaComponent(0.92)
            } else {
                fill = theme.accent
            }
            fill.setFill()
            boxPath.fill()

            GotooSymbolMetrics.drawCenteredSymbol(
                "checkmark",
                pointSize: 9.5,
                weight: .bold,
                tint: theme.accentForeground,
                in: boxRect,
                backingScale: max(1.0, window?.backingScaleFactor ?? 2.0),
                isFlipped: false
            )
        } else {
            let fill = isPressed ? theme.controlPressed : (isHovered ? theme.controlHover : theme.controlBg)
            fill.setFill()
            boxPath.fill()
            theme.strokeStrong.withAlphaComponent(isHovered ? 0.85 : (theme.isDark ? 0.68 : 0.55)).setStroke()
            boxPath.lineWidth = DesignTokens.strokeHairline
            boxPath.stroke()
        }

        if !title.isEmpty {
            let color = isEnabled ? theme.inkPrimary : theme.inkTertiary
            let attrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: color,
            ]
            GotooTextMetrics.drawOpticallyCenteredText(
                title,
                attributes: attrs,
                in: NSRect(x: boxRect.maxX + 6, y: boxRect.minY, width: max(12, bounds.width - boxRect.maxX - 7), height: boxRect.height),
                isFlipped: false,
                backingScale: max(1.0, window?.backingScaleFactor ?? 2.0)
            )
        }

        if shouldDrawKeyboardFocusRing {
            let focusPath = NSBezierPath(
                roundedRect: boxRect.insetBy(dx: -1.5, dy: -1.5),
                xRadius: DesignTokens.radiusControl,
                yRadius: DesignTokens.radiusControl
            )
            theme.accent.setStroke()
            focusPath.lineWidth = 1.5
            focusPath.stroke()
        }
    }
}

/// Gotoo 轻量级语义状态胶囊（低透明度色底 + 细描边 + 微字号 / 紧凑信息胶囊）。
@MainActor
public final class GotooStatusBadge: NSView, TextScaleResponsive {

    public enum Style: Sendable {
        case micro
        case compact
        case mini
    }

    public private(set) var text: String = ""
    public private(set) var symbolName: String?
    public private(set) var semanticTone: SemanticChipTone?
    public private(set) var hostSurface: SemanticChipSurface = .surfaceRaised
    public private(set) var badgeStyle: Style = .micro
    public private(set) var showsDefaultHairline: Bool = true
    public var cornerRadiusOverride: CGFloat? {
        didSet { needsDisplay = true }
    }

    private var tint: NSColor = .systemBlue
    private var opaqueSurface: Bool = false
    private var customAccessibilityLabel: String?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(text: String, tint: NSColor, opaqueSurface: Bool = false) {
        self.text = text
        self.tint = tint
        self.opaqueSurface = opaqueSurface
        self.semanticTone = nil
        self.symbolName = nil
        self.hostSurface = opaqueSurface ? .surfaceRaised : .canvasBackground
        self.badgeStyle = .micro
        self.showsDefaultHairline = true
        self.customAccessibilityLabel = nil
        isHidden = text.isEmpty
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public func configure(
        text: String,
        tone: SemanticChipTone,
        symbol: String? = nil,
        surface: SemanticChipSurface = .surfaceRaised,
        style: Style = .compact,
        showsDefaultHairline: Bool = false,
        cornerRadius: CGFloat? = nil,
        tooltip: String? = nil,
        accessibilityLabel: String? = nil
    ) {
        self.text = text
        self.semanticTone = tone
        self.symbolName = symbol
        self.hostSurface = surface
        self.badgeStyle = style
        self.showsDefaultHairline = showsDefaultHairline
        self.opaqueSurface = false
        self.cornerRadiusOverride = cornerRadius
        self.toolTip = tooltip
        self.customAccessibilityLabel = accessibilityLabel
        isHidden = text.isEmpty
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public func resolvedColors(for theme: ResolvedTheme? = nil) -> SemanticChipColors {
        let resolvedTheme = theme ?? AppState.shared.resolvedTheme
        if let tone = semanticTone {
            return resolvedTheme.chipColors(
                for: tone,
                on: hostSurface,
                showsDefaultHairline: showsDefaultHairline
            )
        }

        let rawBg = tint.scalingAlpha(by: resolvedTheme.isDark ? 0.24 : 0.14)
        let badgeBg = opaqueSurface ? rawBg.composited(over: resolvedTheme.surfaceRaised) : rawBg
        let surfaceColor = resolvedTheme.surfaceColor(for: hostSurface)
        let effectiveSurface = opaqueSurface ? badgeBg : badgeBg.composited(over: surfaceColor)
        let minimumRatio: Double = resolvedTheme.isIncreasedContrast ? 7.0 : 4.5
        var fg = tint.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: minimumRatio,
            target: resolvedTheme.inkPrimary
        )
        if fg.wcagContrastRatio(over: effectiveSurface) < minimumRatio {
            let extremeTarget =
                resolvedTheme.isDark
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            fg = fg.blendedToEnsureContrast(
                over: effectiveSurface,
                minimumRatio: minimumRatio,
                target: extremeTarget
            )
        }

        let border: NSColor?
        let borderWidth: CGFloat
        if resolvedTheme.isIncreasedContrast {
            border = fg.withAlphaComponent(resolvedTheme.isDark ? 0.78 : 0.72)
            borderWidth = DesignTokens.strokeRegular
        } else if showsDefaultHairline {
            border = tint.scalingAlpha(by: resolvedTheme.isDark ? 0.30 : 0.22)
            borderWidth = DesignTokens.strokeHairline
        } else {
            border = nil
            borderWidth = 0
        }

        return SemanticChipColors(
            background: badgeBg,
            foreground: fg,
            border: border,
            borderWidth: borderWidth
        )
    }

    private func resolvedFont() -> NSFont {
        switch badgeStyle {
        case .micro:
            return DesignTokens.fontMicro(10)
        case .compact:
            return DesignTokens.fontMedium(10.5)
        case .mini:
            return DesignTokens.fontMicro(9.5)
        }
    }

    private func resolvedSymbolPointSize() -> CGFloat {
        switch badgeStyle {
        case .micro:
            return DesignTokens.scaledDimension(10)
        case .compact:
            return DesignTokens.scaledDimension(10.5)
        case .mini:
            return DesignTokens.scaledDimension(9.5)
        }
    }

    public override var intrinsicContentSize: NSSize {
        let font = resolvedFont()
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textW = (text as NSString).size(withAttributes: attrs).width
        let lineH = ceil(font.ascender - font.descender)

        switch badgeStyle {
        case .micro:
            let h: CGFloat =
                DesignTokens.activeTextScale <= 1.0
                ? 18
                : max(DesignTokens.scaledDimension(18), lineH + 4)
            let extraIconW: CGFloat = symbolName != nil ? (DesignTokens.scaledDimension(11) + 3) : 0
            return NSSize(width: max(36, ceil(textW) + extraIconW + 14), height: h)

        case .compact:
            let h = max(DesignTokens.scaledDimension(20), lineH + 6)
            let padX: CGFloat = 8
            let measuredTextW = ceil(textW) + 4
            if let symbolName {
                let symPt = resolvedSymbolPointSize()
                let styled = GotooSymbolMetrics.configuredImage(symbolName, pointSize: symPt, weight: .medium)
                let inkW =
                    styled.map {
                        GotooSymbolMetrics.inkBounds(for: symbolName, pointSize: symPt, weight: .medium, image: $0).width
                    } ?? 0
                let iconW = max(DesignTokens.scaledDimension(12), ceil(inkW))
                let iconGap: CGFloat = 4
                return NSSize(width: padX + iconW + iconGap + measuredTextW + padX, height: h)
            }
            return NSSize(width: measuredTextW + padX * 2, height: h)

        case .mini:
            let h = max(DesignTokens.scaledDimension(16), lineH + 4)
            let extraIconW: CGFloat = symbolName != nil ? (DesignTokens.scaledDimension(10) + 3) : 0
            return NSSize(width: max(30, ceil(textW) + extraIconW + 10), height: h)
        }
    }

    public override func isAccessibilityElement() -> Bool {
        !isHidden && !text.isEmpty
    }

    public override func accessibilityRole() -> NSAccessibility.Role? {
        .staticText
    }

    public override func accessibilityLabel() -> String? {
        if let customAccessibilityLabel, !customAccessibilityLabel.isEmpty {
            return customAccessibilityLabel
        }
        if let explicit = super.accessibilityLabel(), !explicit.isEmpty {
            return explicit
        }
        return text
    }

    public override func accessibilityValue() -> Any? {
        text
    }

    public func applyTheme() {
        applyTextScale()
    }

    public func applyTextScale() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        let colors = resolvedColors(for: theme)
        let radius = cornerRadiusOverride ?? DesignTokens.radiusControl
        let inset = colors.border != nil && colors.borderWidth > 0 ? max(0.5, colors.borderWidth / 2) : 0
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        colors.background.setFill()
        path.fill()
        if let border = colors.border, colors.borderWidth > 0 {
            border.setStroke()
            path.lineWidth = colors.borderWidth
            path.stroke()
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont(),
            .foregroundColor: colors.foreground,
        ]
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        if let symbolName {
            GotooTextMetrics.drawOpticallyCenteredIconAndText(
                symbolName: symbolName,
                symbolPointSize: resolvedSymbolPointSize(),
                symbolWeight: .medium,
                title: text,
                attributes: attrs,
                tint: colors.foreground,
                in: bounds,
                horizontalInset: badgeStyle == .compact ? 8 : 6,
                spacing: badgeStyle == .compact ? 4 : 3,
                accessibilityDescription: nil,
                isFlipped: false,
                backingScale: scale
            )
        } else {
            GotooTextMetrics.drawOpticallyCenteredText(
                text,
                attributes: attrs,
                in: bounds,
                alignment: .center,
                isFlipped: false,
                backingScale: scale
            )
        }
    }
}

/// Gotoo 扁平无竖线分隔的表头单元格（对齐三层语义令牌）。
public final class GotooTableHeaderCell: NSTableHeaderCell {

    public override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    public override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let theme = AppState.shared.resolvedTheme
        let title = stringValue
        guard !title.isEmpty else { return }
        let isSorted = title.contains("↑") || title.contains("↓")
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMicro(11),
            .foregroundColor: isSorted ? theme.inkPrimary : theme.inkSecondary,
            .paragraphStyle: para,
        ]
        let sz = (title as NSString).size(withAttributes: attrs)
        let isFirstCol = cellFrame.minX < 1
        let leftInset: CGFloat = isFirstCol ? (DesignTokens.listPillInset + DesignTokens.listInnerPadding) : 12
        let rightInset: CGFloat = isFirstCol ? 10 : 12
        let textRect = NSRect(
            x: cellFrame.minX + leftInset,
            y: cellFrame.minY + floor((cellFrame.height - sz.height) / 2),
            width: max(12, cellFrame.width - leftInset - rightInset),
            height: sz.height + 1
        )
        (title as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }
}

/// Gotoo 表头容器视图：单条底部 0.5pt 发丝线 + 透明/语义画布底，无列分隔竖线。
public final class GotooTableHeaderView: NSTableHeaderView {

    public var onDividerDoubleClick: ((Int) -> Void)?

    internal func dividerColumnIndex(at point: NSPoint, hitTolerance: CGFloat = 6) -> Int? {
        guard let tableView else { return nil }
        for (idx, col) in tableView.tableColumns.enumerated() where !col.isHidden {
            let rect = headerRect(ofColumn: idx)
            if abs(point.x - rect.maxX) <= hitTolerance {
                return idx
            }
        }
        return nil
    }

    public override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDividerDoubleClick {
            let point = convert(event.locationInWindow, from: nil)
            if point.y >= bounds.minY, point.y <= bounds.maxY,
                let colIdx = dividerColumnIndex(at: point)
            {
                onDividerDoubleClick(colIdx)
                return
            }
        }
        super.mouseDown(with: event)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        theme.surfaceBackground.setFill()
        bounds.fill()

        if let tableView {
            for (idx, col) in tableView.tableColumns.enumerated() where !col.isHidden {
                let rect = headerRect(ofColumn: idx)
                if rect.intersects(dirtyRect) {
                    col.headerCell.draw(withFrame: rect, in: self)
                }
            }
        }

        theme.hairline.scalingAlpha(by: 0.72).setFill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }
}

/// 仅允许垂直滚动、彻底锁定横向 origin.x == 0 的 ClipView，防止侧栏或列表视图在触控板横向误触或列宽抖动时内部横向位移。
@MainActor
public final class VerticalOnlyClipView: NSClipView {

    public override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        rect.origin.x = 0
        return rect
    }
}

/// 细款悬浮滚动条（8pt 命中区、3–4pt 静息滑块、无灰底槽与边框，兼容 Overlay 模式）。
@MainActor
public final class GotooSlimScroller: NSScroller {
    public var restingKnobThickness: CGFloat = 4.0 {
        didSet {
            if restingKnobThickness != oldValue {
                needsDisplay = true
            }
        }
    }
    public var hoveredKnobThickness: CGFloat = 5.5 {
        didSet {
            if hoveredKnobThickness != oldValue {
                needsDisplay = true
            }
        }
    }
    public var edgeInset: CGFloat = 2.0 {
        didSet {
            if edgeInset != oldValue {
                needsDisplay = true
            }
        }
    }

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    public override class var isCompatibleWithOverlayScrollers: Bool { true }

    public override class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        8
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        super.mouseEntered(with: event)
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        super.mouseExited(with: event)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isHovered {
            isHovered = false
            needsDisplay = true
        }
    }

    public override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // 保持全透明背景，不绘制灰底槽或边框
    }

    public override func draw(_ dirtyRect: NSRect) {
        drawKnob()
    }

    public override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard !knobRect.isEmpty, usableParts == .allScrollerParts else { return }

        let theme = AppState.shared.resolvedTheme
        let thickness = isHovered ? hoveredKnobThickness : restingKnobThickness
        let isVertical = bounds.height >= bounds.width

        let pillRect: NSRect
        if isVertical {
            let w = min(thickness, max(2, bounds.width - edgeInset))
            let x = bounds.maxX - edgeInset - w
            let y = knobRect.minY + 2
            let h = max(14, knobRect.height - 4)
            pillRect = NSRect(x: x, y: y, width: w, height: min(h, max(0, bounds.height - y - 2)))
        } else {
            let h = min(thickness, max(2, bounds.height - edgeInset))
            let y = bounds.maxY - edgeInset - h
            let x = knobRect.minX + 2
            let w = max(14, knobRect.width - 4)
            pillRect = NSRect(x: x, y: y, width: min(w, max(0, bounds.width - x - 2)), height: h)
        }

        guard pillRect.width > 0.5, pillRect.height > 0.5 else { return }
        let radius = min(pillRect.width, pillRect.height) / 2
        let color = theme.inkPrimary.withAlphaComponent(theme.isDark ? (isHovered ? 0.38 : 0.22) : (isHovered ? 0.36 : 0.20))
        color.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius).fill()
    }
}

/// 统一细款悬浮滚动容器：强制保持 `.overlay` + `autohidesScrollers`，避免系统“始终显示滚动条”在外接鼠标下把窄栏挤出 15pt 灰条。
@MainActor
public class GotooScrollView: NSScrollView {

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureSlimScrollers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureSlimScrollers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set {
            super.scrollerStyle = .overlay
            super.autohidesScrollers = true
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        super.scrollerStyle = .overlay
        autohidesScrollers = true
    }

    private func configureSlimScrollers() {
        let v = GotooSlimScroller()
        v.scrollerStyle = .overlay
        verticalScroller = v
        let h = GotooSlimScroller()
        h.scrollerStyle = .overlay
        horizontalScroller = h
        super.scrollerStyle = .overlay
        autohidesScrollers = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePreferredScrollerStyleChanged(_:)),
            name: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil
        )
    }

    @objc private func handlePreferredScrollerStyleChanged(_ notification: Notification) {
        super.scrollerStyle = .overlay
        autohidesScrollers = true
        tile()
        applyThemeToScrollers()
    }

    public func applyThemeToScrollers() {
        verticalScroller?.needsDisplay = true
        horizontalScroller?.needsDisplay = true
    }

    public func configureCompactVerticalScroller(_ compact: Bool) {
        guard let scroller = verticalScroller as? GotooSlimScroller else { return }
        scroller.restingKnobThickness = compact ? 3.0 : 4.0
        scroller.hoveredKnobThickness = compact ? 4.5 : 5.5
        scroller.edgeInset = compact ? 1.5 : 2.0
    }
}

/// 键盘可聚焦的只读滚动预览容器：纳入 Key-View Loop、绘制 1.5pt `theme.accent` 焦点环，并支持方向键/翻页/首尾滚动（WCAG 2.2 SC 2.1.1 / SC 2.4.7）。
@MainActor
open class GotooFocusableScrollContainer: GotooFocusableView {

    public let scrollView: GotooScrollView
    public var allowsKeyboardFocus: Bool = true
    public var contentInset: CGFloat = 2 {
        didSet {
            if contentInset != oldValue {
                needsLayout = true
            }
        }
    }
    public var focusRingLineWidth: CGFloat = 1.5
    public var customFocusRingCornerRadius: CGFloat = DesignTokens.radiusControl

    open override var isKeyboardFocusable: Bool { allowsKeyboardFocus }
    open override var requiresFullKeyboardAccess: Bool { false }
    open override var focusRingCornerRadius: CGFloat { customFocusRingCornerRadius }

    public init(scrollView: GotooScrollView = GotooScrollView(frame: .zero), frame frameRect: NSRect = .zero) {
        self.scrollView = scrollView
        super.init(frame: frameRect)
        configureScrollView()
    }

    public required init?(coder: NSCoder) {
        self.scrollView = GotooScrollView(frame: .zero)
        super.init(coder: coder)
        configureScrollView()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func configureScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.autoresizingMask = []
        addSubview(scrollView)
        setAccessibilityRole(.scrollArea)
    }

    open override func layout() {
        super.layout()
        let inset = max(0, contentInset)
        let target = bounds.insetBy(dx: inset, dy: inset)
        if target.width > 0, target.height > 0 {
            scrollView.frame = target
        } else {
            scrollView.frame = bounds
        }
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didBecomeKeyNotification,
                object: win
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didResignKeyNotification,
                object: win
            )
        } else {
            clearKeyboardFocusRing()
        }
        needsDisplay = true
    }

    @objc private func handleWindowKeyStateChanged() {
        needsDisplay = true
    }

    open override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isKeyboardFocused else { return }
        let targetRect = focusRingRect
        guard targetRect.width > 1, targetRect.height > 1 else { return }
        GotooFocusableView.drawFocusRing(
            in: targetRect,
            cornerRadius: max(1, focusRingCornerRadius),
            lineWidth: focusRingLineWidth
        )
    }

    open override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let lineStep = max(24, scrollView.verticalLineScroll * 3)
        let pageStep = max(24, scrollView.contentView.bounds.height - 24)
        switch event.keyCode {
        case 126 where mods.isEmpty:
            scrollVertically(by: -lineStep)
            return
        case 125 where mods.isEmpty:
            scrollVertically(by: lineStep)
            return
        case 116 where mods.isEmpty:
            scrollVertically(by: -pageStep)
            return
        case 121 where mods.isEmpty:
            scrollVertically(by: pageStep)
            return
        case 115 where mods.isEmpty, 126 where mods == .command:
            scrollToTop()
            return
        case 119 where mods.isEmpty, 125 where mods == .command:
            scrollToBottom()
            return
        case 53 where mods.isEmpty:
            doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            return
        default:
            super.keyDown(with: event)
        }
    }

    public func scrollVertically(by deltaY: CGFloat) {
        guard let documentView = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let docHeight = documentView.bounds.height
        let visibleHeight = clipView.bounds.height
        let maxY = max(0, docHeight - visibleHeight)
        let currentOrigin = clipView.bounds.origin
        let signedDelta = documentView.isFlipped ? deltaY : -deltaY
        let targetY = min(max(0, currentOrigin.y + signedDelta), maxY)
        clipView.scroll(to: NSPoint(x: currentOrigin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    public func scrollToTop() {
        guard let documentView = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let maxY = max(0, documentView.bounds.height - clipView.bounds.height)
        let targetY: CGFloat = documentView.isFlipped ? 0 : maxY
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    public func scrollToBottom() {
        guard let documentView = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let maxY = max(0, documentView.bounds.height - clipView.bounds.height)
        let targetY: CGFloat = documentView.isFlipped ? maxY : 0
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    open override func isAccessibilityElement() -> Bool { false }
}

/// 窗格底边柔和渐隐遮罩：吸收滚动区域底边 1–5pt 截断行的亮色图标与文字边缘，不拦截任何鼠标事件。
@MainActor
public final class BottomFadeScrimView: NSView {
    private let gradientLayer = CAGradientLayer()
    private weak var observedScrollView: NSScrollView?
    private weak var observedClipView: NSClipView?
    private var contentMaxYProvider: (@MainActor () -> CGFloat?)?

    public var baseColor: NSColor = .clear {
        didSet {
            if baseColor != oldValue {
                updateGradient()
            }
        }
    }

    public override var isOpaque: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.zPosition = 50
        // Note: CALayer uses flipped/unflipped coords depending on view; in unflipped NSView
        // startPoint (0.5, 0) is bottom and endPoint (0.5, 1) is top in AppKit CALayer!
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.locations = [0.0, 0.38, 1.0]
        layer?.addSublayer(gradientLayer)
        updateGradient()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func attach(to scrollView: NSScrollView, contentMaxY: @escaping @MainActor () -> CGFloat?) {
        if let oldClip = observedClipView {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: oldClip
            )
            observedClipView = nil
        }
        observedScrollView = scrollView
        contentMaxYProvider = contentMaxY
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleObservedBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        observedClipView = clipView
        refreshVisibility()
    }

    func refreshVisibility() {
        guard let scrollView = observedScrollView,
            scrollView.frame.height > 20,
            let contentMaxY = contentMaxYProvider?()
        else {
            isHidden = true
            return
        }
        let visibleMaxY = scrollView.contentView.bounds.maxY
        isHidden = (contentMaxY - visibleMaxY) <= 1.0
    }

    @objc private func handleObservedBoundsChanged(_ notification: Notification) {
        refreshVisibility()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = bounds
        CATransaction.commit()
    }

    private func updateGradient() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if baseColor.alphaComponent <= 0.01 {
            gradientLayer.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.clear.cgColor]
        } else {
            gradientLayer.colors = [
                baseColor.cgColor,
                baseColor.withAlphaComponent(0.78).cgColor,
                baseColor.withAlphaComponent(0.0).cgColor,
            ]
        }
        CATransaction.commit()
    }
}

private final class CapsuleInnerTextField: NSTextField {
    var onFirstResponderChange: ((Bool) -> Void)?
    var accessibilityEnabledOverride: Bool = true

    override func isAccessibilityEnabled() -> Bool {
        accessibilityEnabledOverride && super.isAccessibilityEnabled()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFirstResponderChange?(true)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onFirstResponderChange?(false)
        }
        return ok
    }
}

private final class CapsuleInnerSecureTextField: NSSecureTextField {
    var onFirstResponderChange: ((Bool) -> Void)?
    var accessibilityEnabledOverride: Bool = true

    override func isAccessibilityEnabled() -> Bool {
        accessibilityEnabledOverride && super.isAccessibilityEnabled()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFirstResponderChange?(true)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onFirstResponderChange?(false)
        }
        return ok
    }
}

/// 轻量级悬停提示按钮：替代裸 `NSButton`，抑制原生滞后 toolTip 并联动 `GotooTooltipController` 浮现按钮名称。
@MainActor
public final class GotooHoverButton: NSButton {
    private var customTooltipText: String?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureDefaults()
    }

    public convenience init(title: String, target: Any?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target as AnyObject?
        self.action = action
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isBordered = false
        bezelStyle = .flexiblePush
    }

    public override var isBordered: Bool {
        didSet {
            if !isBordered && (bezelStyle == .push || bezelStyle == .accessoryBar) {
                bezelStyle = .flexiblePush
            }
        }
    }

    /// 可选最小点击目标尺寸；为 `nil` 时对纯图标按钮默认应用 24×24pt (`DesignTokens.minPointerTarget`)。
    public var minimumTargetSize: NSSize? = nil {
        didSet {
            invalidateIntrinsicContentSize()
            needsLayout = true
            needsDisplay = true
        }
    }

    public var isToggleable: Bool = false
    public var isToggledOn: Bool = false {
        didSet {
            guard isToggledOn != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
            onAccessibilityNotificationPostedForTesting?(.valueChanged)
        }
    }
    internal var onAccessibilityNotificationPostedForTesting: ((NSAccessibility.Notification) -> Void)?

    /// 可选标签三态指示环（`.on` 实线高亮环、`.mixed` 虚线半选环、`.off` 无环）。
    public var tagSelectionState: FileService.FinderTagSelectionState = .off {
        didSet {
            if oldValue != tagSelectionState {
                needsDisplay = true
            }
        }
    }

    /// 标签三态指示环配色；为 `nil` 时回退到 `contentTintColor` 或主题强调色。
    public var tagRingColor: NSColor? = nil {
        didSet {
            if tagSelectionState != .off {
                needsDisplay = true
            }
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        if tagSelectionState != .off {
            let ringColor = tagRingColor ?? contentTintColor ?? AppState.shared.resolvedTheme.accent
            let insetRect = bounds.insetBy(dx: 2.0, dy: 2.0)
            let radius = min(insetRect.width, insetRect.height) / 2.0
            let path = NSBezierPath(roundedRect: insetRect, xRadius: radius, yRadius: radius)
            switch tagSelectionState {
            case .on:
                ringColor.withAlphaComponent(0.16).setFill()
                path.fill()
                ringColor.withAlphaComponent(0.92).setStroke()
                path.lineWidth = 1.5
                path.stroke()
            case .mixed:
                ringColor.withAlphaComponent(0.08).setFill()
                path.fill()
                ringColor.withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1.4
                let pattern: [CGFloat] = [3.0, 2.0]
                path.setLineDash(pattern, count: pattern.count, phase: 0)
                path.stroke()
            case .off:
                break
            }
        }
        super.draw(dirtyRect)
    }

    public override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let isIconOnly = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && image != nil
        let minTarget: NSSize
        if let custom = minimumTargetSize {
            minTarget = custom
        } else if isIconOnly {
            minTarget = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
        } else {
            minTarget = NSSize(width: 0, height: DesignTokens.minPointerTarget)
        }
        let baseW = base.width == NSView.noIntrinsicMetric ? 0 : base.width
        let baseH = base.height == NSView.noIntrinsicMetric ? 0 : base.height
        return NSSize(
            width: max(baseW, minTarget.width),
            height: max(baseH, minTarget.height)
        )
    }

    public override var toolTip: String? {
        get { customTooltipText }
        set {
            customTooltipText = newValue
            super.toolTip = nil
            GotooTooltipController.shared.updateIfShowing(text: resolvedHoverTooltip, for: self)
        }
    }

    private var resolvedHoverTooltip: String? {
        let custom = customTooltipText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        GotooTooltipController.shared.schedule(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
    }

    public override func mouseExited(with event: NSEvent) {
        GotooTooltipController.shared.scheduleHoverHide(for: self)
        super.mouseExited(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        GotooTooltipController.shared.hide(for: self)
        super.mouseDown(with: event)
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok && !isCurrentEventMouseClick() {
            GotooTooltipController.shared.showForFocus(text: resolvedHoverTooltip, for: self, anchorRect: bounds)
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        GotooTooltipController.shared.hideForFocus(for: self)
        return super.resignFirstResponder()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        (isToggleable || isToggledOn) ? .toggle : super.accessibilitySubrole()
    }

    public override func accessibilityValue() -> Any? {
        (isToggleable || isToggledOn) ? (isToggledOn ? 1 : 0) : super.accessibilityValue()
    }

    public override func accessibilityLabel() -> String? {
        GotooAccessibilityHelpers.resolvedLabel(
            title: title,
            tooltip: customTooltipText,
            explicitLabel: super.accessibilityLabel()
        )
    }

    public override func accessibilityHelp() -> String? {
        GotooAccessibilityHelpers.resolvedHelp(
            tooltip: customTooltipText,
            fallback: super.accessibilityHelp()
        )
    }
}

/// 共享无障碍标签与提示解析工具：统一处理无文本图标按钮与自定义 tooltip 的无障碍回退。
@MainActor
public enum GotooAccessibilityHelpers {
    public static func resolvedLabel(title: String, tooltip: String?, explicitLabel: String?) -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit = explicitLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
            !explicit.isEmpty,
            explicit != trimmedTitle
        {
            return explicit
        }
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if let tooltip {
            let parsed = GotooTooltipController.parseTooltipLine(tooltip).label
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !parsed.isEmpty {
                return parsed
            }
        }
        return explicitLabel
    }

    public static func resolvedHelp(tooltip: String?, fallback: String?) -> String? {
        if let tooltip, !tooltip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return tooltip
        }
        return fallback
    }

    /// 将可见 `NSTextField` 标签与目标控件建立无障碍关联（同时写入 `accessibilityTitleUIElement` 与回退 `accessibilityLabel`）。
    public static func associateLabel(_ label: NSTextField, with control: NSView, fallbackLabel: String? = nil) {
        control.setAccessibilityTitleUIElement(label)
        let resolved = (fallbackLabel ?? label.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if !resolved.isEmpty {
            control.setAccessibilityLabel(resolved)
        }
    }

    /// 组合基础可见标签与可选状态后缀，保留基础可见标签位于前缀以满足语音控制（WCAG 2.2 SC 2.5.3）。
    public static func stateAwareLabel(baseLabel: String, stateSuffix: String?) -> String {
        let trimmedBase = baseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stateSuffix else { return trimmedBase }
        let trimmedState = stateSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedState.isEmpty else { return trimmedBase }
        guard !trimmedBase.isEmpty else { return trimmedState }
        if trimmedBase.contains(trimmedState) {
            return trimmedBase
        }
        return String(
            format: GotooL10n.text("a11y.badge.labelWithSummary", defaultValue: "%@, %@"),
            trimmedBase,
            trimmedState
        )
    }

    /// 将可见 `NSTextField` 标签、可选状态后缀与可选帮助说明同步到目标控件的无障碍属性。
    public static func associateStatefulLabel(
        _ label: NSTextField,
        with control: NSView,
        fallbackLabel: String? = nil,
        stateSuffix: String? = nil,
        help: String? = nil
    ) {
        control.setAccessibilityTitleUIElement(label)
        let base = (fallbackLabel ?? label.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = stateAwareLabel(baseLabel: base, stateSuffix: stateSuffix)
        if !combined.isEmpty {
            control.setAccessibilityLabel(combined)
        }
        let trimmedHelp = help?.trimmingCharacters(in: .whitespacesAndNewlines)
        control.setAccessibilityHelp((trimmedHelp?.isEmpty == false) ? trimmedHelp : nil)
    }

    /// 为 `NSTableView` 设置无障碍名称与可选说明。
    public static func labelTable(_ tableView: NSTableView, label: String, help: String? = nil) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            tableView.setAccessibilityLabel(trimmed)
        }
        if let help {
            let trimmedHelp = help.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedHelp.isEmpty {
                tableView.setAccessibilityHelp(trimmedHelp)
            }
        }
    }

    /// Formats a spoken change-position label for diff hunk navigation (e.g. "Change 1 of 2").
    public static func diffHunkPositionLabel(currentIndex: Int, totalCount: Int) -> String {
        guard totalCount > 0 else {
            return GotooL10n.text("fileDiff.a11y.noChanges", defaultValue: "No changes")
        }
        let clampedIndex = min(max(0, currentIndex), totalCount - 1)
        return String(
            format: GotooL10n.text("fileDiff.a11y.hunkPosition", defaultValue: "Change %d of %d"),
            clampedIndex + 1,
            totalCount
        )
    }

    /// Formats a semantic VoiceOver label for a side-by-side diff row.
    public static func diffSideBySideRowLabel(
        kind: FileDiffService.SideBySideRowKind,
        leftLineNumber: Int?,
        rightLineNumber: Int?,
        leftText: String?,
        rightText: String?,
        isActiveHunk: Bool
    ) -> String {
        let kindLabel: String
        switch kind {
        case .unchanged:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.unchanged", defaultValue: "Unchanged")
        case .added:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.added", defaultValue: "Added")
        case .removed:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.removed", defaultValue: "Removed")
        case .modified:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.modified", defaultValue: "Modified")
        }

        var parts: [String] = [kindLabel]
        if isActiveHunk {
            parts.append(GotooL10n.text("fileDiff.a11y.activeChange", defaultValue: "Active change"))
        }

        let leftSide = formatDiffSideSegment(
            sideLabel: GotooL10n.text("fileDiff.a11y.side.left", defaultValue: "Left"),
            lineNumber: leftLineNumber,
            text: leftText
        )
        let rightSide = formatDiffSideSegment(
            sideLabel: GotooL10n.text("fileDiff.a11y.side.right", defaultValue: "Right"),
            lineNumber: rightLineNumber,
            text: rightText
        )
        if let leftSide {
            parts.append(leftSide)
        }
        if let rightSide {
            parts.append(rightSide)
        }
        return parts.joined(separator: ", ")
    }

    /// Formats a semantic VoiceOver label for a unified diff row.
    public static func diffUnifiedRowLabel(
        kind: FileDiffService.UnifiedRowKind,
        leftLineNumber: Int?,
        rightLineNumber: Int?,
        text: String,
        isActiveHunk: Bool
    ) -> String {
        let kindLabel: String
        switch kind {
        case .context:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.unchanged", defaultValue: "Unchanged")
        case .added:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.added", defaultValue: "Added")
        case .removed:
            kindLabel = GotooL10n.text("fileDiff.a11y.kind.removed", defaultValue: "Removed")
        }

        var parts: [String] = [kindLabel]
        if isActiveHunk {
            parts.append(GotooL10n.text("fileDiff.a11y.activeChange", defaultValue: "Active change"))
        }
        if let leftLineNumber {
            parts.append(
                String(
                    format: GotooL10n.text("fileDiff.a11y.leftLineNumber", defaultValue: "Left line %d"),
                    leftLineNumber
                )
            )
        }
        if let rightLineNumber {
            parts.append(
                String(
                    format: GotooL10n.text("fileDiff.a11y.rightLineNumber", defaultValue: "Right line %d"),
                    rightLineNumber
                )
            )
        }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.isEmpty {
            parts.append(GotooL10n.text("fileDiff.a11y.emptyLine", defaultValue: "Empty line"))
        } else {
            parts.append(trimmedText)
        }
        return parts.joined(separator: ", ")
    }

    private static func formatDiffSideSegment(sideLabel: String, lineNumber: Int?, text: String?) -> String? {
        guard lineNumber != nil || text != nil else { return nil }
        var pieces: [String] = []
        if let lineNumber {
            pieces.append(
                String(
                    format: GotooL10n.text("fileDiff.a11y.sideLineNumber", defaultValue: "%@ line %d"),
                    sideLabel,
                    lineNumber
                )
            )
        } else {
            pieces.append(sideLabel)
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            pieces.append(GotooL10n.text("fileDiff.a11y.emptyLine", defaultValue: "Empty line"))
        } else {
            pieces.append(trimmed)
        }
        return pieces.joined(separator: ": ")
    }

    /// 格式化侧栏条目无障碍名称：当条目处于隐藏或不可用状态时附加可读状态后缀。
    public static func sidebarItemLabel(
        baseTitle: String,
        isHiddenItem: Bool,
        isUnavailable: Bool,
        isTailscaleRow: Bool = false
    ) -> String {
        var states: [String] = []
        if isHiddenItem {
            states.append(GotooL10n.text("a11y.state.hidden", defaultValue: "Hidden"))
        }
        if !isTailscaleRow && isUnavailable {
            states.append(GotooL10n.text("a11y.state.unavailable", defaultValue: "Unavailable"))
        }
        guard !states.isEmpty else { return baseTitle }
        let sep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
        return String(
            format: GotooL10n.text("a11y.sidebarItemWithStateFormat", defaultValue: "%@ (%@)"),
            baseTitle,
            states.joined(separator: sep)
        )
    }

    public static func badgeSummary(
        badgeCount: Int,
        badgeTone: GotooIndicatorTone,
        showsIndicatorDot: Bool,
        indicatorDotTone: GotooIndicatorTone
    ) -> String? {
        if badgeCount > 0 && badgeTone != .none {
            switch badgeTone {
            case .danger:
                if badgeCount == 1 {
                    return GotooL10n.text("a11y.badge.count.danger.one", defaultValue: "1 alert")
                }
                return String(
                    format: GotooL10n.text("a11y.badge.count.danger.other", defaultValue: "%d alerts"),
                    badgeCount
                )
            case .warning:
                if badgeCount == 1 {
                    return GotooL10n.text("a11y.badge.count.warning.one", defaultValue: "1 warning")
                }
                return String(
                    format: GotooL10n.text("a11y.badge.count.warning.other", defaultValue: "%d warnings"),
                    badgeCount
                )
            case .success:
                if badgeCount == 1 {
                    return GotooL10n.text("a11y.badge.count.success.one", defaultValue: "1 active")
                }
                return String(
                    format: GotooL10n.text("a11y.badge.count.success.other", defaultValue: "%d active"),
                    badgeCount
                )
            case .accent, .neutral, .none:
                if badgeCount == 1 {
                    return GotooL10n.text("a11y.badge.count.unread.one", defaultValue: "1 unread")
                }
                return String(
                    format: GotooL10n.text("a11y.badge.count.unread.other", defaultValue: "%d unread"),
                    badgeCount
                )
            }
        }
        if showsIndicatorDot && indicatorDotTone != .none {
            switch indicatorDotTone {
            case .danger:
                return GotooL10n.text("a11y.badge.dot.danger", defaultValue: "Error alert")
            case .warning:
                return GotooL10n.text("a11y.badge.dot.warning", defaultValue: "Warning indicator")
            case .success:
                return GotooL10n.text("a11y.badge.dot.success", defaultValue: "Completed update")
            case .accent:
                return GotooL10n.text("a11y.badge.dot.accent", defaultValue: "New update")
            case .neutral:
                return GotooL10n.text("a11y.badge.dot.neutral", defaultValue: "Status indicator")
            case .none:
                return nil
            }
        }
        return nil
    }

    public static func resolvedBadgeLabel(
        baseLabel: String?,
        badgeCount: Int,
        badgeTone: GotooIndicatorTone,
        showsIndicatorDot: Bool,
        indicatorDotTone: GotooIndicatorTone
    ) -> String? {
        let trimmedBase = baseLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard
            let summary = badgeSummary(
                badgeCount: badgeCount,
                badgeTone: badgeTone,
                showsIndicatorDot: showsIndicatorDot,
                indicatorDotTone: indicatorDotTone
            )
        else {
            return baseLabel
        }
        if trimmedBase.isEmpty {
            return summary
        }
        if trimmedBase.contains(summary) {
            return trimmedBase
        }
        return String(
            format: GotooL10n.text("a11y.badge.labelWithSummary", defaultValue: "%@, %@"),
            trimmedBase,
            summary
        )
    }

    public static func resolvedBadgeHelp(
        baseHelp: String?,
        badgeCount: Int,
        badgeTone: GotooIndicatorTone,
        showsIndicatorDot: Bool,
        indicatorDotTone: GotooIndicatorTone
    ) -> String? {
        let trimmedHelp = baseHelp?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard
            let summary = badgeSummary(
                badgeCount: badgeCount,
                badgeTone: badgeTone,
                showsIndicatorDot: showsIndicatorDot,
                indicatorDotTone: indicatorDotTone
            )
        else {
            return baseHelp
        }
        if trimmedHelp.isEmpty {
            return summary
        }
        if trimmedHelp.contains(summary) {
            return trimmedHelp
        }
        return String(
            format: GotooL10n.text("a11y.badge.labelWithSummary", defaultValue: "%@, %@"),
            trimmedHelp,
            summary
        )
    }
}

/// Shared shape-coded badge & indicator dot presenter for `GotooPillButton` and `IconToolButton`.
@MainActor
public enum GotooButtonBadgePresenter {
    public enum BadgeShape: String, Equatable, Sendable {
        case capsule
        case notchedRoundedSquare
        case chamferedHexagon
    }

    public enum IndicatorDotShape: String, Equatable, Sendable {
        case circle
        case notchedSquareAlert
        case diamondCheckmark
        case warningTriangle
        case hollowRing
    }

    public struct BadgeLayout: Equatable, Sendable {
        public let rect: NSRect
        public let text: String
        public let shape: BadgeShape
        public let tone: GotooIndicatorTone
        public let fontSize: CGFloat
        public let measuredTextSize: NSSize
        public let isAbbreviated: Bool
    }

    public struct IndicatorDotLayout: Equatable, Sendable {
        public let rect: NSRect
        public let shape: IndicatorDotShape
        public let tone: GotooIndicatorTone
    }

    public static func badgeShape(for tone: GotooIndicatorTone) -> BadgeShape {
        switch tone {
        case .danger, .warning:
            return .notchedRoundedSquare
        case .success:
            return .chamferedHexagon
        case .accent, .neutral, .none:
            return .capsule
        }
    }

    public static func badgeTextPrefix(for tone: GotooIndicatorTone) -> String {
        switch tone {
        case .danger, .warning:
            return "!"
        case .success:
            return "✓"
        case .accent, .neutral, .none:
            return ""
        }
    }

    public static func indicatorDotShape(for tone: GotooIndicatorTone) -> IndicatorDotShape {
        switch tone {
        case .danger:
            return .notchedSquareAlert
        case .warning:
            return .warningTriangle
        case .success:
            return .diamondCheckmark
        case .accent:
            return .circle
        case .neutral, .none:
            return .hollowRing
        }
    }

    public static func formattedBadgeText(count: Int, tone: GotooIndicatorTone, maxDisplayCount: Int) -> String {
        let clampedCount = max(0, count)
        let prefix = badgeTextPrefix(for: tone)
        let digits = clampedCount > maxDisplayCount ? "\(maxDisplayCount)+" : "\(clampedCount)"
        return "\(prefix)\(digits)"
    }

    public static func accessibilityLabel(
        baseLabel: String?,
        badgeCount: Int,
        badgeTone: GotooIndicatorTone,
        showsIndicatorDot: Bool,
        indicatorDotTone: GotooIndicatorTone
    ) -> String? {
        GotooAccessibilityHelpers.resolvedBadgeLabel(
            baseLabel: baseLabel,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }

    public static func accessibilityHelp(
        baseHelp: String?,
        badgeCount: Int,
        badgeTone: GotooIndicatorTone,
        showsIndicatorDot: Bool,
        indicatorDotTone: GotooIndicatorTone
    ) -> String? {
        GotooAccessibilityHelpers.resolvedBadgeHelp(
            baseHelp: baseHelp,
            badgeCount: badgeCount,
            badgeTone: badgeTone,
            showsIndicatorDot: showsIndicatorDot,
            indicatorDotTone: indicatorDotTone
        )
    }

    private static func measureGlyphSize(for text: String, font: NSFont) -> NSSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let nsSize = (text as NSString).size(withAttributes: attrs)
        let ink = GotooTextMetrics.opticalInkBounds(for: text, attributes: attrs)
        return NSSize(
            width: ceil(max(nsSize.width, ink.width)),
            height: ceil(max(nsSize.height, ink.height))
        )
    }

    public static func measureBadgeLayout(
        count: Int,
        tone: GotooIndicatorTone,
        in containerBounds: NSRect,
        baseFont: NSFont,
        maxDisplayCount: Int = 99,
        minHeight: CGFloat = 11,
        trailingInset: CGFloat = 0,
        topInset: CGFloat = 0,
        isFlipped: Bool,
        differentiateWithoutColor: Bool = false
    ) -> BadgeLayout? {
        guard count > 0, tone != .none, containerBounds.width > 0, containerBounds.height > 0 else {
            return nil
        }
        let shape = badgeShape(for: tone)
        let maxAllowedWidth = max(1, containerBounds.width - trailingInset)
        let maxAllowedHeight = max(1, containerBounds.height - topInset)
        let minHPad: CGFloat = shape == .chamferedHexagon ? 2.5 : 2.0
        let minVPad: CGFloat = 1.0
        let preferredHPad =
            max(minHPad, round(baseFont.pointSize * (shape == .chamferedHexagon ? 0.32 : 0.26)))
            + (differentiateWithoutColor ? 1.0 : 0.0)
        let preferredVPad = max(minVPad, round(baseFont.pointSize * 0.14))

        var text = formattedBadgeText(count: count, tone: tone, maxDisplayCount: maxDisplayCount)
        var isAbbreviated = count > maxDisplayCount
        var activeFont = baseFont
        var measured = measureGlyphSize(for: text, font: activeFont)

        if measured.width + preferredHPad * 2 > maxAllowedWidth, count > 9, maxDisplayCount > 9 {
            text = formattedBadgeText(count: count, tone: tone, maxDisplayCount: 9)
            isAbbreviated = true
            measured = measureGlyphSize(for: text, font: activeFont)
        }

        var usedHPad = preferredHPad
        var usedVPad = preferredVPad

        if measured.width + usedHPad * 2 > maxAllowedWidth {
            usedHPad = minHPad
        }
        if measured.height + usedVPad * 2 > maxAllowedHeight {
            usedVPad = minVPad
        }

        let availableTextWidth = max(1, maxAllowedWidth - usedHPad * 2)
        let availableTextHeight = max(1, maxAllowedHeight - usedVPad * 2)

        if measured.width > availableTextWidth || measured.height > availableTextHeight {
            let widthScale = availableTextWidth / max(1, measured.width)
            let heightScale = availableTextHeight / max(1, measured.height)
            let fitScale = min(1.0, min(widthScale, heightScale))
            let fittedSize = max(6.5, floor(baseFont.pointSize * fitScale * 2.0) / 2.0)
            if fittedSize < baseFont.pointSize {
                activeFont = NSFont(descriptor: baseFont.fontDescriptor, size: fittedSize) ?? baseFont
                measured = measureGlyphSize(for: text, font: activeFont)
            }
        }

        let badgeHeight = min(maxAllowedHeight, ceil(max(minHeight, measured.height + usedVPad * 2)))
        let badgeWidth = min(maxAllowedWidth, ceil(max(badgeHeight, measured.width + usedHPad * 2)))
        let x = max(containerBounds.minX, containerBounds.maxX - badgeWidth - trailingInset)
        let y =
            isFlipped
            ? min(containerBounds.maxY - badgeHeight, containerBounds.minY + topInset)
            : max(containerBounds.minY, containerBounds.maxY - badgeHeight - topInset)

        return BadgeLayout(
            rect: NSRect(x: x, y: y, width: badgeWidth, height: badgeHeight),
            text: text,
            shape: shape,
            tone: tone,
            fontSize: activeFont.pointSize,
            measuredTextSize: measured,
            isAbbreviated: isAbbreviated
        )
    }

    public static func measureIndicatorDotLayout(
        tone: GotooIndicatorTone,
        in containerBounds: NSRect,
        baseSize: CGFloat = 6.5,
        trailingInset: CGFloat = 1.5,
        topInset: CGFloat = 1.5,
        isFlipped: Bool,
        textScale: CGFloat = DesignTokens.activeTextScale,
        differentiateWithoutColor: Bool = false
    ) -> IndicatorDotLayout? {
        guard tone != .none, containerBounds.width > 0, containerBounds.height > 0 else {
            return nil
        }
        let clampedScale = DesignTokens.clampedTextScale(textScale)
        let scaleFactor = 1.0 + (clampedScale - 1.0) * 0.45
        let rawSide = ceil(baseSize * scaleFactor) + (differentiateWithoutColor ? 1.0 : 0.0)
        let maxSide = max(4.0, min(containerBounds.width - trailingInset, containerBounds.height - topInset))
        let side = min(rawSide, maxSide)
        let x = max(containerBounds.minX, containerBounds.maxX - side - trailingInset)
        let y =
            isFlipped
            ? min(containerBounds.maxY - side, containerBounds.minY + topInset)
            : max(containerBounds.minY, containerBounds.maxY - side - topInset)
        return IndicatorDotLayout(
            rect: NSRect(x: x, y: y, width: side, height: side),
            shape: indicatorDotShape(for: tone),
            tone: tone
        )
    }

    public static func badgePath(in rect: NSRect, shape: BadgeShape, isFlipped: Bool) -> NSBezierPath {
        switch shape {
        case .capsule:
            return NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        case .notchedRoundedSquare:
            let notch = min(3.0, min(rect.width, rect.height) * 0.26)
            let r = min(2.2, min(rect.width, rect.height) * 0.18)
            let path = NSBezierPath()
            if isFlipped {
                path.move(to: NSPoint(x: rect.minX + notch, y: rect.minY))
                path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
                path.curve(
                    to: NSPoint(x: rect.maxX, y: rect.minY + r),
                    controlPoint1: NSPoint(x: rect.maxX, y: rect.minY),
                    controlPoint2: NSPoint(x: rect.maxX, y: rect.minY)
                )
                path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
                path.curve(
                    to: NSPoint(x: rect.maxX - r, y: rect.maxY),
                    controlPoint1: NSPoint(x: rect.maxX, y: rect.maxY),
                    controlPoint2: NSPoint(x: rect.maxX, y: rect.maxY)
                )
                path.line(to: NSPoint(x: rect.minX + r, y: rect.maxY))
                path.curve(
                    to: NSPoint(x: rect.minX, y: rect.maxY - r),
                    controlPoint1: NSPoint(x: rect.minX, y: rect.maxY),
                    controlPoint2: NSPoint(x: rect.minX, y: rect.maxY)
                )
                path.line(to: NSPoint(x: rect.minX, y: rect.minY + notch))
                path.close()
            } else {
                path.move(to: NSPoint(x: rect.minX + notch, y: rect.maxY))
                path.line(to: NSPoint(x: rect.maxX - r, y: rect.maxY))
                path.curve(
                    to: NSPoint(x: rect.maxX, y: rect.maxY - r),
                    controlPoint1: NSPoint(x: rect.maxX, y: rect.maxY),
                    controlPoint2: NSPoint(x: rect.maxX, y: rect.maxY)
                )
                path.line(to: NSPoint(x: rect.maxX, y: rect.minY + r))
                path.curve(
                    to: NSPoint(x: rect.maxX - r, y: rect.minY),
                    controlPoint1: NSPoint(x: rect.maxX, y: rect.minY),
                    controlPoint2: NSPoint(x: rect.maxX, y: rect.minY)
                )
                path.line(to: NSPoint(x: rect.minX + r, y: rect.minY))
                path.curve(
                    to: NSPoint(x: rect.minX, y: rect.minY + r),
                    controlPoint1: NSPoint(x: rect.minX, y: rect.minY),
                    controlPoint2: NSPoint(x: rect.minX, y: rect.minY)
                )
                path.line(to: NSPoint(x: rect.minX, y: rect.maxY - notch))
                path.close()
            }
            return path
        case .chamferedHexagon:
            let bevel = min(3.2, min(rect.width * 0.24, rect.height * 0.34))
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX + bevel, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX - bevel, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.midY))
            path.line(to: NSPoint(x: rect.maxX - bevel, y: rect.maxY))
            path.line(to: NSPoint(x: rect.minX + bevel, y: rect.maxY))
            path.line(to: NSPoint(x: rect.minX, y: rect.midY))
            path.close()
            return path
        }
    }

    public static func indicatorDotPath(in rect: NSRect, shape: IndicatorDotShape, isFlipped: Bool) -> NSBezierPath {
        switch shape {
        case .circle, .hollowRing:
            return NSBezierPath(ovalIn: rect)
        case .notchedSquareAlert:
            let r = min(1.5, rect.width * 0.22)
            return NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        case .diamondCheckmark:
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.midX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.midY))
            path.line(to: NSPoint(x: rect.midX, y: rect.maxY))
            path.line(to: NSPoint(x: rect.minX, y: rect.midY))
            path.close()
            return path
        case .warningTriangle:
            let path = NSBezierPath()
            if isFlipped {
                path.move(to: NSPoint(x: rect.midX, y: rect.minY))
                path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
                path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
            } else {
                path.move(to: NSPoint(x: rect.midX, y: rect.maxY))
                path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
                path.line(to: NSPoint(x: rect.minX, y: rect.minY))
            }
            path.close()
            return path
        }
    }

    @discardableResult
    public static func drawBadge(
        count: Int,
        tone: GotooIndicatorTone,
        in containerBounds: NSRect,
        baseFont: NSFont,
        theme: ResolvedTheme,
        haloColor: NSColor? = nil,
        maxDisplayCount: Int = 99,
        minHeight: CGFloat = 11,
        trailingInset: CGFloat = 0,
        topInset: CGFloat = 0,
        isFlipped: Bool,
        backingScale: CGFloat = 2.0
    ) -> BadgeLayout? {
        guard
            let layout = measureBadgeLayout(
                count: count,
                tone: tone,
                in: containerBounds,
                baseFont: baseFont,
                maxDisplayCount: maxDisplayCount,
                minHeight: minHeight,
                trailingInset: trailingInset,
                topInset: topInset,
                isFlipped: isFlipped,
                differentiateWithoutColor: theme.differentiateWithoutColor
            )
        else {
            return nil
        }

        let path = badgePath(in: layout.rect, shape: layout.shape, isFlipped: isFlipped)
        if let haloColor {
            haloColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        theme.indicatorColor(for: tone).setFill()
        path.fill()

        let fgColor = theme.indicatorForegroundColor(for: tone)
        if theme.differentiateWithoutColor {
            let innerRect = layout.rect.insetBy(dx: 0.5, dy: 0.5)
            if innerRect.width > 2, innerRect.height > 2 {
                let innerPath = badgePath(in: innerRect, shape: layout.shape, isFlipped: isFlipped)
                fgColor.withAlphaComponent(0.65).setStroke()
                innerPath.lineWidth = 0.75
                innerPath.stroke()
            }
        }

        let resolvedFont: NSFont
        if abs(layout.fontSize - baseFont.pointSize) > 0.01 {
            resolvedFont = NSFont(descriptor: baseFont.fontDescriptor, size: layout.fontSize) ?? baseFont
        } else {
            resolvedFont = baseFont
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: fgColor,
        ]
        GotooTextMetrics.drawOpticallyCenteredText(
            layout.text,
            attributes: attrs,
            in: layout.rect,
            alignment: .center,
            isFlipped: isFlipped,
            backingScale: backingScale
        )
        return layout
    }

    @discardableResult
    public static func drawIndicatorDot(
        tone: GotooIndicatorTone,
        in containerBounds: NSRect,
        theme: ResolvedTheme,
        haloColor: NSColor? = nil,
        baseSize: CGFloat = 6.5,
        trailingInset: CGFloat = 1.5,
        topInset: CGFloat = 1.5,
        isFlipped: Bool
    ) -> IndicatorDotLayout? {
        guard
            let layout = measureIndicatorDotLayout(
                tone: tone,
                in: containerBounds,
                baseSize: baseSize,
                trailingInset: trailingInset,
                topInset: topInset,
                isFlipped: isFlipped,
                differentiateWithoutColor: theme.differentiateWithoutColor
            )
        else {
            return nil
        }

        let rect = layout.rect
        let path = indicatorDotPath(in: rect, shape: layout.shape, isFlipped: isFlipped)
        if let haloColor {
            haloColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }

        let fillColor = theme.indicatorColor(for: tone)
        let fgColor = theme.indicatorForegroundColor(for: tone)

        if layout.shape == .hollowRing {
            let ringRect = rect.insetBy(dx: 0.75, dy: 0.75)
            let ringPath = NSBezierPath(ovalIn: ringRect)
            fillColor.setStroke()
            ringPath.lineWidth = 1.25
            ringPath.stroke()
            return layout
        }

        fillColor.setFill()
        path.fill()

        if theme.differentiateWithoutColor {
            fgColor.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }

        switch layout.shape {
        case .diamondCheckmark:
            let check = NSBezierPath()
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.lineWidth = max(0.95, rect.width * 0.14)
            if isFlipped {
                check.move(to: NSPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.52))
                check.line(to: NSPoint(x: rect.minX + rect.width * 0.45, y: rect.minY + rect.height * 0.68))
                check.line(to: NSPoint(x: rect.minX + rect.width * 0.73, y: rect.minY + rect.height * 0.34))
            } else {
                check.move(to: NSPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.48))
                check.line(to: NSPoint(x: rect.minX + rect.width * 0.45, y: rect.minY + rect.height * 0.32))
                check.line(to: NSPoint(x: rect.minX + rect.width * 0.73, y: rect.minY + rect.height * 0.66))
            }
            fgColor.setStroke()
            check.stroke()
        case .notchedSquareAlert:
            let bar = NSBezierPath()
            bar.lineCapStyle = .round
            bar.lineWidth = max(1.0, rect.width * 0.16)
            if isFlipped {
                bar.move(to: NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.22))
                bar.line(to: NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.56))
            } else {
                bar.move(to: NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.78))
                bar.line(to: NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.44))
            }
            fgColor.setStroke()
            bar.stroke()
            let dotSize = max(1.0, rect.width * 0.18)
            let dotY =
                isFlipped
                ? (rect.minY + rect.height * 0.72 - dotSize / 2)
                : (rect.minY + rect.height * 0.28 - dotSize / 2)
            let dotRect = NSRect(x: rect.midX - dotSize / 2, y: dotY, width: dotSize, height: dotSize)
            fgColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        case .circle, .warningTriangle, .hollowRing:
            break
        }

        return layout
    }
}

/// 共享无障碍代理元素：为自定义绘制的复合控件暴露子元素角色、标签、状态、动态屏幕坐标与按压动作。
@MainActor
public final class GotooAccessibilityProxyElement: NSAccessibilityElement {
    public weak var hostView: NSView?
    public var localFrameProvider: () -> NSRect
    public var roleValue: NSAccessibility.Role
    public var subroleValue: NSAccessibility.Subrole?
    public var labelProvider: () -> String?
    public var helpProvider: () -> String?
    public var valueProvider: (() -> Any?)?
    public var enabledProvider: () -> Bool
    public var selectedProvider: (() -> Bool)?
    public var pressHandler: (() -> Bool)?
    public var customActionsProvider: (() -> [NSAccessibilityCustomAction])?

    public init(
        hostView: NSView,
        role: NSAccessibility.Role,
        subrole: NSAccessibility.Subrole? = nil,
        localFrame: @escaping () -> NSRect,
        label: @escaping () -> String?,
        help: @escaping () -> String? = { nil },
        value: (() -> Any?)? = nil,
        isEnabled: @escaping () -> Bool = { true },
        isSelected: (() -> Bool)? = nil,
        onPress: (() -> Bool)? = nil,
        customActions: (() -> [NSAccessibilityCustomAction])? = nil
    ) {
        self.hostView = hostView
        self.roleValue = role
        self.subroleValue = subrole
        self.localFrameProvider = localFrame
        self.labelProvider = label
        self.helpProvider = help
        self.valueProvider = value
        self.enabledProvider = isEnabled
        self.selectedProvider = isSelected
        self.pressHandler = onPress
        self.customActionsProvider = customActions
        super.init()
        setAccessibilityParent(hostView)
    }

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityParent() -> Any? { hostView }
    public override func accessibilityRole() -> NSAccessibility.Role? { roleValue }
    public override func accessibilitySubrole() -> NSAccessibility.Subrole? { subroleValue }
    public override func accessibilityLabel() -> String? { labelProvider() }
    public override func accessibilityHelp() -> String? { helpProvider() }
    public override func accessibilityValue() -> Any? { valueProvider?() }
    public override func isAccessibilityEnabled() -> Bool { enabledProvider() }
    public override func isAccessibilitySelected() -> Bool { selectedProvider?() ?? false }

    public override func accessibilityFrame() -> NSRect {
        guard let hostView else { return .zero }
        return NSAccessibility.screenRect(fromView: hostView, rect: localFrameProvider())
    }

    public override func accessibilityPerformPress() -> Bool {
        guard enabledProvider(), let pressHandler else { return false }
        return pressHandler()
    }

    public override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        customActionsProvider?()
    }
}

public enum TooltipBeakEdge: Equatable, Sendable {
    case top
    case bottom
    case leading
}

public enum TooltipPreferredSide: Equatable, Sendable {
    case vertical
    case trailing
}

public enum TooltipTrigger: Equatable, Sendable {
    case hover
    case focus
}

public struct TooltipPlacement: Equatable, Sendable {
    public let visualFrame: NSRect
    public let panelFrame: NSRect
    public let beakEdge: TooltipBeakEdge
    public let beakCenterXInPanel: CGFloat
    public let beakCenterYInPanel: CGFloat

    public init(
        visualFrame: NSRect,
        panelFrame: NSRect,
        beakEdge: TooltipBeakEdge,
        beakCenterXInPanel: CGFloat,
        beakCenterYInPanel: CGFloat = 0
    ) {
        self.visualFrame = visualFrame
        self.panelFrame = panelFrame
        self.beakEdge = beakEdge
        self.beakCenterXInPanel = beakCenterXInPanel
        self.beakCenterYInPanel = beakCenterYInPanel
    }
}

/// Gotoo 悬浮提示视觉色板（统一遵循半透明高对比表面，并针对浅色/深色与高对比度模式自适应）。
public struct TooltipResolvedPalette: Equatable, Sendable {
    public let fillColor: NSColor
    public let innerRimColor: NSColor
    public let borderColor: NSColor
    public let borderWidth: CGFloat
    public let shadowColor: NSColor
    public let contactShadowColor: NSColor
    public let shadowBlurRadius: CGFloat
    public let primaryTextColor: NSColor
    public let secondaryTextColor: NSColor
    public let keycapFillColor: NSColor
    public let keycapBorderColor: NSColor
    public let keycapTextColor: NSColor
}

/// 悬浮提示实际墨迹渲染边距与中线信息（用于光学居中校准与回归测试）。
public struct TooltipRenderedInkMargins: Equatable, Sendable {
    public let leading: CGFloat
    public let trailing: CGFloat
    public let top: CGFloat
    public let bottom: CGFloat
    public let labelMidY: CGFloat
    public let shortcutMidY: CGFloat?
    public let keycapLeading: CGFloat?
    public let keycapTrailing: CGFloat?
    public let keycapTop: CGFloat?
    public let keycapBottom: CGFloat?
}

/// Gotoo 全局轻量悬停浮层控制器：鼠标悬停按钮/图标时无感浮现简洁名称（支持单/双行与侧栏右置）。
@MainActor
public final class GotooTooltipController {
    public static let shared = GotooTooltipController()

    public static func resolvedPalette(for theme: ResolvedTheme) -> TooltipResolvedPalette {
        if theme.isDark {
            return TooltipResolvedPalette(
                fillColor: theme.surfaceRaised.withAlphaComponent(theme.isIncreasedContrast ? 0.96 : 0.88),
                innerRimColor: theme.paneInnerRim.withAlphaComponent(theme.isIncreasedContrast ? 0.24 : 0.14),
                borderColor: theme.isIncreasedContrast ? theme.strokeStrong : theme.paneBorderOuter,
                borderWidth: theme.isIncreasedContrast ? 1.0 : 0.75,
                shadowColor: theme.shadowColor.withAlphaComponent(0.42),
                contactShadowColor: theme.shadowColor.withAlphaComponent(0.24),
                shadowBlurRadius: 10,
                primaryTextColor: theme.inkPrimary,
                secondaryTextColor: theme.inkSecondary,
                keycapFillColor: theme.inkPrimary.withAlphaComponent(0.10),
                keycapBorderColor: theme.inkPrimary.withAlphaComponent(0.16),
                keycapTextColor: theme.inkSecondary
            )
        }
        return TooltipResolvedPalette(
            fillColor: theme.surfaceRaised.withAlphaComponent(theme.isIncreasedContrast ? 0.96 : 0.90),
            innerRimColor: theme.surfaceRaised.withAlphaComponent(0.70),
            borderColor: theme.strokeStrong,
            borderWidth: theme.isIncreasedContrast ? 1.0 : 0.75,
            shadowColor: theme.shadowColor.withAlphaComponent(0.14),
            contactShadowColor: theme.shadowColor.withAlphaComponent(0.08),
            shadowBlurRadius: 8,
            primaryTextColor: theme.inkPrimary,
            secondaryTextColor: theme.inkSecondary,
            keycapFillColor: theme.inkPrimary.withAlphaComponent(0.065),
            keycapBorderColor: theme.hairline.scalingAlpha(by: 1.35),
            keycapTextColor: theme.inkSecondary
        )
    }

    static let shadowPadX: CGFloat = 12
    static let shadowPadTop: CGFloat = 8
    static let shadowPadBottom: CGFloat = 14
    static let beakWidth: CGFloat = 10
    static let beakHeight: CGFloat = 5
    static let pillHeight: CGFloat = 26
    static let pillCornerRadius: CGFloat = 8
    public static let hoverHideGracePeriod: TimeInterval = 0.18

    private let panel: NSPanel
    private let bubbleView = GotooTooltipBubbleView(frame: .zero)

    private weak var pendingOwner: NSView?
    private weak var currentOwner: NSView?
    private var currentPreferredSide: TooltipPreferredSide = .vertical
    nonisolated(unsafe) private var pendingWork: DispatchWorkItem?
    nonisolated(unsafe) private var pendingHideWork: DispatchWorkItem?
    private var isPointerInsideAnchor: Bool = false
    private var lastDismissTime: CFAbsoluteTime = 0
    nonisolated(unsafe) private var eventMonitor: Any?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    public private(set) var isVisible: Bool = false
    public private(set) var currentDisplayedText: String?
    public private(set) var currentBeakEdge: TooltipBeakEdge?
    public private(set) var currentTrigger: TooltipTrigger?
    public private(set) var isPointerInsideBubble: Bool = false
    public var currentOwnerView: NSView? { currentOwner }
    public var currentPanelFrame: NSRect { panel.frame }
    public var panelIgnoresMouseEvents: Bool { panel.ignoresMouseEvents }
    public var panelIsNonActivating: Bool { panel.styleMask.contains(.nonactivatingPanel) }

    public func currentLineInkMargins() -> [TooltipRenderedInkMargins] {
        bubbleView.lineInkMargins()
    }

    private init() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 50),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = false
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.contentView = bubbleView
        self.panel = p

        bubbleView.onHoverChanged = { [weak self] inside in
            self?.handleBubbleHoverChanged(inside)
        }

        installDismissMonitors()
    }

    deinit {
        pendingWork?.cancel()
        pendingHideWork?.cancel()
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        let nc = NotificationCenter.default
        for obs in observers {
            nc.removeObserver(obs)
        }
        observers.removeAll()
    }

    /// 拼接命令名称与 ShortcutRegistry 实时快捷键绑定（如 `后退 (⌘[)`）。
    public static func tooltipText(_ label: String, action: ShortcutActionID) -> String {
        let sc = AppState.shared.binding(for: action).displayString
        return sc.isEmpty ? label : "\(label) (\(sc))"
    }

    private static func isFunctionKeyToken(_ token: String) -> Bool {
        guard token.hasPrefix("F"), token.count >= 2, token.count <= 3,
            let num = Int(token.dropFirst()), (1...12).contains(num)
        else { return false }
        return true
    }

    /// 拆分单行提示文本中的操作名称与快捷键徽标，兼容括号形式 `名称 (⌘[)` 与空格分隔形式 `名称 ⌘[`。
    public static func parseTooltipLine(_ rawLine: String) -> (label: String, shortcut: String?) {
        let shortcutHints = ["⌘", "⌥", "⌃", "⇧", "⇥", "Space", "Esc", "Return", "Enter", "Tab", "⌫", "↵", "↑", "↓", "←", "→"]
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }

        if let openRange = trimmed.range(of: " (", options: .backwards),
            trimmed.hasSuffix(")")
        {
            let innerStart = openRange.upperBound
            let innerEnd = trimmed.index(before: trimmed.endIndex)
            let inner = String(trimmed[innerStart..<innerEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && (shortcutHints.contains(where: { inner.contains($0) }) || isFunctionKeyToken(inner)) {
                let label = String(trimmed[..<openRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                return label.isEmpty ? (inner, nil) : (label, inner)
            }
        }

        if let lastSpace = trimmed.range(of: " ", options: .backwards) {
            let trailing = String(trimmed[lastSpace.upperBound...])
            let startsWithModifier =
                trailing.hasPrefix("⌘")
                || trailing.hasPrefix("⌥")
                || trailing.hasPrefix("⌃")
                || trailing.hasPrefix("⇧")
            if startsWithModifier || isFunctionKeyToken(trailing) || trailing == "⇥" {
                let label = String(trimmed[..<lastSpace.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty {
                    return (label, trailing)
                }
            }
        }

        return (trimmed, nil)
    }

    /// 规范化提示文本：保留操作名称与快捷键组合（如 `后退 (⌘[)` -> `后退 ⌘[`），最多保留两行。
    public static func displayButtonName(from raw: String) -> String {
        let rawLines = raw.components(separatedBy: .newlines)
        var formattedLines: [String] = []
        for line in rawLines {
            let parsed = parseTooltipLine(line)
            guard !parsed.label.isEmpty else { continue }
            if let shortcut = parsed.shortcut {
                formattedLines.append("\(parsed.label) \(shortcut)")
            } else {
                formattedLines.append(parsed.label)
            }
            if formattedLines.count >= 2 {
                break
            }
        }
        return formattedLines.joined(separator: "\n")
    }

    public static func computedPanelFrame(
        panelSize: NSSize,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        gap: CGFloat = 6
    ) -> NSRect {
        let marginX: CGFloat = 8
        let marginY: CGFloat = 6
        let minX = visibleScreenFrame.minX + marginX
        let maxX = max(minX, visibleScreenFrame.maxX - panelSize.width - marginX)
        let x = min(maxX, max(minX, round(anchorScreenRect.midX - panelSize.width / 2)))

        var y = anchorScreenRect.minY - gap - panelSize.height
        if y < visibleScreenFrame.minY + marginY {
            y = anchorScreenRect.maxY + gap
        }
        let minY = visibleScreenFrame.minY + marginY
        let maxY = max(minY, visibleScreenFrame.maxY - panelSize.height - marginY)
        y = min(maxY, max(minY, round(y)))
        return NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
    }

    public static func computedPlacement(
        pillWidth: CGFloat,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        gap: CGFloat = 4
    ) -> TooltipPlacement {
        computedPlacement(
            pillSize: NSSize(width: pillWidth, height: pillHeight),
            anchorScreenRect: anchorScreenRect,
            visibleScreenFrame: visibleScreenFrame,
            preferredSide: .vertical,
            gap: gap
        )
    }

    public static func computedPlacement(
        pillSize: NSSize,
        anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        preferredSide: TooltipPreferredSide = .vertical,
        gap: CGFloat = 4
    ) -> TooltipPlacement {
        if preferredSide == .trailing {
            let marginX: CGFloat = 8
            let marginY: CGFloat = 6
            let visualSize = NSSize(width: pillSize.width + beakHeight, height: pillSize.height)
            let maxX = max(visibleScreenFrame.minX + marginX, visibleScreenFrame.maxX - visualSize.width - marginX)
            let x = min(maxX, max(visibleScreenFrame.minX + marginX, round(anchorScreenRect.maxX + gap)))
            let minY = visibleScreenFrame.minY + marginY
            let maxY = max(minY, visibleScreenFrame.maxY - visualSize.height - marginY)
            let y = min(maxY, max(minY, round(anchorScreenRect.midY - visualSize.height / 2)))
            let visualFrame = NSRect(origin: NSPoint(x: x, y: y), size: visualSize)
            let panelFrame = NSRect(
                x: visualFrame.minX - shadowPadX,
                y: visualFrame.minY - shadowPadBottom,
                width: visualFrame.width + shadowPadX * 2,
                height: visualFrame.height + shadowPadTop + shadowPadBottom
            )
            let rawBeakY = anchorScreenRect.midY - panelFrame.minY
            let minBeakY = shadowPadBottom + pillCornerRadius + beakWidth / 2 + 1
            let maxBeakY = max(minBeakY, shadowPadBottom + pillSize.height - pillCornerRadius - beakWidth / 2 - 1)
            let clampedBeakY = min(maxBeakY, max(minBeakY, round(rawBeakY)))
            return TooltipPlacement(
                visualFrame: visualFrame,
                panelFrame: panelFrame,
                beakEdge: .leading,
                beakCenterXInPanel: shadowPadX,
                beakCenterYInPanel: clampedBeakY
            )
        }

        let visualSize = NSSize(width: pillSize.width, height: pillSize.height + beakHeight)
        let visualFrame = computedPanelFrame(
            panelSize: visualSize,
            anchorScreenRect: anchorScreenRect,
            visibleScreenFrame: visibleScreenFrame,
            gap: gap
        )
        let beakEdge: TooltipBeakEdge = (visualFrame.maxY <= anchorScreenRect.minY + 1) ? .top : .bottom
        let panelFrame = NSRect(
            x: visualFrame.minX - shadowPadX,
            y: visualFrame.minY - shadowPadBottom,
            width: visualFrame.width + shadowPadX * 2,
            height: visualFrame.height + shadowPadTop + shadowPadBottom
        )
        let rawBeakX = anchorScreenRect.midX - panelFrame.minX
        let minBeakX = shadowPadX + pillCornerRadius + beakWidth / 2 + 1
        let maxBeakX = max(minBeakX, shadowPadX + pillSize.width - pillCornerRadius - beakWidth / 2 - 1)
        let clampedBeakX = min(maxBeakX, max(minBeakX, round(rawBeakX)))
        return TooltipPlacement(
            visualFrame: visualFrame,
            panelFrame: panelFrame,
            beakEdge: beakEdge,
            beakCenterXInPanel: clampedBeakX,
            beakCenterYInPanel: shadowPadBottom + pillSize.height / 2
        )
    }

    public func schedule(
        text: String?,
        for owner: NSView,
        anchorRect: NSRect,
        preferredSide: TooltipPreferredSide = .vertical
    ) {
        let rawText = text ?? ""
        let clean = Self.displayButtonName(from: rawText)
        guard !clean.isEmpty, owner.window != nil, !owner.isHiddenOrHasHiddenAncestor else {
            hide(for: owner)
            return
        }

        cancelPendingHide()
        isPointerInsideAnchor = true

        if isVisible, currentOwner === owner, currentTrigger == .focus, clean == currentDisplayedText {
            return
        }

        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = owner

        let now = CFAbsoluteTimeGetCurrent()
        let isWarmSwitch = isVisible || (now - lastDismissTime) < 0.35
        let delay: TimeInterval = isWarmSwitch ? 0.02 : 0.22

        let work = DispatchWorkItem { [weak self, weak owner] in
            guard let self, let owner else { return }
            guard self.pendingOwner === owner,
                let win = owner.window,
                win.isVisible,
                !owner.isHiddenOrHasHiddenAncestor
            else {
                return
            }
            self.showImmediately(text: rawText, for: owner, anchorRect: anchorRect, preferredSide: preferredSide, trigger: .hover)
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func showForFocus(
        text: String?,
        for owner: NSView,
        anchorRect: NSRect,
        preferredSide: TooltipPreferredSide = .vertical
    ) {
        let rawText = text ?? ""
        let clean = Self.displayButtonName(from: rawText)
        guard !clean.isEmpty, owner.window != nil, !owner.isHiddenOrHasHiddenAncestor else {
            hideForFocus(for: owner)
            return
        }
        showImmediately(
            text: rawText,
            for: owner,
            anchorRect: anchorRect,
            preferredSide: preferredSide,
            trigger: .focus
        )
    }

    public func showImmediately(
        text: String,
        for owner: NSView,
        anchorRect: NSRect,
        preferredSide: TooltipPreferredSide = .vertical,
        trigger: TooltipTrigger = .hover
    ) {
        let clean = Self.displayButtonName(from: text)
        guard !clean.isEmpty, let window = owner.window else {
            hide(for: owner)
            return
        }

        cancelPendingHide()
        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = nil

        let pillSize = bubbleView.measurePillSize(for: text)
        let rectInWindow = owner.convert(anchorRect, to: nil)
        let anchorScreenRect = window.convertToScreen(rectInWindow)
        let visibleFrame =
            window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = Self.computedPlacement(
            pillSize: pillSize,
            anchorScreenRect: anchorScreenRect,
            visibleScreenFrame: visibleFrame,
            preferredSide: preferredSide
        )

        let wasVisible = isVisible
        let sameOwner = (currentOwner === owner)
        currentOwner = owner
        currentPreferredSide = preferredSide
        currentDisplayedText = clean
        currentBeakEdge = placement.beakEdge
        currentTrigger = trigger
        isPointerInsideAnchor = (trigger == .hover)
        if !wasVisible || !sameOwner {
            isPointerInsideBubble = false
        }
        isVisible = true

        panel.appearance = AppState.shared.resolvedTheme.appearance
        bubbleView.configure(
            text: text,
            pillSize: pillSize,
            beakEdge: placement.beakEdge,
            beakCenterX: placement.beakCenterXInPanel,
            beakCenterY: placement.beakCenterYInPanel
        )
        bubbleView.frame = NSRect(origin: .zero, size: placement.panelFrame.size)

        if !wasVisible && AppState.shared.settings.motionSpeed.effectiveDuration > 0 {
            var startFrame = placement.panelFrame
            switch placement.beakEdge {
            case .top: startFrame.origin.y += 3
            case .bottom: startFrame.origin.y -= 3
            case .leading: startFrame.origin.x -= 3
            }
            panel.alphaValue = 0
            panel.setFrame(startFrame, display: true)
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.13
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(placement.panelFrame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrame(placement.panelFrame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
        }
    }

    public func updateIfShowing(text: String?, for owner: NSView) {
        guard isVisible, currentOwner === owner else { return }
        let rawText = text ?? ""
        let clean = Self.displayButtonName(from: rawText)
        guard !clean.isEmpty else {
            hide(for: owner)
            return
        }
        guard clean != currentDisplayedText else { return }
        showImmediately(
            text: rawText,
            for: owner,
            anchorRect: owner.bounds,
            preferredSide: currentPreferredSide,
            trigger: currentTrigger ?? .hover
        )
    }

    public func refreshThemeIfVisible() {
        guard isVisible else { return }
        panel.appearance = AppState.shared.resolvedTheme.appearance
        bubbleView.needsDisplay = true
    }

    public func scheduleHoverHide(for owner: NSView, delay: TimeInterval = hoverHideGracePeriod) {
        if pendingOwner === owner {
            pendingWork?.cancel()
            pendingWork = nil
            pendingOwner = nil
        }
        guard isVisible, currentOwner === owner else { return }
        guard currentTrigger == .hover else { return }
        isPointerInsideAnchor = false
        if isPointerInsideBubble {
            return
        }
        enqueueDeferredHoverHide(for: owner, delay: delay)
    }

    public func handleBubbleHoverChanged(_ inside: Bool) {
        isPointerInsideBubble = inside
        if inside {
            cancelPendingHide()
            return
        }
        guard isVisible, currentTrigger == .hover, !isPointerInsideAnchor else { return }
        enqueueDeferredHoverHide(for: currentOwner, delay: Self.hoverHideGracePeriod)
    }

    public func hideForFocus(for owner: NSView) {
        if pendingOwner === owner {
            pendingWork?.cancel()
            pendingWork = nil
            pendingOwner = nil
        }
        if currentOwner === owner && currentTrigger == .focus {
            hide(immediately: true)
        }
    }

    private func cancelPendingHide() {
        pendingHideWork?.cancel()
        pendingHideWork = nil
    }

    private func enqueueDeferredHoverHide(for owner: NSView?, delay: TimeInterval) {
        cancelPendingHide()
        if delay <= 0 {
            if isVisible && currentTrigger == .hover && !isPointerInsideAnchor && !isPointerInsideBubble {
                if owner == nil || currentOwner === owner {
                    hide(immediately: true)
                }
            }
            return
        }
        let work = DispatchWorkItem { [weak self, weak owner] in
            guard let self else { return }
            self.pendingHideWork = nil
            guard self.isVisible,
                self.currentTrigger == .hover,
                !self.isPointerInsideAnchor,
                !self.isPointerInsideBubble
            else {
                return
            }
            if let owner, self.currentOwner !== owner {
                return
            }
            self.hide(immediately: true)
        }
        pendingHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func hide(for owner: NSView) {
        if pendingOwner === owner {
            pendingWork?.cancel()
            pendingWork = nil
            pendingOwner = nil
        }
        if currentOwner === owner {
            hide(immediately: true)
        }
    }

    public func hide(immediately: Bool = true) {
        pendingWork?.cancel()
        pendingWork = nil
        pendingOwner = nil
        cancelPendingHide()
        let hadVisible = isVisible
        currentOwner = nil
        currentDisplayedText = nil
        currentBeakEdge = nil
        currentTrigger = nil
        isPointerInsideAnchor = false
        isPointerInsideBubble = false
        if hadVisible {
            lastDismissTime = CFAbsoluteTimeGetCurrent()
            isVisible = false
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    public func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .keyDown {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let isPlainEscape = (event.keyCode == 53 && mods.isEmpty)
            if isPlainEscape {
                if isVisible {
                    hide(immediately: true)
                    return nil
                }
                if pendingWork != nil {
                    hide(immediately: true)
                }
                return event
            }
            let isPlainArrow = (event.keyCode == 123 || event.keyCode == 124 || event.keyCode == 125 || event.keyCode == 126) && mods.isEmpty
            if isPlainArrow && isVisible && currentTrigger == .focus {
                return event
            }
            if isVisible || pendingWork != nil {
                hide(immediately: true)
            }
            return event
        }
        if isVisible || pendingWork != nil {
            hide(immediately: true)
        }
        return event
    }

    private func installDismissMonitors() {
        let nc = NotificationCenter.default
        let winNames: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        for name in winNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let targetWinID = (note.object as? NSWindow).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let ownerWin = self.currentOwner?.window ?? self.pendingOwner?.window {
                        if targetWinID == nil || targetWinID == ObjectIdentifier(ownerWin) {
                            self.hide(immediately: true)
                        }
                    }
                }
            }
            observers.append(obs)
        }

        let appObs = nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hide(immediately: true)
            }
        }
        observers.append(appObs)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleMonitoredEvent(event)
        }
    }
}

@MainActor
private final class GotooTooltipBubbleView: NSView {
    var onHoverChanged: ((Bool) -> Void)?

    private var parsedLines: [(label: String, shortcut: String?)] = []
    private var pillSize: NSSize = NSSize(width: 60, height: GotooTooltipController.pillHeight)
    private var beakEdge: TooltipBeakEdge = .top
    private var beakCenterX: CGFloat = 30
    private var beakCenterY: CGFloat = 27

    private static var primaryFont: NSFont { DesignTokens.fontMedium(11.5) }
    private static var multiPrimaryFont: NSFont { DesignTokens.fontSection(11.5) }
    private static var secondaryFont: NSFont { DesignTokens.fontSmall(10.5) }
    private static var shortcutFont: NSFont { DesignTokens.fontMedium(10.5) }

    private static let horizontalPad: CGFloat = 9
    private static let keycapPadX: CGFloat = 5.5
    private static let keycapGap: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        super.mouseExited(with: event)
    }

    private static func makeFittedCTLine(
        text: String,
        font: NSFont,
        color: NSColor,
        kern: CGFloat? = nil,
        maxWidth: CGFloat? = nil
    ) -> (line: CTLine, inkBounds: CGRect) {
        let attr = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            ]
        )
        if let kern, attr.length > 1 {
            attr.addAttribute(.kern, value: kern, range: NSRange(location: 0, length: attr.length - 1))
        }

        let rawLine = CTLineCreateWithAttributedString(attr)
        let rawInk = CTLineGetBoundsWithOptions(rawLine, .useGlyphPathBounds)
        let finalLine: CTLine
        if let maxWidth, maxWidth > 0, rawInk.width > maxWidth + 0.5 {
            let ellipsisAttr = NSAttributedString(
                string: "…",
                attributes: [
                    .font: font,
                    .foregroundColor: color,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
                ]
            )
            let token = CTLineCreateWithAttributedString(ellipsisAttr)
            finalLine = CTLineCreateTruncatedLine(rawLine, Double(maxWidth), .end, token) ?? rawLine
        } else {
            finalLine = rawLine
        }

        let ink = CTLineGetBoundsWithOptions(finalLine, .useGlyphPathBounds)
        if !ink.isEmpty && ink.width > 0 && ink.height > 0 {
            return (finalLine, ink)
        }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let typoW = CGFloat(CTLineGetTypographicBounds(finalLine, &ascent, &descent, &leading))
        return (finalLine, CGRect(x: 0, y: -descent, width: max(1, typoW), height: max(1, ascent + descent)))
    }

    private static func parseLines(from text: String) -> [(label: String, shortcut: String?)] {
        Array(
            text
                .components(separatedBy: .newlines)
                .map { GotooTooltipController.parseTooltipLine($0) }
                .filter { !$0.label.isEmpty }
                .prefix(2)
        )
    }

    private func measureRequiredPillWidth(for line: (label: String, shortcut: String?), font: NSFont) -> CGFloat {
        let (_, labelInk) = Self.makeFittedCTLine(text: line.label, font: font, color: .white)
        let labelW = ceil(labelInk.width)
        guard let sc = line.shortcut else {
            return labelW + Self.horizontalPad * 2
        }
        let (_, scInk) = Self.makeFittedCTLine(text: sc, font: Self.shortcutFont, color: .white, kern: 0.6)
        let keycapW = ceil(scInk.width) + Self.keycapPadX * 2
        return Self.horizontalPad * 2 + labelW + Self.keycapGap + keycapW
    }

    func measurePillSize(for text: String) -> NSSize {
        let parts = Self.parseLines(from: text)
        if parts.count >= 2 {
            let w0 = measureRequiredPillWidth(for: parts[0], font: Self.multiPrimaryFont)
            let w1 = measureRequiredPillWidth(for: parts[1], font: Self.secondaryFont)
            let (_, ink0) = Self.makeFittedCTLine(text: parts[0].label, font: Self.multiPrimaryFont, color: .white)
            let (_, ink1) = Self.makeFittedCTLine(text: parts[1].label, font: Self.secondaryFont, color: .white)
            let h1 = ceil(max(12, ink0.height))
            let h2 = ceil(max(10, ink1.height))
            let hasShortcut = parts.contains { $0.shortcut != nil }
            let w = min(304, max(56, ceil(max(w0, w1))))
            let h = ceil(h1 + 4 + h2) + (hasShortcut ? 14 : 12)
            return NSSize(width: w, height: max(GotooTooltipController.pillHeight, h))
        }
        if let first = parts.first {
            let measuredW = measureRequiredPillWidth(for: first, font: Self.primaryFont)
            return NSSize(width: min(304, max(38, ceil(measuredW))), height: GotooTooltipController.pillHeight)
        }
        return NSSize(width: 48, height: GotooTooltipController.pillHeight)
    }

    func configure(text: String, pillSize: NSSize, beakEdge: TooltipBeakEdge, beakCenterX: CGFloat, beakCenterY: CGFloat) {
        self.parsedLines = Self.parseLines(from: text)
        self.pillSize = pillSize
        self.beakEdge = beakEdge
        self.beakCenterX = beakCenterX
        self.beakCenterY = beakCenterY
        needsDisplay = true
    }

    private struct LineLayout {
        let labelLine: CTLine
        let labelOrigin: CGPoint
        let renderedLabelInk: CGRect
        let keycapRect: NSRect?
        let shortcutLine: CTLine?
        let shortcutOrigin: CGPoint
        let renderedShortcutInk: CGRect?
        let contentBounds: CGRect
    }

    private func computeLineLayout(
        for item: (label: String, shortcut: String?),
        pillRect: NSRect,
        centerY: CGFloat,
        font: NSFont,
        palette: TooltipResolvedPalette,
        textColor: NSColor,
        scale: CGFloat
    ) -> LineLayout {
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }

        if let sc = item.shortcut {
            let (scLine, scInk) = Self.makeFittedCTLine(text: sc, font: Self.shortcutFont, color: palette.keycapTextColor, kern: 0.6)
            let keycapW = ceil(scInk.width) + Self.keycapPadX * 2
            let keycapH: CGFloat = max(17, ceil(scInk.height) + 6)
            let availW = max(16, pillRect.width - Self.horizontalPad * 2)
            let maxLabelW = max(16, availW - keycapW - Self.keycapGap)
            let (labelLine, labelInk) = Self.makeFittedCTLine(text: item.label, font: font, color: textColor, maxWidth: maxLabelW)
            let drawLabelW = min(maxLabelW, labelInk.width)
            let totalW = drawLabelW + Self.keycapGap + keycapW
            let startX = align(pillRect.minX + (pillRect.width - totalW) / 2)

            let labelOrigin = CGPoint(
                x: align(startX + drawLabelW / 2 - labelInk.midX),
                y: align(centerY - labelInk.midY)
            )
            let capRect = NSRect(
                x: align(startX + drawLabelW + Self.keycapGap),
                y: align(centerY - keycapH / 2),
                width: keycapW,
                height: keycapH
            )
            let scOrigin = CGPoint(
                x: align(capRect.midX - scInk.midX),
                y: align(capRect.midY - scInk.midY)
            )
            let renderedLabelInk = CGRect(
                x: labelOrigin.x + labelInk.minX,
                y: labelOrigin.y + labelInk.minY,
                width: labelInk.width,
                height: labelInk.height
            )
            let renderedScInk = CGRect(
                x: scOrigin.x + scInk.minX,
                y: scOrigin.y + scInk.minY,
                width: scInk.width,
                height: scInk.height
            )
            let contentBounds = renderedLabelInk.union(capRect)
            return LineLayout(
                labelLine: labelLine,
                labelOrigin: labelOrigin,
                renderedLabelInk: renderedLabelInk,
                keycapRect: capRect,
                shortcutLine: scLine,
                shortcutOrigin: scOrigin,
                renderedShortcutInk: renderedScInk,
                contentBounds: contentBounds
            )
        }

        let availW = max(16, pillRect.width - Self.horizontalPad * 2)
        let (labelLine, labelInk) = Self.makeFittedCTLine(text: item.label, font: font, color: textColor, maxWidth: availW)
        let labelOrigin = CGPoint(
            x: align(pillRect.midX - labelInk.midX),
            y: align(centerY - labelInk.midY)
        )
        let renderedLabelInk = CGRect(
            x: labelOrigin.x + labelInk.minX,
            y: labelOrigin.y + labelInk.minY,
            width: labelInk.width,
            height: labelInk.height
        )
        return LineLayout(
            labelLine: labelLine,
            labelOrigin: labelOrigin,
            renderedLabelInk: renderedLabelInk,
            keycapRect: nil,
            shortcutLine: nil,
            shortcutOrigin: .zero,
            renderedShortcutInk: nil,
            contentBounds: renderedLabelInk
        )
    }

    private func computeAllLineLayouts(
        pillRect: NSRect,
        palette: TooltipResolvedPalette,
        scale: CGFloat
    ) -> [LineLayout] {
        if parsedLines.count >= 2 {
            let (_, ink0) = Self.makeFittedCTLine(text: parsedLines[0].label, font: Self.multiPrimaryFont, color: palette.primaryTextColor)
            let (_, ink1) = Self.makeFittedCTLine(text: parsedLines[1].label, font: Self.secondaryFont, color: palette.secondaryTextColor)
            let h1 = max(11, ink0.height)
            let h2 = max(10, ink1.height)
            let lineGap: CGFloat = 4
            let totalH = h1 + lineGap + h2
            let baseBottom = pillRect.minY + (pillRect.height - totalH) / 2
            let l0 = computeLineLayout(
                for: parsedLines[0],
                pillRect: pillRect,
                centerY: baseBottom + h2 + lineGap + h1 / 2,
                font: Self.multiPrimaryFont,
                palette: palette,
                textColor: palette.primaryTextColor,
                scale: scale
            )
            let l1 = computeLineLayout(
                for: parsedLines[1],
                pillRect: pillRect,
                centerY: baseBottom + h2 / 2,
                font: Self.secondaryFont,
                palette: palette,
                textColor: palette.secondaryTextColor,
                scale: scale
            )
            return [l0, l1]
        }
        if let line = parsedLines.first {
            return [
                computeLineLayout(
                    for: line,
                    pillRect: pillRect,
                    centerY: pillRect.midY,
                    font: Self.primaryFont,
                    palette: palette,
                    textColor: palette.primaryTextColor,
                    scale: scale
                )
            ]
        }
        return []
    }

    func lineInkMargins() -> [TooltipRenderedInkMargins] {
        guard !parsedLines.isEmpty else { return [] }
        let palette = GotooTooltipController.resolvedPalette(for: AppState.shared.resolvedTheme)
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let padX = GotooTooltipController.shadowPadX
        let padBottom = GotooTooltipController.shadowPadBottom
        let pillX = padX + (beakEdge == .leading ? GotooTooltipController.beakHeight : 0)
        let pillY = padBottom + (beakEdge == .bottom ? GotooTooltipController.beakHeight : 0)
        let pillRect = NSRect(x: pillX, y: pillY, width: pillSize.width, height: pillSize.height)

        return computeAllLineLayouts(pillRect: pillRect, palette: palette, scale: scale).map { layout in
            let kc = layout.keycapRect
            let sc = layout.renderedShortcutInk
            return TooltipRenderedInkMargins(
                leading: layout.contentBounds.minX - pillRect.minX,
                trailing: pillRect.maxX - layout.contentBounds.maxX,
                top: pillRect.maxY - layout.contentBounds.maxY,
                bottom: layout.contentBounds.minY - pillRect.minY,
                labelMidY: layout.renderedLabelInk.midY,
                shortcutMidY: sc?.midY,
                keycapLeading: (kc != nil && sc != nil) ? (sc!.minX - kc!.minX) : nil,
                keycapTrailing: (kc != nil && sc != nil) ? (kc!.maxX - sc!.maxX) : nil,
                keycapTop: (kc != nil && sc != nil) ? (kc!.maxY - sc!.maxY) : nil,
                keycapBottom: (kc != nil && sc != nil) ? (sc!.minY - kc!.minY) : nil
            )
        }
    }

    private func makeBubblePath(pillRect: NSRect) -> NSBezierPath {
        let r = GotooTooltipController.pillCornerRadius
        let hw = GotooTooltipController.beakWidth / 2
        let bh = GotooTooltipController.beakHeight
        let x0 = pillRect.minX
        let x1 = pillRect.maxX
        let y0 = pillRect.minY
        let y1 = pillRect.maxY
        let minBx = x0 + r + hw
        let maxBx = max(minBx, x1 - r - hw)
        let bx = min(maxBx, max(minBx, beakCenterX))
        let minBy = y0 + r + hw
        let maxBy = max(minBy, y1 - r - hw)
        let by = min(maxBy, max(minBy, beakCenterY))

        let path = NSBezierPath()
        path.move(to: NSPoint(x: x0 + r, y: y0))

        if beakEdge == .bottom {
            path.line(to: NSPoint(x: bx - hw, y: y0))
            path.curve(
                to: NSPoint(x: bx, y: y0 - bh),
                controlPoint1: NSPoint(x: bx - hw * 0.45, y: y0),
                controlPoint2: NSPoint(x: bx - 1.6, y: y0 - bh)
            )
            path.curve(
                to: NSPoint(x: bx + hw, y: y0),
                controlPoint1: NSPoint(x: bx + 1.6, y: y0 - bh),
                controlPoint2: NSPoint(x: bx + hw * 0.45, y: y0)
            )
        }
        path.line(to: NSPoint(x: x1 - r, y: y0))
        path.appendArc(withCenter: NSPoint(x: x1 - r, y: y0 + r), radius: r, startAngle: 270, endAngle: 0)
        path.line(to: NSPoint(x: x1, y: y1 - r))
        path.appendArc(withCenter: NSPoint(x: x1 - r, y: y1 - r), radius: r, startAngle: 0, endAngle: 90)

        if beakEdge == .top {
            path.line(to: NSPoint(x: bx + hw, y: y1))
            path.curve(
                to: NSPoint(x: bx, y: y1 + bh),
                controlPoint1: NSPoint(x: bx + hw * 0.45, y: y1),
                controlPoint2: NSPoint(x: bx + 1.6, y: y1 + bh)
            )
            path.curve(
                to: NSPoint(x: bx - hw, y: y1),
                controlPoint1: NSPoint(x: bx - 1.6, y: y1 + bh),
                controlPoint2: NSPoint(x: bx - hw * 0.45, y: y1)
            )
        }
        path.line(to: NSPoint(x: x0 + r, y: y1))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y1 - r), radius: r, startAngle: 90, endAngle: 180)
        if beakEdge == .leading {
            path.line(to: NSPoint(x: x0, y: by + hw))
            path.curve(
                to: NSPoint(x: x0 - bh, y: by),
                controlPoint1: NSPoint(x: x0, y: by + hw * 0.45),
                controlPoint2: NSPoint(x: x0 - bh, y: by + 1.6)
            )
            path.curve(
                to: NSPoint(x: x0, y: by - hw),
                controlPoint1: NSPoint(x: x0 - bh, y: by - 1.6),
                controlPoint2: NSPoint(x: x0, y: by - hw * 0.45)
            )
        }
        path.line(to: NSPoint(x: x0, y: y0 + r))
        path.appendArc(withCenter: NSPoint(x: x0 + r, y: y0 + r), radius: r, startAngle: 180, endAngle: 270)
        path.close()
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !parsedLines.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        let palette = GotooTooltipController.resolvedPalette(for: theme)
        let padX = GotooTooltipController.shadowPadX
        let padBottom = GotooTooltipController.shadowPadBottom
        let pillX = padX + (beakEdge == .leading ? GotooTooltipController.beakHeight : 0)
        let pillY = padBottom + (beakEdge == .bottom ? GotooTooltipController.beakHeight : 0)
        let pillRect = NSRect(x: pillX, y: pillY, width: pillSize.width, height: pillSize.height)
        let path = makeBubblePath(pillRect: pillRect)

        // 使用 evenOdd 外部裁剪，确保投影仅绘制在气泡外侧，不污染内部半透明背景
        let outerClip = NSBezierPath(rect: bounds)
        outerClip.append(path)
        outerClip.windingRule = .evenOdd
        let shadowCasterColor = theme.surfaceRaised

        // 1. 环境柔和阴影
        NSGraphicsContext.saveGraphicsState()
        outerClip.addClip()
        let ambient = NSShadow()
        ambient.shadowColor = palette.shadowColor
        ambient.shadowBlurRadius = palette.shadowBlurRadius
        ambient.shadowOffset = NSSize(width: 0, height: -2.5)
        ambient.set()
        shadowCasterColor.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 2. 近距接触阴影
        NSGraphicsContext.saveGraphicsState()
        outerClip.addClip()
        let contact = NSShadow()
        contact.shadowColor = palette.contactShadowColor
        contact.shadowBlurRadius = 2
        contact.shadowOffset = NSSize(width: 0, height: -1)
        contact.set()
        shadowCasterColor.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 3. 主题自适应半透明填充 + 内侧高光细描边（一体覆盖气泡与箭头）
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        palette.fillColor.setFill()
        path.fill()
        palette.innerRimColor.setStroke()
        path.lineWidth = 1.0
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // 4. 外侧发丝边框
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()

        // 5. CoreText 字形墨迹中心光学居中排版（水平/垂直均以真实字形边界对齐）
        guard let cgCtx = NSGraphicsContext.current?.cgContext else { return }
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let layouts = computeAllLineLayouts(pillRect: pillRect, palette: palette, scale: scale)
        for layout in layouts {
            cgCtx.saveGState()
            cgCtx.textMatrix = .identity
            cgCtx.textPosition = layout.labelOrigin
            CTLineDraw(layout.labelLine, cgCtx)
            cgCtx.restoreGState()

            if let capRect = layout.keycapRect, let scLine = layout.shortcutLine {
                let capPath = NSBezierPath(roundedRect: capRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
                palette.keycapFillColor.setFill()
                capPath.fill()
                palette.keycapBorderColor.setStroke()
                capPath.lineWidth = 0.5
                capPath.stroke()

                cgCtx.saveGState()
                cgCtx.textMatrix = .identity
                cgCtx.textPosition = layout.shortcutOrigin
                CTLineDraw(scLine, cgCtx)
                cgCtx.restoreGState()
            }
        }
    }
}

/// 全视图统一的 Type-Ahead 键盘快速跳转匹配器。
@MainActor
public final class TypeAheadMatcher {
    private var buffer: String = ""
    private var lastTimestamp: Date = .distantPast
    private let resetInterval: TimeInterval

    public init(resetInterval: TimeInterval = 0.9) {
        self.resetInterval = resetInterval
    }

    public func reset() {
        buffer = ""
        lastTimestamp = .distantPast
    }

    public static func extractCharacter(from event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let disallowed = flags.subtracting([.shift, .capsLock])
        guard disallowed.isEmpty,
            let chars = event.charactersIgnoringModifiers,
            chars.count == 1,
            let ch = chars.first,
            ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-"
        else {
            return nil
        }
        return String(ch)
    }

    public func feed(event: NSEvent, entries: [FileEntry], currentIndex: Int?) -> Int? {
        guard let character = Self.extractCharacter(from: event) else {
            return nil
        }
        return feed(character: character, entries: entries, currentIndex: currentIndex)
    }

    public func feed(
        character: String,
        entries: [FileEntry],
        currentIndex: Int?,
        now: Date = Date()
    ) -> Int? {
        guard !entries.isEmpty, character.count == 1, let ch = character.first else { return nil }
        guard ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-" else { return nil }

        if now.timeIntervalSince(lastTimestamp) > resetInterval {
            buffer = ""
        }
        lastTimestamp = now

        let lowerChar = String(ch).lowercased()
        let isRepeatedSingle = buffer == lowerChar && buffer.count == 1

        if isRepeatedSingle {
            let start = currentIndex.map { ($0 + 1) % entries.count } ?? 0
            for offset in 0..<entries.count {
                let idx = (start + offset) % entries.count
                if entries[idx].name.lowercased().hasPrefix(lowerChar) {
                    return idx
                }
            }
        }

        buffer.append(lowerChar)
        let needle = buffer

        if let prefixIdx = entries.firstIndex(where: { $0.name.lowercased().hasPrefix(needle) }) {
            return prefixIdx
        }
        if let containsIdx = entries.firstIndex(where: { $0.name.localizedCaseInsensitiveContains(needle) }) {
            return containsIdx
        }
        return nil
    }
}

/// 浮层面板统一无障碍与焦点恢复基类（WCAG 2.4.3 / Technique G59）。
/// - 打开时记录宿主窗口及先前的 `firstResponder`（弱引用，避免循环引用）；
/// - 统一覆写 `cancelOperation(_:)` 使 `Esc` 在面板内任意子视图聚焦时都可可靠关闭；
/// - 非破坏性关闭时将焦点恢复至原宿主控件；若原控件已释放或隐藏，则回退至活动文件窗格；
/// - 当因点击外部应用失去焦点（`windowDidResignKey`）而关闭时，不抢占应用激活态。
@MainActor
open class AccessibleFloatingPanel: NSPanel {

    @MainActor
    public struct HostFocusSnapshot {
        public weak var hostWindow: NSWindow?
        public weak var firstResponder: NSResponder?

        public init(hostWindow: NSWindow?, firstResponder: NSResponder?) {
            self.hostWindow = hostWindow
            self.firstResponder = firstResponder
        }
    }

    /// 面板级 `Esc` / `cancelOperation(_:)` 回调；若未设置，则默认调用 `dismissRestoringFocus()`。
    public var onCancelOperation: (() -> Void)?

    /// 原 `firstResponder` 不可用（已释放、移出窗口或隐藏）时的安全回退焦点恢复回调（例如聚焦活动文件窗格）。
    public var onFallbackFocusRestore: ((NSWindow) -> Bool)?

    private weak var savedHostWindow: NSWindow?
    private weak var savedFirstResponder: NSResponder?

    public var savedHostWindowForTesting: NSWindow? { savedHostWindow }
    public var savedFirstResponderForTesting: NSResponder? { savedFirstResponder }

    open override var canBecomeKey: Bool { true }
    open override var canBecomeMain: Bool { false }

    open override func cancelOperation(_ sender: Any?) {
        if let onCancelOperation {
            onCancelOperation()
        } else {
            dismissRestoringFocus()
        }
    }

    open override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 && mods.isEmpty {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }

    /// 在面板成为 key window 之前记录宿主窗口及原 `firstResponder`。
    public func captureHostFocus(from hostWindow: NSWindow?) {
        let resolvedHost: NSWindow? = {
            if let hostWindow, hostWindow !== self {
                return hostWindow
            }
            if let keyWin = NSApp?.keyWindow, keyWin !== self {
                return keyWin
            }
            if let mainWin = NSApp?.mainWindow, mainWin !== self {
                return mainWin
            }
            return nil
        }()

        savedHostWindow = resolvedHost
        savedFirstResponder = Self.normalizedResponder(resolvedHost?.firstResponder, in: resolvedHost)
    }

    /// 清空已保存的宿主焦点引用（用于点击外部应用/外部窗口导致的被动关闭，避免回抢激活态）。
    public func clearSavedHostFocus() {
        savedHostWindow = nil
        savedFirstResponder = nil
    }

    /// 取出并清空当前保存的宿主焦点快照（用于命令执行前先隐藏面板、执行后再按需恢复焦点）。
    public func takeSavedHostFocusSnapshot() -> HostFocusSnapshot {
        let snapshot = HostFocusSnapshot(hostWindow: savedHostWindow, firstResponder: savedFirstResponder)
        clearSavedHostFocus()
        return snapshot
    }

    /// 关闭面板并将焦点恢复至先前保存的宿主控件（或回退至活动文件窗格）。
    public func dismissRestoringFocus() {
        let snapshot = takeSavedHostFocusSnapshot()
        orderOut(nil)
        restoreHostFocus(from: snapshot)
    }

    /// 根据给定快照恢复宿主窗口与 `firstResponder`。
    public func restoreHostFocus(from snapshot: HostFocusSnapshot) {
        guard let hostWindow = snapshot.hostWindow, hostWindow.isVisible else { return }

        if NSApp?.isActive == true, !hostWindow.isKeyWindow {
            hostWindow.makeKey()
        }

        if let prior = snapshot.firstResponder, canRestoreFocus(to: prior, in: hostWindow) {
            if hostWindow.makeFirstResponder(prior) {
                return
            }
        }

        if onFallbackFocusRestore?(hostWindow) == true {
            return
        }
    }

    /// 检测在面板关闭后执行的命令是否已将焦点迁移至新目标（新窗口、附着表单或新的 `firstResponder`）。
    public func didCommandMoveFocus(from snapshot: HostFocusSnapshot) -> Bool {
        guard let hostWindow = snapshot.hostWindow else { return true }
        if hostWindow.attachedSheet != nil {
            return true
        }
        if let keyWin = NSApp?.keyWindow, keyWin !== hostWindow, keyWin !== self {
            return true
        }
        let current = Self.normalizedResponder(hostWindow.firstResponder, in: hostWindow)
        if let current, current !== hostWindow, current !== snapshot.firstResponder {
            return true
        }
        return false
    }

    private func canRestoreFocus(to responder: NSResponder, in hostWindow: NSWindow) -> Bool {
        if responder === hostWindow {
            return true
        }
        if let view = responder as? NSView {
            guard view.window === hostWindow, !view.isHiddenOrHasHiddenAncestor else {
                return false
            }
            return true
        }
        return false
    }

    private static func normalizedResponder(_ responder: NSResponder?, in hostWindow: NSWindow?) -> NSResponder? {
        guard let responder else { return nil }
        if let textView = responder as? NSTextView,
            textView.isFieldEditor,
            let delegateView = textView.delegate as? NSView,
            delegateView.window === hostWindow
        {
            return delegateView
        }
        return responder
    }
}

// MARK: - 共享浮动弹出面板宿主、表面视图与定位计算

/// 浮动弹出面板基类：统一无边框 key-capable 面板行为与键盘事件钩子，复用 `AccessibleFloatingPanel` 的焦点恢复能力。
@MainActor
internal final class FloatingPopoverPanel: AccessibleFloatingPanel {
    /// 在 `sendEvent(_:)` 阶段拦截 `.keyDown` 事件（先于 field editor 分发），返回 `true` 表示已消费。
    var onSendKeyDownEvent: ((NSEvent) -> Bool)?
    /// 在 `keyDown(with:)` 阶段处理面板级按键事件，返回 `true` 表示已消费。
    var onKeyDownEvent: ((NSEvent) -> Bool)?
    /// 面板级 `moveDown(_:)` 回调，返回 `true` 表示已消费。
    var onMoveDown: (() -> Bool)?
    /// 面板级 `moveUp(_:)` 回调，返回 `true` 表示已消费。
    var onMoveUp: (() -> Bool)?
    /// 面板级 Command 快捷键回调（`performKeyEquivalent`），返回 `true` 表示已消费。
    var onCommandShortcut: ((String, NSEvent.ModifierFlags) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onSendKeyDownEvent?(event) == true {
            return
        }
        super.sendEvent(event)
    }

    override func moveDown(_ sender: Any?) {
        if onMoveDown?() != true {
            super.moveDown(sender)
        }
    }

    override func moveUp(_ sender: Any?) {
        if onMoveUp?() != true {
            super.moveUp(sender)
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDownEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if !chars.isEmpty && flags.contains(.command) {
            if onCommandShortcut?(chars, flags) == true {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 浮动弹出面板通用圆角卡片表面视图，可选启用指针悬停追踪。
@MainActor
internal final class FloatingPopoverSurfaceView: NSView {
    var onDidLayout: (() -> Void)?
    var onPointerHoverChanged: ((Bool) -> Void)? {
        didSet {
            let hadTracking = oldValue != nil
            let hasTracking = onPointerHoverChanged != nil
            if hadTracking != hasTracking {
                updateTrackingAreas()
            }
        }
    }

    private var isPointerInside = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusCard
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard onPointerHoverChanged != nil else { return }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        guard onPointerHoverChanged != nil else {
            super.mouseEntered(with: event)
            return
        }
        isPointerInside = true
        onPointerHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard onPointerHoverChanged != nil else {
            super.mouseExited(with: event)
            return
        }
        isPointerInside = false
        onPointerHoverChanged?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            onPointerHoverChanged?(false)
        }
    }

    override func layout() {
        super.layout()
        onDidLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let radius = DesignTokens.radiusCard

        let outerRect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: radius, yRadius: radius)
        theme.surfaceRaised.setFill()
        outerPath.fill()

        outerPath.lineWidth = DesignTokens.strokeHairline
        theme.sheetOuterStroke.setStroke()
        outerPath.stroke()

        if theme.isDark {
            let innerRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            innerPath.lineWidth = 1.0
            theme.sheetInnerStroke.setStroke()
            innerPath.stroke()
        }
    }
}

/// 浮动弹出面板纯几何定位与屏幕边界裁剪计算。
internal enum FloatingPopoverPlacement: Sendable {
    internal enum HorizontalAlignment: Sendable {
        case leading
        case trailing
    }

    /// 锚点下方弹出（支持左对齐/右对齐），底部越界时翻转至锚点上方并裁剪至可见屏幕内。
    static func frameBelowAnchor(
        anchorOnScreen: NSRect,
        size: NSSize,
        visibleFrame: NSRect?,
        alignment: HorizontalAlignment,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) -> NSRect {
        var x: CGFloat =
            switch alignment {
            case .leading:
                anchorOnScreen.minX
            case .trailing:
                anchorOnScreen.maxX - size.width
            }
        var y = anchorOnScreen.minY - gap - size.height

        if let visible = visibleFrame {
            x = max(visible.minX + screenMargin, min(x, visible.maxX - size.width - screenMargin))
            if y < visible.minY + screenMargin {
                y = min(visible.maxY - size.height - screenMargin, anchorOnScreen.maxY + gap)
            }
        }
        return NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    /// 锚点上方弹出（支持左对齐/右对齐），顶部越界时翻转至锚点下方并裁剪至可见屏幕内。
    static func frameAboveAnchor(
        anchorOnScreen: NSRect,
        size: NSSize,
        visibleFrame: NSRect?,
        alignment: HorizontalAlignment,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) -> NSRect {
        var x: CGFloat =
            switch alignment {
            case .leading:
                anchorOnScreen.minX
            case .trailing:
                anchorOnScreen.maxX - size.width
            }
        var y = anchorOnScreen.maxY + gap

        if let visible = visibleFrame {
            x = max(visible.minX + screenMargin, min(x, visible.maxX - size.width - screenMargin))
            if y + size.height > visible.maxY - screenMargin {
                y = max(visible.minY + screenMargin, anchorOnScreen.minY - gap - size.height)
            }
        }
        return NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    /// 锚点下方动态缩放时保留当前水平位置（裁剪至屏幕内）并按需翻转至锚点上方。
    static func resizedFrameBelowAnchor(
        currentFrame: NSRect,
        anchorOnScreen: NSRect,
        newSize: NSSize,
        visibleFrame: NSRect?,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) -> NSRect {
        var frame = currentFrame
        frame.size = newSize
        frame.origin.y = anchorOnScreen.minY - gap - newSize.height
        if let visible = visibleFrame {
            frame.origin.x = max(visible.minX + screenMargin, min(frame.origin.x, visible.maxX - newSize.width - screenMargin))
            if frame.origin.y < visible.minY + screenMargin {
                frame.origin.y = min(visible.maxY - newSize.height - screenMargin, anchorOnScreen.maxY + gap)
            }
        }
        return frame
    }

    /// 锚点侧边弹出（优先右侧，越界时回退左侧或裁剪至屏幕内），并按可见屏幕高度裁剪。
    static func frameBesideAnchor(
        anchorOnScreen: NSRect,
        width: CGFloat,
        preferredHeight: CGFloat,
        visibleFrame: NSRect,
        minHeight: CGFloat = 140,
        horizontalGap: CGFloat = 6,
        verticalOffset: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) -> NSRect {
        let maxAllowedH = max(minHeight, visibleFrame.height - screenMargin * 2)
        let height = min(preferredHeight, maxAllowedH)

        var x = anchorOnScreen.maxX + horizontalGap
        if x + width > visibleFrame.maxX - screenMargin {
            let leftCandidate = anchorOnScreen.minX - horizontalGap - width
            if leftCandidate >= visibleFrame.minX + screenMargin {
                x = leftCandidate
            } else {
                x = max(visibleFrame.minX + screenMargin, min(x, visibleFrame.maxX - width - screenMargin))
            }
        }

        let minY = visibleFrame.minY + screenMargin
        let maxY = max(minY, visibleFrame.maxY - height - screenMargin)
        let y = min(max(round(anchorOnScreen.minY + verticalOffset), ceil(minY)), floor(maxY))

        return NSRect(x: round(x), y: y, width: width, height: round(height))
    }

    /// 保持顶部边缘不动地调整面板高度，并确保底边不越过可见屏幕下边距。
    static func resizedFramePreservingTopEdge(
        currentFrame: NSRect,
        width: CGFloat,
        preferredHeight: CGFloat,
        visibleFrame: NSRect,
        minHeight: CGFloat = 120,
        screenMargin: CGFloat = 8
    ) -> NSRect {
        let currentTopY = currentFrame.maxY
        let maxHBelowTop = max(minHeight, currentTopY - (visibleFrame.minY + screenMargin))
        let targetH = round(min(preferredHeight, maxHBelowTop))
        let targetY = round(max(visibleFrame.minY + screenMargin, currentTopY - targetH))
        return NSRect(x: currentFrame.origin.x, y: targetY, width: width, height: targetH)
    }
}

/// 浮动弹出面板组合宿主：统一延迟创建 `FloatingPopoverPanel`、宿主焦点捕获与安全关闭、关闭防抖计时及本地事件监控。
@MainActor
internal final class FloatingPopoverPanelHost {
    enum DismissReason: Equatable, Sendable {
        /// 用户通过键盘（如 Esc / cancelOperation）主动关闭浮层，恢复宿主焦点。
        case userKeyboard
        /// 用户确认或提交选项（如 Return / 点击选项 / ⌘⌫）关闭浮层，恢复宿主焦点。
        case selectionCommitted
        /// 用户提交选项后宿主已将焦点迁移至新目标（如切换工作区或跳转节点），不回抢新焦点。
        case selectionMovedFocus
        /// 点击浮层外部、失去 key 状态（`windowDidResignKey`）或悬停离开导致的被动关闭，清空宿主焦点且不抢占应用激活态。
        case outsideClick
        /// 宿主窗口移动/缩放/关闭或其它浮层抢占导致的被动关闭，清空宿主焦点。
        case hostWindowEvent

        var shouldRestoreFocus: Bool {
            switch self {
            case .userKeyboard, .selectionCommitted:
                return true
            case .selectionMovedFocus, .outsideClick, .hostWindowEvent:
                return false
            }
        }
    }

    private(set) var panel: FloatingPopoverPanel?
    private(set) weak var observedParentWindow: NSWindow?
    private(set) var lastDismissUptime: TimeInterval = 0

    nonisolated(unsafe) private var parentWindowObservers: [any NSObjectProtocol] = []
    nonisolated(unsafe) private var localEventMonitor: Any?

    var isShown: Bool {
        panel?.isVisible == true
    }

    var panelFrame: NSRect {
        panel?.frame ?? .zero
    }

    deinit {
        for obs in parentWindowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    func recentlyDismissed(
        within interval: TimeInterval = 0.22,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        now - lastDismissUptime < interval
    }

    func recordDismissal(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastDismissUptime = uptime
    }

    func ensurePanel(
        initialSize: NSSize,
        contentView: NSView,
        delegate: any NSWindowDelegate,
        configure: (@MainActor (FloatingPopoverPanel) -> Void)? = nil
    ) -> FloatingPopoverPanel {
        if let panel { return panel }
        let p = FloatingPopoverPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = delegate
        p.contentView = contentView
        configure?(p)
        panel = p
        return p
    }

    func applyTheme(
        _ theme: ResolvedTheme = AppState.shared.resolvedTheme,
        surfaceView: NSView? = nil
    ) {
        panel?.appearance = theme.appearance
        (surfaceView as? FloatingPopoverSurfaceView)?.needsDisplay = true
    }

    private func screenAnchorGeometry(
        for anchor: NSView,
        referenceFrameInWindow: NSRect = .zero
    ) -> (anchorOnScreen: NSRect, visibleFrame: NSRect?)? {
        guard let hostWin = anchor.window else { return nil }
        let rectInWindow =
            referenceFrameInWindow.isEmpty
            ? anchor.convert(anchor.bounds, to: nil)
            : referenceFrameInWindow
        let anchorOnScreen = hostWin.convertToScreen(rectInWindow)
        let visibleFrame = (hostWin.screen ?? NSScreen.main)?.visibleFrame
        return (anchorOnScreen, visibleFrame)
    }

    func positionBelowAnchor(
        _ anchor: NSView,
        size: NSSize,
        alignment: FloatingPopoverPlacement.HorizontalAlignment,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) {
        guard let panel else { return }
        guard let geometry = screenAnchorGeometry(for: anchor) else {
            panel.setContentSize(size)
            panel.center()
            return
        }
        let frame = FloatingPopoverPlacement.frameBelowAnchor(
            anchorOnScreen: geometry.anchorOnScreen,
            size: size,
            visibleFrame: geometry.visibleFrame,
            alignment: alignment,
            gap: gap,
            screenMargin: screenMargin
        )
        panel.setFrame(frame, display: true)
    }

    func positionAboveAnchor(
        _ anchor: NSView,
        size: NSSize,
        alignment: FloatingPopoverPlacement.HorizontalAlignment,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) {
        guard let panel else { return }
        guard let geometry = screenAnchorGeometry(for: anchor) else {
            panel.setContentSize(size)
            panel.center()
            return
        }
        let frame = FloatingPopoverPlacement.frameAboveAnchor(
            anchorOnScreen: geometry.anchorOnScreen,
            size: size,
            visibleFrame: geometry.visibleFrame,
            alignment: alignment,
            gap: gap,
            screenMargin: screenMargin
        )
        panel.setFrame(frame, display: true)
    }

    func resizeBelowAnchor(
        _ anchor: NSView?,
        newSize: NSSize,
        gap: CGFloat = 4,
        screenMargin: CGFloat = 8
    ) {
        guard let panel else { return }
        guard let anchor, let geometry = screenAnchorGeometry(for: anchor) else {
            panel.setContentSize(newSize)
            return
        }
        let frame = FloatingPopoverPlacement.resizedFrameBelowAnchor(
            currentFrame: panel.frame,
            anchorOnScreen: geometry.anchorOnScreen,
            newSize: newSize,
            visibleFrame: geometry.visibleFrame,
            gap: gap,
            screenMargin: screenMargin
        )
        panel.setFrame(frame, display: true)
    }

    func positionBesideAnchor(
        _ anchor: NSView,
        referenceFrameInWindow: NSRect = .zero,
        width: CGFloat,
        preferredHeight: CGFloat,
        fallbackVisibleFrame: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
    ) {
        guard let panel, let geometry = screenAnchorGeometry(for: anchor, referenceFrameInWindow: referenceFrameInWindow) else {
            return
        }
        let frame = FloatingPopoverPlacement.frameBesideAnchor(
            anchorOnScreen: geometry.anchorOnScreen,
            width: width,
            preferredHeight: preferredHeight,
            visibleFrame: geometry.visibleFrame ?? fallbackVisibleFrame
        )
        panel.setFrame(frame, display: true)
    }

    func present(
        from hostWindow: NSWindow?,
        stealFocus: Bool = true,
        initialFirstResponder: NSResponder? = nil
    ) {
        guard let panel else { return }
        if stealFocus {
            panel.captureHostFocus(from: hostWindow)
            panel.makeKeyAndOrderFront(nil)
            if let initialFirstResponder {
                panel.makeFirstResponder(initialFirstResponder)
            }
        } else {
            panel.clearSavedHostFocus()
            panel.orderFront(nil)
        }
    }

    @discardableResult
    func dismiss(
        reason: DismissReason,
        recordDismissal: Bool = false,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        removeParentWindowObservers()
        removeLocalEventMonitor()
        guard let panel else { return false }
        let wasVisible = panel.isVisible
        if wasVisible {
            if recordDismissal {
                lastDismissUptime = uptime
            }
            if reason.shouldRestoreFocus {
                panel.dismissRestoringFocus()
            } else {
                panel.clearSavedHostFocus()
                panel.orderOut(nil)
            }
        } else {
            panel.clearSavedHostFocus()
        }
        return wasVisible
    }

    func attachParentWindowObservers(
        to hostWindow: NSWindow,
        onEvent: @escaping @MainActor @Sendable () -> Void
    ) {
        removeParentWindowObservers()
        observedParentWindow = hostWindow
        let nc = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            let token = nc.addObserver(forName: name, object: hostWindow, queue: .main) { _ in
                MainActor.assumeIsolated {
                    onEvent()
                }
            }
            parentWindowObservers.append(token)
        }
    }

    func removeParentWindowObservers() {
        for obs in parentWindowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        parentWindowObservers.removeAll()
        observedParentWindow = nil
    }

    func installLocalEventMonitorIfNeeded(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handler(event)
        }
    }

    func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }
}

/// Shared themed slider cell supporting themed/accent-filled tracks, themed/system knobs, and optional keyboard focus rings.
@MainActor
internal final class GotooThemedSliderCell: NSSliderCell {
    internal enum TrackStyle: Equatable, Sendable {
        case themed
        case accentFill
    }

    internal enum KnobStyle: Equatable, Sendable {
        case themed
        case system
    }

    internal let trackStyle: TrackStyle
    internal let knobStyle: KnobStyle
    internal let drawsCustomFocusRing: Bool

    internal init(
        trackStyle: TrackStyle = .themed,
        knobStyle: KnobStyle = .themed,
        drawsCustomFocusRing: Bool = false
    ) {
        self.trackStyle = trackStyle
        self.knobStyle = knobStyle
        self.drawsCustomFocusRing = drawsCustomFocusRing
        super.init()
    }

    required init(coder: NSCoder) {
        self.trackStyle = .themed
        self.knobStyle = .themed
        self.drawsCustomFocusRing = false
        super.init(coder: coder)
    }

    internal var shouldDrawFocusRing: Bool {
        guard drawsCustomFocusRing,
            isEnabled,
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
        if drawsCustomFocusRing {
            controlView.needsDisplay = true
        }
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let theme = AppState.shared.resolvedTheme
        let barHeight: CGFloat = 4
        let denom = max(1e-6, maxValue - minValue)
        let fraction = max(0, min(1, CGFloat((doubleValue - minValue) / denom)))

        switch trackStyle {
        case .themed:
            let barRect = NSRect(x: rect.minX, y: rect.midY - barHeight / 2, width: rect.width, height: barHeight)
            let trackRadius = barRect.height / 2
            let trackPath = NSBezierPath(roundedRect: barRect, xRadius: trackRadius, yRadius: trackRadius)
            let trackColor = isEnabled ? theme.sliderTrack : theme.sliderTrackDisabled
            trackColor.setFill()
            trackPath.fill()

            if fraction > 0.01 {
                let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: max(4, barRect.width * fraction), height: barHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackRadius, yRadius: trackRadius)
                let fillColor = isEnabled ? theme.accent : theme.inkTertiary.withAlphaComponent(0.35)
                fillColor.setFill()
                fillPath.fill()
            }

        case .accentFill:
            let barRect = NSRect(x: rect.minX, y: floor(rect.midY - barHeight * 0.5), width: rect.width, height: barHeight)
            let trackRadius = barRect.height / 2
            let trackPath = NSBezierPath(roundedRect: barRect, xRadius: trackRadius, yRadius: trackRadius)
            theme.controlPressed.setFill()
            trackPath.fill()

            let fillW = barRect.width * fraction
            if fillW > 1 {
                let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackRadius, yRadius: trackRadius)
                (isEnabled ? theme.accent : theme.inkTertiary).setFill()
                fillPath.fill()
            }
        }
    }

    override func drawKnob(_ knobRect: NSRect) {
        switch knobStyle {
        case .system:
            super.drawKnob(knobRect)

        case .themed:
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
            let fillColor = isEnabled ? theme.sliderKnobFill : theme.sliderKnobFillDisabled
            fillColor.setFill()
            path.fill()
            theme.sliderKnobStroke.setStroke()
            path.lineWidth = strokeW
            path.stroke()
        }
    }
}
