import AppKit

/// 主窗口右侧栏容器：顶部提供「检查器 / 终端」模式分段切换，下方无缝复用 PreviewPanelView 与 EmbeddedTerminalPanelView。
@MainActor
public final class RightPanelContainerView: NSView {

    public let previewPanel: PreviewPanelView
    public let terminalPanel: EmbeddedTerminalPanelView

    public var onModeChanged: ((RightPanelMode) -> Void)?
    public private(set) var mode: RightPanelMode = .preview

    private let headerBar = NSView(frame: .zero)
    private let modeSegmented = GotooSegmentedPill(frame: .zero)

    public init(previewPanel: PreviewPanelView, terminalPanel: EmbeddedTerminalPanelView, frame: NSRect = .zero) {
        self.previewPanel = previewPanel
        self.terminalPanel = terminalPanel
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        modeSegmented.configure(items: [
            GotooSegmentedPill.Item(title: RightPanelMode.preview.rawValue, symbol: "doc.text.magnifyingglass", tooltip: "预览与文件属性检查器 (⇧⌘P)"),
            GotooSegmentedPill.Item(title: RightPanelMode.terminal.rawValue, symbol: "terminal", tooltip: "当前目录内置终端 (⌃`)"),
        ])
        modeSegmented.translatesAutoresizingMaskIntoConstraints = false
        modeSegmented.onSelect = { [weak self] idx in
            guard let self, let selected = RightPanelMode.allCases[safe: idx] else { return }
            self.setMode(selected, notify: true)
        }
        headerBar.addSubview(modeSegmented)

        previewPanel.translatesAutoresizingMaskIntoConstraints = false
        terminalPanel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerBar)
        addSubview(previewPanel)
        addSubview(terminalPanel)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            headerBar.heightAnchor.constraint(equalToConstant: 28),

            modeSegmented.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor),
            modeSegmented.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            modeSegmented.widthAnchor.constraint(lessThanOrEqualTo: headerBar.widthAnchor),
            modeSegmented.heightAnchor.constraint(equalToConstant: 26),

            previewPanel.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 4),
            previewPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            terminalPanel.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 4),
            terminalPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalPanel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        setMode(.preview, notify: false)
        applyTheme()
    }

    public func setMode(_ newMode: RightPanelMode, notify: Bool = false) {
        mode = newMode
        modeSegmented.selectedIndex = RightPanelMode.allCases.firstIndex(of: newMode) ?? 0
        previewPanel.isHidden = (newMode != .preview)
        terminalPanel.isHidden = (newMode != .terminal)
        if notify {
            onModeChanged?(newMode)
        }
    }

    public func applyTheme() {
        layer?.backgroundColor = NSColor.clear.cgColor
        modeSegmented.applyTheme()
        previewPanel.applyTheme()
        terminalPanel.applyTheme()
    }
}
