import AppKit

/// 主窗口右侧栏容器：
/// - 由顶部工具栏按钮唯一切换检查器 / 终端 / 右栏插件，严禁在右侧栏内部再叠加任何分段选择器或标签栏；
/// - 始终以 100% 尺寸承载检查器、内置终端或按 `(pluginID, revision)` 缓存的 `PluginWebViewHost`；
/// - 插件总开关关闭或当前插件停用/卸载时，自动销毁对应 `PluginWebViewHost` 并优雅回退至下一个可用右栏插件或 `.preview`。
@MainActor
public final class RightPanelContainerView: NSView, TextScaleResponsive {

    private struct CachedPluginHost {
        let revision: Int
        let host: PluginWebViewHost
    }

    public let previewPanel: PreviewPanelView
    public let terminalPanel: EmbeddedTerminalPanelView

    public weak var pluginHostContext: (any PluginHostContext)?
    public var onModeChanged: ((RightPanelMode) -> Void)?
    public var onActivePluginChanged: ((String?) -> Void)?

    public private(set) var mode: RightPanelMode = .preview
    public private(set) var pluginTabs: [LoadedPlugin] = []
    public private(set) var activePluginID: String?

    private let contentContainer = NSView(frame: .zero)

    private var cachedPluginHosts: [String: CachedPluginHost] = [:]
    private var currentPluginSettings: PluginSystemSettings = AppState.shared.settings.pluginSystem
    private var isContainerVisible: Bool = true

    internal var cachedPluginHostCountForTesting: Int { cachedPluginHosts.count }

    public var activePluginWebViewHost: PluginWebViewHost? {
        guard mode == .plugin, let activePluginID else { return nil }
        return cachedPluginHosts[activePluginID]?.host
    }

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

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.clipsToBounds = false

        previewPanel.translatesAutoresizingMaskIntoConstraints = false
        terminalPanel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(contentContainer)
        contentContainer.addSubview(previewPanel)
        contentContainer.addSubview(terminalPanel)

        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(equalTo: topAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            previewPanel.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            previewPanel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            previewPanel.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            previewPanel.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            terminalPanel.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            terminalPanel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            terminalPanel.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            terminalPanel.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])

        setMode(.preview, notify: false)
        applyTheme()
    }

    /// 同步已启用的右栏插件列表与运行时配置：销毁已停用/卸载或旧 revision 宿主，必要时优雅回退。
    public func syncPlugins(
        _ enabledPlugins: [LoadedPlugin],
        pluginSystemSettings: PluginSystemSettings,
        preferredPluginID: String? = nil,
        notifyOnFallback: Bool = true
    ) {
        currentPluginSettings = pluginSystemSettings
        pluginTabs = enabledPlugins

        let enabledByID = Dictionary(uniqueKeysWithValues: enabledPlugins.map { ($0.id, $0) })

        for (id, cached) in cachedPluginHosts {
            guard let latest = enabledByID[id] else {
                teardownAndRemoveCachedHost(for: id)
                continue
            }
            if latest.revision != cached.revision {
                teardownAndRemoveCachedHost(for: id)
            } else {
                cached.host.applyPluginSystemSettings(pluginSystemSettings)
            }
        }

        let previousMode = mode
        let previousPluginID = activePluginID

        if let currentID = activePluginID, enabledByID[currentID] != nil {
            // Keep current active plugin
        } else if let preferredPluginID, enabledByID[preferredPluginID] != nil {
            activePluginID = preferredPluginID
        } else {
            activePluginID = enabledPlugins.first?.id
        }

        if mode == .plugin, activePluginID == nil {
            mode = .preview
        }

        updatePresentation()

        if notifyOnFallback {
            if activePluginID != previousPluginID {
                onActivePluginChanged?(activePluginID)
            }
            if mode != previousMode {
                onModeChanged?(mode)
            }
        }
    }

    /// 切换并展示指定右栏插件；若该插件未启用则返回 `false`。
    @discardableResult
    public func showPlugin(id: String, notify: Bool = false) -> Bool {
        guard pluginTabs.contains(where: { $0.id == id }) else {
            return false
        }
        let modeChanged = (mode != .plugin)
        let pluginChanged = (activePluginID != id)
        activePluginID = id
        mode = .plugin
        updatePresentation()
        if notify {
            if pluginChanged {
                onActivePluginChanged?(id)
            }
            if modeChanged {
                onModeChanged?(.plugin)
            }
        }
        return true
    }

    public func setMode(_ newMode: RightPanelMode, notify: Bool = false) {
        var resolvedMode = newMode
        var pluginChanged = false

        if resolvedMode == .plugin {
            if let currentID = activePluginID, pluginTabs.contains(where: { $0.id == currentID }) {
                // Use existing activePluginID
            } else if let first = pluginTabs.first {
                activePluginID = first.id
                pluginChanged = true
            } else {
                resolvedMode = .preview
            }
        }

        mode = resolvedMode
        updatePresentation()

        if notify {
            if pluginChanged {
                onActivePluginChanged?(activePluginID)
            }
            onModeChanged?(resolvedMode)
        }
    }

    public func setContainerVisible(_ visible: Bool) {
        isContainerVisible = visible
        syncPluginHostVisibility()
    }

    /// 确保懒创建目标插件宿主并受控推送单个关联文件内容。
    @discardableResult
    public func openFileInPlugin(at fileURL: URL, pluginID: String) -> Bool {
        guard let plugin = pluginTabs.first(where: { $0.id == pluginID }) else {
            return false
        }
        guard let entry = PluginBridgeHandler.makeOpenedFileEntry(for: fileURL) else {
            return false
        }
        let host = ensureHost(for: plugin)
        return host.deliverOpenedFileEntry(entry)
    }

    public func reloadActivePluginIfNeeded() {
        activePluginWebViewHost?.reload()
    }

    public func notifyWorkspaceSelectionChanged(activeDirectory: URL?, selectedEntries: [FileEntry]) {
        for cached in cachedPluginHosts.values {
            cached.host.notifyWorkspaceSelectionChanged(activeDirectory: activeDirectory, selectedEntries: selectedEntries)
        }
    }

    public func refreshShortcutTooltips() {}

    public func applyTheme() {
        layer?.backgroundColor = NSColor.clear.cgColor
        previewPanel.applyTheme()
        terminalPanel.applyTheme()
        applyTextScale()
        let theme = AppState.shared.resolvedTheme
        let settings = AppState.shared.settings
        for cached in cachedPluginHosts.values {
            cached.host.applyTheme(theme, settings: settings)
        }
    }

    public func applyLocale(_ locale: String) {
        for cached in cachedPluginHosts.values {
            cached.host.applyLocale(locale)
        }
    }

    public func applyTextScale() {
        needsLayout = true
    }

    // MARK: - 内部视图与宿主管理

    private func updatePresentation() {
        previewPanel.isHidden = (mode != .preview)
        terminalPanel.isHidden = (mode != .terminal)

        var activeHost: PluginWebViewHost?
        if mode == .plugin,
            let targetID = activePluginID,
            let plugin = pluginTabs.first(where: { $0.id == targetID })
        {
            activeHost = ensureHost(for: plugin)
        }

        for (id, cached) in cachedPluginHosts {
            let isActive = (mode == .plugin && id == activePluginID && cached.host === activeHost)
            cached.host.isHidden = !isActive
        }

        syncPluginHostVisibility()
        needsLayout = true
    }

    private func syncPluginHostVisibility() {
        for (id, cached) in cachedPluginHosts {
            let visible = isContainerVisible && !isHidden && mode == .plugin && id == activePluginID
            cached.host.setPanelVisible(visible)
        }
    }

    private func ensureHost(for plugin: LoadedPlugin) -> PluginWebViewHost {
        if let existing = cachedPluginHosts[plugin.id], existing.revision == plugin.revision {
            existing.host.bridgeHandler.hostContext = pluginHostContext
            existing.host.applyPluginSystemSettings(currentPluginSettings)
            return existing.host
        }
        teardownAndRemoveCachedHost(for: plugin.id)

        let host = PluginWebViewHost(
            plugin: plugin,
            hostContext: pluginHostContext,
            theme: AppState.shared.resolvedTheme,
            settings: AppState.shared.settings,
            frame: .zero
        )
        host.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            host.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        cachedPluginHosts[plugin.id] = CachedPluginHost(revision: plugin.revision, host: host)
        return host
    }

    private func teardownAndRemoveCachedHost(for pluginID: String) {
        guard let removed = cachedPluginHosts.removeValue(forKey: pluginID) else { return }
        removed.host.teardown()
        removed.host.removeFromSuperview()
    }
}
