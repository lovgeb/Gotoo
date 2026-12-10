import AppKit

/// 主窗口右侧栏容器：由右上角工具栏按钮与快捷键控制模式切换，直接全尺寸承载 PreviewPanelView 与 EmbeddedTerminalPanelView。
@MainActor
public final class RightPanelContainerView: NSView {

    public let previewPanel: PreviewPanelView
    public let terminalPanel: EmbeddedTerminalPanelView

    public var onModeChanged: ((RightPanelMode) -> Void)?
    public private(set) var mode: RightPanelMode = .preview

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

        previewPanel.translatesAutoresizingMaskIntoConstraints = false
        terminalPanel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(previewPanel)
        addSubview(terminalPanel)

        NSLayoutConstraint.activate([
            previewPanel.topAnchor.constraint(equalTo: topAnchor),
            previewPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            terminalPanel.topAnchor.constraint(equalTo: topAnchor),
            terminalPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalPanel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        setMode(.preview, notify: false)
        applyTheme()
    }

    public func setMode(_ newMode: RightPanelMode, notify: Bool = false) {
        mode = newMode
        previewPanel.isHidden = (newMode != .preview)
        terminalPanel.isHidden = (newMode != .terminal)
        if notify {
            onModeChanged?(newMode)
        }
    }

    public func applyTheme() {
        layer?.backgroundColor = NSColor.clear.cgColor
        previewPanel.applyTheme()
        terminalPanel.applyTheme()
    }
}
