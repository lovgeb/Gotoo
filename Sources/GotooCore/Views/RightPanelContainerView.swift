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
    public var onPluginDirtyStateChanged: ((String, PluginDirtyState) -> Void)?

    public private(set) var mode: RightPanelMode = .preview
    public private(set) var pluginTabs: [LoadedPlugin] = []
    public private(set) var activePluginID: String?

    private let contentContainer = NSView(frame: .zero)

    private var cachedPluginHosts: [String: CachedPluginHost] = [:]
    private var currentPluginSettings: PluginSystemSettings = AppState.shared.settings.pluginSystem
    private var isContainerVisible: Bool = true
    private var isConfirmingDirtyPluginAction: Bool = false
    private var pendingDirtyPluginGuardTask: Task<Void, Never>?

    internal var cachedPluginHostCountForTesting: Int { cachedPluginHosts.count }
    internal var pendingDirtyPluginGuardTaskForTesting: Task<Void, Never>? { pendingDirtyPluginGuardTask }

    internal func cachedPluginHostForTesting(id: String) -> PluginWebViewHost? {
        cachedPluginHosts[id]?.host
    }

    public override var isHidden: Bool {
        didSet {
            if oldValue != isHidden {
                syncPluginHostVisibility()
            }
        }
    }

    public var activePluginWebViewHost: PluginWebViewHost? {
        guard mode == .plugin, let activePluginID else { return nil }
        return cachedPluginHosts[activePluginID]?.host
    }

    public var dirtyPluginHosts: [PluginWebViewHost] {
        cachedPluginHosts.values
            .map(\.host)
            .filter(\.hasUnsavedBoundFileEdits)
    }

    public var hasDirtyPluginHosts: Bool { !dirtyPluginHosts.isEmpty }

    public func dirtyPluginHost(for pluginID: String) -> PluginWebViewHost? {
        guard let cached = cachedPluginHosts[pluginID], cached.host.hasUnsavedBoundFileEdits else {
            return nil
        }
        return cached.host
    }

    /// 在卸载指定插件前检查所有打开的右侧栏容器中该插件的未保存绑定文件更改。
    /// 返回 `true` 表示无未保存更改，或用户已保存/放弃更改可继续卸载；返回 `false` 表示用户取消或保存失败。
    public static func resolveDirtyPluginHostsBeforeUninstall(
        for pluginID: String,
        pluginName: String,
        containers: [RightPanelContainerView],
        in hostWindow: NSWindow?
    ) async -> Bool {
        let dirtyHosts = containers.compactMap { $0.dirtyPluginHost(for: pluginID) }
        guard !dirtyHosts.isEmpty else { return true }

        for host in dirtyHosts {
            await host.flushDirtyDrafts(timeoutSeconds: 1.0)
        }

        let remainingDirtyHosts = dirtyHosts.filter(\.hasUnsavedBoundFileEdits)
        guard !remainingDirtyHosts.isEmpty else { return true }

        let summary = Self.formatDirtyFileSummary(for: remainingDirtyHosts)
        let choice = await WindowSheetCoordinator.chooseSaveDiscardCancel(
            in: hostWindow,
            title: String(
                format: GotooL10n.text(
                    "plugin.dirtyGuard.uninstall.title",
                    defaultValue: "Save unsaved changes in \"%@\" before uninstalling?"
                ),
                pluginName
            ),
            message: String(
                format: GotooL10n.text(
                    "plugin.dirtyGuard.uninstall.message",
                    defaultValue:
                        "The following files have unsaved changes: %@. Save or discard these changes before uninstalling the plugin."
                ),
                summary
            )
        )

        switch choice {
        case .cancel:
            return false
        case .discard:
            for host in remainingDirtyHosts {
                await host.discardDirtyBoundFiles()
            }
            return true
        case .save:
            for host in remainingDirtyHosts {
                let result = await host.saveDirtyBoundFiles()
                switch result {
                case .saved:
                    continue
                case .conflict:
                    let message = GotooL10n.text(
                        "plugin.dirtyGuard.status.conflict",
                        defaultValue: "Save aborted due to an external file conflict. Resolve the conflict in the calculator."
                    )
                    AppState.shared.setStatus(message, severity: .error)
                    WindowSheetCoordinator.inform(
                        in: hostWindow,
                        title: GotooL10n.text(
                            "prefs.plugins.error.saveBeforeUninstallTitle",
                            defaultValue: "Could Not Save Unsaved Plugin Changes"
                        ),
                        message: message,
                        okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                        style: .warning
                    )
                    return false
                case .timedOut:
                    let message = GotooL10n.text(
                        "plugin.dirtyGuard.uninstall.timedOut",
                        defaultValue: "Plugin save timed out; uninstall cancelled to protect unsaved changes"
                    )
                    AppState.shared.setStatus(message, severity: .error)
                    WindowSheetCoordinator.inform(
                        in: hostWindow,
                        title: GotooL10n.text(
                            "prefs.plugins.error.saveBeforeUninstallTitle",
                            defaultValue: "Could Not Save Unsaved Plugin Changes"
                        ),
                        message: message,
                        okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                        style: .warning
                    )
                    return false
                case .failed(let errorMessage):
                    let message = String(
                        format: GotooL10n.text("plugin.dirtyGuard.status.failed", defaultValue: "Save failed: %@"),
                        errorMessage
                    )
                    AppState.shared.setStatus(message, severity: .error)
                    WindowSheetCoordinator.inform(
                        in: hostWindow,
                        title: GotooL10n.text(
                            "prefs.plugins.error.saveBeforeUninstallTitle",
                            defaultValue: "Could Not Save Unsaved Plugin Changes"
                        ),
                        message: message,
                        okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                        style: .warning
                    )
                    return false
                }
            }
            return true
        }
    }

    public var dirtyPluginFileNames: [String] {
        var names: [String] = []
        var seen = Set<String>()
        for host in dirtyPluginHosts {
            let candidates =
                !host.dirtyState.dirtyFiles.isEmpty
                ? host.dirtyState.dirtyFiles
                : [host.dirtyState.activeFileName ?? host.plugin.manifest.name]
            for candidate in candidates where !candidate.isEmpty {
                let displayName = candidate.contains("/") ? URL(fileURLWithPath: candidate).lastPathComponent : candidate
                if !displayName.isEmpty && seen.insert(displayName).inserted {
                    names.append(displayName)
                }
            }
        }
        return names
    }

    public func teardownAllPluginHosts() {
        pendingDirtyPluginGuardTask?.cancel()
        pendingDirtyPluginGuardTask = nil
        isConfirmingDirtyPluginAction = false
        let ids = Array(cachedPluginHosts.keys)
        for id in ids {
            teardownAndRemoveCachedHost(for: id)
        }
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

    /// 同步已启用的右栏插件列表与运行时配置：销毁已停用/卸载或旧 revision 宿主，必要时优雅回退；存在未保存更改时弹出原生保存/放弃/取消确认。
    public func syncPlugins(
        _ enabledPlugins: [LoadedPlugin],
        pluginSystemSettings: PluginSystemSettings,
        preferredPluginID: String? = nil,
        notifyOnFallback: Bool = true,
        forceTeardownDirty: Bool = false
    ) {
        currentPluginSettings = pluginSystemSettings

        let enabledByID = Dictionary(uniqueKeysWithValues: enabledPlugins.map { ($0.id, $0) })
        var dirtyHostsToGuard: [(id: String, host: PluginWebViewHost)] = []

        for (id, cached) in cachedPluginHosts {
            let needsTeardown: Bool
            if let latest = enabledByID[id] {
                needsTeardown = (latest.revision != cached.revision)
            } else {
                needsTeardown = true
            }

            if needsTeardown {
                if !forceTeardownDirty && cached.host.hasUnsavedBoundFileEdits {
                    dirtyHostsToGuard.append((id: id, host: cached.host))
                } else {
                    teardownAndRemoveCachedHost(for: id)
                }
            } else {
                cached.host.applyPluginSystemSettings(pluginSystemSettings)
            }
        }

        if !dirtyHostsToGuard.isEmpty {
            guard !isConfirmingDirtyPluginAction else { return }
            isConfirmingDirtyPluginAction = true
            let hosts = dirtyHostsToGuard.map(\.host)
            let summary = Self.formatDirtyFileSummary(for: hosts)
            pendingDirtyPluginGuardTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.isConfirmingDirtyPluginAction = false
                    self.pendingDirtyPluginGuardTask = nil
                }
                let choice = await WindowSheetCoordinator.chooseSaveDiscardCancel(
                    in: self.window,
                    title: GotooL10n.text(
                        "plugin.dirtyGuard.sync.title",
                        defaultValue: "Save unsaved plugin changes before continuing?"
                    ),
                    message: String(
                        format: GotooL10n.text(
                            "plugin.dirtyGuard.sync.message",
                            defaultValue:
                                "The following files have unsaved changes: %@. Choose whether to save or discard changes before reloading or disabling the plugin."
                        ),
                        summary
                    )
                )
                guard !Task.isCancelled else { return }
                switch choice {
                case .save:
                    let saveOK = await self.saveDirtyHosts(hosts)
                    if saveOK {
                        self.syncPlugins(
                            enabledPlugins,
                            pluginSystemSettings: pluginSystemSettings,
                            preferredPluginID: preferredPluginID,
                            notifyOnFallback: notifyOnFallback,
                            forceTeardownDirty: true
                        )
                    }
                case .discard:
                    for host in hosts {
                        await host.discardDirtyBoundFiles()
                    }
                    self.syncPlugins(
                        enabledPlugins,
                        pluginSystemSettings: pluginSystemSettings,
                        preferredPluginID: preferredPluginID,
                        notifyOnFallback: notifyOnFallback,
                        forceTeardownDirty: true
                    )
                case .cancel:
                    break
                }
            }
            return
        }

        pluginTabs = enabledPlugins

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

    /// 确保懒创建目标插件宿主并受控推送单个关联文件内容（保留供单元测试直接调用）。
    @discardableResult
    public func openFileInPlugin(at fileURL: URL, pluginID: String) -> Bool {
        guard let plugin = pluginTabs.first(where: { $0.id == pluginID }),
            currentPluginSettings.isPermissionEffective(.workspaceReadMetadata, for: plugin)
        else {
            return false
        }
        guard let entry = PluginBridgeHandler.makeOpenedFileEntry(for: fileURL) else {
            return false
        }
        let host = ensureHost(for: plugin)
        return host.deliverOpenedFileEntry(entry)
    }

    /// 异步在后台线程读取受控关联文件内容并推送至目标插件宿主，避免阻塞主线程。
    @discardableResult
    internal func openFileInPluginAsync(
        at fileURL: URL,
        pluginID: String,
        loader: (@Sendable (URL) async -> PluginBridgeHandler.OpenedFileEntry?)? = nil
    ) async -> Bool {
        guard let initialPlugin = pluginTabs.first(where: { $0.id == pluginID }),
            currentPluginSettings.isPermissionEffective(.workspaceReadMetadata, for: initialPlugin)
        else {
            return false
        }
        let entry: PluginBridgeHandler.OpenedFileEntry?
        if let loader {
            entry = await loader(fileURL)
        } else {
            entry = await PluginBridgeHandler.makeOpenedFileEntryAsync(for: fileURL)
        }
        guard !Task.isCancelled, let entry else {
            return false
        }
        guard let plugin = pluginTabs.first(where: { $0.id == pluginID }),
            currentPluginSettings.isPermissionEffective(.workspaceReadMetadata, for: plugin)
        else {
            return false
        }
        let host = ensureHost(for: plugin)
        return host.deliverOpenedFileEntry(entry)
    }

    public func reloadActivePluginIfNeeded() {
        guard let host = activePluginWebViewHost else { return }
        guard host.hasUnsavedBoundFileEdits else {
            host.reload()
            return
        }
        guard !isConfirmingDirtyPluginAction else { return }
        isConfirmingDirtyPluginAction = true
        let summary = Self.formatDirtyFileSummary(for: [host])
        pendingDirtyPluginGuardTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isConfirmingDirtyPluginAction = false
                self.pendingDirtyPluginGuardTask = nil
            }
            let choice = await WindowSheetCoordinator.chooseSaveDiscardCancel(
                in: self.window,
                title: GotooL10n.text(
                    "plugin.dirtyGuard.reload.title",
                    defaultValue: "Save changes before reloading plugin?"
                ),
                message: String(
                    format: GotooL10n.text(
                        "plugin.dirtyGuard.reload.message",
                        defaultValue: "The following files have unsaved changes: %@."
                    ),
                    summary
                )
            )
            guard !Task.isCancelled else { return }
            switch choice {
            case .save:
                if await self.saveDirtyHosts([host]) {
                    host.reload()
                }
            case .discard:
                await host.discardDirtyBoundFiles()
                host.reload()
            case .cancel:
                break
            }
        }
    }

    private func saveDirtyHosts(_ hosts: [PluginWebViewHost]) async -> Bool {
        for host in hosts {
            let result = await host.saveDirtyBoundFiles()
            switch result {
            case .saved:
                continue
            case .conflict:
                pluginHostContext?.showStatus(
                    message: GotooL10n.text(
                        "plugin.dirtyGuard.status.conflict",
                        defaultValue: "Save aborted due to an external file conflict. Resolve the conflict in the calculator."
                    ),
                    severity: .error
                )
                return false
            case .timedOut:
                pluginHostContext?.showStatus(
                    message: GotooL10n.text(
                        "plugin.dirtyGuard.status.timedOut",
                        defaultValue: "Plugin save timed out; reload cancelled to protect unsaved changes"
                    ),
                    severity: .error
                )
                return false
            case .failed(let message):
                pluginHostContext?.showStatus(
                    message: String(
                        format: GotooL10n.text("plugin.dirtyGuard.status.failed", defaultValue: "Save failed: %@"),
                        message
                    ),
                    severity: .error
                )
                return false
            }
        }
        return true
    }

    private static func formatDirtyFileSummary(for hosts: [PluginWebViewHost]) -> String {
        var names: [String] = []
        var seen = Set<String>()
        for host in hosts {
            let candidates =
                !host.dirtyState.dirtyFiles.isEmpty
                ? host.dirtyState.dirtyFiles
                : [host.dirtyState.activeFileName ?? host.plugin.manifest.name]
            for candidate in candidates where !candidate.isEmpty {
                let displayName = candidate.contains("/") ? URL(fileURLWithPath: candidate).lastPathComponent : candidate
                if !displayName.isEmpty && seen.insert(displayName).inserted {
                    names.append(displayName)
                }
            }
        }
        return names.isEmpty
            ? GotooL10n.text("plugin.dirtyGuard.defaultDocName", defaultValue: "Calculation document")
            : names.joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", "))
    }

    public func notifyWorkspaceSelectionChanged(activeDirectory: URL?, selectedEntries: [FileEntry]) {
        for (id, cached) in cachedPluginHosts {
            if isPluginHostVisible(id: id) {
                cached.host.notifyWorkspaceSelectionChanged(
                    activeDirectory: activeDirectory,
                    selectedEntries: selectedEntries
                )
            } else {
                cached.host.markWorkspaceSelectionNeedsSync()
            }
        }
    }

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

    private func isPluginHostVisible(id: String) -> Bool {
        isContainerVisible && !isHidden && mode == .plugin && id == activePluginID
    }

    private func syncPluginHostVisibility() {
        for (id, cached) in cachedPluginHosts {
            cached.host.setPanelVisible(isPluginHostVisible(id: id))
        }
    }

    private func ensureHost(for plugin: LoadedPlugin) -> PluginWebViewHost {
        if let existing = cachedPluginHosts[plugin.id], existing.revision == plugin.revision {
            existing.host.bridgeHandler.hostContext = pluginHostContext
            existing.host.applyPluginSystemSettings(currentPluginSettings)
            return existing.host
        }
        teardownAndRemoveCachedHost(for: plugin.id)

        var effectiveSettings = AppState.shared.settings
        effectiveSettings.pluginSystem = currentPluginSettings
        let host = PluginWebViewHost(
            plugin: plugin,
            hostContext: pluginHostContext,
            theme: AppState.shared.resolvedTheme,
            settings: effectiveSettings,
            frame: .zero
        )
        let pluginID = plugin.id
        host.onDirtyStateChanged = { [weak self] dirtyState in
            self?.onPluginDirtyStateChanged?(pluginID, dirtyState)
        }
        host.onReloadRequested = { [weak self, weak host] in
            guard let self, let host else { return }
            if self.activePluginWebViewHost === host {
                self.reloadActivePluginIfNeeded()
            } else {
                host.reload()
            }
        }
        host.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            host.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        cachedPluginHosts[plugin.id] = CachedPluginHost(revision: plugin.revision, host: host)
        host.setPanelVisible(isPluginHostVisible(id: plugin.id))
        return host
    }

    private func teardownAndRemoveCachedHost(for pluginID: String) {
        guard let removed = cachedPluginHosts.removeValue(forKey: pluginID) else { return }
        removed.host.teardown()
        removed.host.removeFromSuperview()
    }
}
