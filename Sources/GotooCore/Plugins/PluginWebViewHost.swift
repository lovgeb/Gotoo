import AppKit
import Foundation
import WebKit

/// 经宿主 `performKeyEquivalent` 拦截并透传给插件页面的快捷键载荷。
public struct PluginShortcutPayload: Equatable, Sendable {
    public let key: String
    public let metaKey: Bool
    public let shiftKey: Bool
    public let altKey: Bool
    public let ctrlKey: Bool

    public init(key: String, metaKey: Bool, shiftKey: Bool, altKey: Bool, ctrlKey: Bool) {
        self.key = key
        self.metaKey = metaKey
        self.shiftKey = shiftKey
        self.altKey = altKey
        self.ctrlKey = ctrlKey
    }

    public var jsonDictionary: [String: Any] {
        [
            "key": key,
            "metaKey": metaKey,
            "shiftKey": shiftKey,
            "altKey": altKey,
            "ctrlKey": ctrlKey,
        ]
    }
}

/// 宿主请求插件保存脏缓冲的结果。
public enum PluginDirtySaveResult: Equatable, Sendable {
    case saved
    case conflict
    case failed(String)
    case timedOut
}

/// 保证 `CheckedContinuation` 在 `@MainActor` 下至多恢复一次，避免 Swift 6 并发捕获警告。
@MainActor
private final class OneShotContinuation<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Value) {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: value)
    }
}

/// 弱引用桥接代理，避免 `WKUserContentController` 强持有导致 `PluginWebViewHost` 内存泄漏。
@MainActor
private final class WeakScriptMessageHandlerProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: PluginBridgeHandler?

    init(target: PluginBridgeHandler) {
        self.target = target
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard let target else {
            replyHandler(nil, "Bridge target released")
            return
        }
        target.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
    }
}

/// WKWebView 沙盒插件宿主容器：
/// - 复用 `FramedPanelCardView`，与预览检查器/内置终端边框完全对齐；
/// - 透明背景 + `.atDocumentStart` 注入 `--gotoo-*` 变量，零白闪融入 5 套主题与明暗外观；
/// - 拦截插件热键（`⌘S`/`⇧⌘S`/`⌘N`/`⌥⌘C`/`⌘T`/`⌥⌘L`）透传 `gotoo-shortcut`，防止被主菜单截胡，同时保留标准编辑键。
@MainActor
public final class PluginWebViewHost: NSView, WKNavigationDelegate {

    public let plugin: LoadedPlugin
    public let webView: WKWebView
    public let bridgeHandler: PluginBridgeHandler
    public var onDirtyStateChanged: ((PluginDirtyState) -> Void)?
    public var onReloadRequested: (() -> Void)?
    public private(set) var loadState: PluginHostLoadState = .ready

    public var dirtyState: PluginDirtyState { bridgeHandler.dirtyState }
    public var hasUnsavedBoundFileEdits: Bool { bridgeHandler.dirtyState.isDirty }

    private let schemeHandler: PluginSchemeHandler
    private let userContentController: WKUserContentController
    private let panelCard = FramedPanelCardView(frame: .zero)
    private let stateOverlayView: PluginHostStateOverlayView

    private var currentTheme: ResolvedTheme
    private var currentSettings: UserSettings
    private var currentLocale: String
    private var isPanelVisible: Bool = true
    private var hasFinishedInitialLoad: Bool = false
    private var needsSelectionSyncOnReveal: Bool = false
    private var pendingOpenedFilePayload: [String: Any]?
    private var crashReloadTimestamps: [Date] = []
    private var pendingLoadingOverlayTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    internal var onDispatchedShortcutForTesting: ((PluginShortcutPayload) -> Void)?
    internal var hasPendingOpenedFileForTesting: Bool { pendingOpenedFilePayload != nil }
    internal var isPanelVisibleForTesting: Bool { isPanelVisible }
    internal var needsSelectionSyncOnRevealForTesting: Bool { needsSelectionSyncOnReveal }
    internal var stateOverlayViewForTesting: PluginHostStateOverlayView { stateOverlayView }
    internal var crashReloadTimestampCountForTesting: Int { crashReloadTimestamps.count }
    internal var loadingOverlayDelayNanosecondsForTesting: UInt64 = 150_000_000
    internal var currentDateProviderForTesting: () -> Date = Date.init
    internal var selectionPayloadBuilderForTesting: ((URL?, [FileEntry]) -> [String: Any])?
    internal var onSelectionJavaScriptDispatchedForTesting: ((String) -> Void)?
    internal var flushDirtyOverrideForTesting: (() async -> Void)?
    internal var saveDirtyOverrideForTesting: (() async -> PluginDirtySaveResult)?
    internal var discardDirtyOverrideForTesting: (() async -> Void)?

    internal func markInitialLoadFinishedForTesting() {
        cancelPendingLoadingOverlayTask()
        loadGeneration &+= 1
        loadState = .ready
        stateOverlayView.update(state: .ready)
        hasFinishedInitialLoad = true
        if isPanelVisible {
            flushPendingWorkspaceSelectionIfNeeded()
        }
    }

    public init(
        plugin: LoadedPlugin,
        hostContext: (any PluginHostContext)?,
        pluginDataDirectory: URL? = nil,
        theme: ResolvedTheme? = nil,
        settings: UserSettings? = nil,
        locale: String? = nil,
        frame: NSRect = .zero
    ) {
        let resolvedTheme = theme ?? AppState.shared.resolvedTheme
        let resolvedSettings = settings ?? AppState.shared.settings
        let resolvedLocale = GotooL10n.normalizeLocaleIdentifier(locale ?? GotooL10n.currentLocaleIdentifier)
        let resolvedDataDir =
            pluginDataDirectory
            ?? (try? PluginManager.shared.pluginDataDirectory(for: plugin))
            ?? PluginManager.fallbackPluginDataDirectory(
                baseURL: SettingsStore.defaultPluginDataDirectory,
                pluginID: plugin.id,
                source: plugin.source
            )

        self.plugin = plugin
        self.currentTheme = resolvedTheme
        self.currentSettings = resolvedSettings
        self.currentLocale = resolvedLocale
        self.schemeHandler = PluginSchemeHandler(plugin: plugin, pluginSystemSettings: resolvedSettings.pluginSystem)
        self.bridgeHandler = PluginBridgeHandler(
            plugin: plugin,
            hostContext: hostContext,
            pluginDataDirectory: resolvedDataDir,
            theme: resolvedTheme,
            settings: resolvedSettings,
            locale: resolvedLocale
        )

        let contentController = WKUserContentController()
        let bootstrapScript = WKUserScript(
            source: bridgeHandler.makeBootstrapScriptSource(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(bootstrapScript)
        contentController.addScriptMessageHandler(
            WeakScriptMessageHandlerProxy(target: bridgeHandler),
            contentWorld: .page,
            name: PluginBridgeHandler.channelName
        )
        self.userContentController = contentController

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(schemeHandler, forURLScheme: PluginSchemeHandler.scheme)

        self.webView = WKWebView(frame: .zero, configuration: config)
        self.stateOverlayView = PluginHostStateOverlayView(
            theme: resolvedTheme,
            locale: resolvedLocale,
            frame: .zero
        )
        super.init(frame: frame)

        bridgeHandler.onDirtyStateChanged = { [weak self] nextState in
            self?.onDirtyStateChanged?(nextState)
        }
        stateOverlayView.onReload = { [weak self] in
            self?.handleReloadAction()
        }

        setupLayoutAndWebView()
        applyTheme(resolvedTheme, settings: resolvedSettings)
        applyPluginSystemSettings(resolvedSettings.pluginSystem)
        loadPluginEntry()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayoutAndWebView() {
        wantsLayer = true
        clipsToBounds = false

        panelCard.cornerRadius = DesignTokens.paneCornerRadius
        panelCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelCard)

        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.translatesAutoresizingMaskIntoConstraints = false
        panelCard.contentContainer.addSubview(webView)

        stateOverlayView.translatesAutoresizingMaskIntoConstraints = false
        panelCard.contentContainer.addSubview(stateOverlayView)

        NSLayoutConstraint.activate([
            panelCard.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            panelCard.leadingAnchor.constraint(equalTo: leadingAnchor),
            panelCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            panelCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            webView.topAnchor.constraint(equalTo: panelCard.contentContainer.topAnchor),
            webView.leadingAnchor.constraint(equalTo: panelCard.contentContainer.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: panelCard.contentContainer.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: panelCard.contentContainer.bottomAnchor),

            stateOverlayView.topAnchor.constraint(equalTo: panelCard.contentContainer.topAnchor),
            stateOverlayView.leadingAnchor.constraint(equalTo: panelCard.contentContainer.leadingAnchor),
            stateOverlayView.trailingAnchor.constraint(equalTo: panelCard.contentContainer.trailingAnchor),
            stateOverlayView.bottomAnchor.constraint(equalTo: panelCard.contentContainer.bottomAnchor),
        ])
    }

    /// 显式释放桥接订阅，便于卸载或停用插件时及时回收 `WKWebView`。
    public func teardown() {
        cancelPendingLoadingOverlayTask()
        webView.stopLoading()
        webView.navigationDelegate = nil
        userContentController.removeScriptMessageHandler(forName: PluginBridgeHandler.channelName, contentWorld: .page)
        userContentController.removeAllUserScripts()
    }

    public func focusWebView() {
        if stateOverlayView.focusPrimaryAction() {
            return
        }
        window?.makeFirstResponder(webView)
    }

    public func loadPluginEntry() {
        loadPluginEntry(isCrashRecovery: false)
    }

    private func loadPluginEntry(isCrashRecovery: Bool) {
        cancelPendingLoadingOverlayTask()
        loadGeneration &+= 1
        let generation = loadGeneration
        hasFinishedInitialLoad = false

        guard let url = PluginSchemeHandler.entryURL(for: plugin) else {
            loadState = .loadFailed(reason: .missingEntryURL)
            stateOverlayView.update(state: loadState)
            return
        }

        let nextState: PluginHostLoadState = .loading(isCrashRecovery: isCrashRecovery)
        loadState = nextState
        // Hide any previous error/crash card immediately; defer showing the loading card to avoid flicker on fast local loads.
        stateOverlayView.update(state: .ready)

        let delay = loadingOverlayDelayNanosecondsForTesting
        if delay == 0 {
            stateOverlayView.update(state: nextState)
        } else {
            pendingLoadingOverlayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                guard self.loadGeneration == generation, case .loading = self.loadState else { return }
                self.stateOverlayView.update(state: self.loadState)
            }
        }

        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    public func reload() {
        crashReloadTimestamps.removeAll()
        refreshBootstrapUserScript()
        loadPluginEntry()
    }

    private func handleReloadAction() {
        if let onReloadRequested {
            onReloadRequested()
        } else {
            reload()
        }
    }

    private func cancelPendingLoadingOverlayTask() {
        pendingLoadingOverlayTask?.cancel()
        pendingLoadingOverlayTask = nil
    }

    /// 请求插件在有界超时内将未保存草稿立即刷盘到 `bridge.storage`，避免无响应 WebContent 阻塞关闭/退出。
    public func flushDirtyDrafts(timeoutSeconds: TimeInterval = 1.5) async {
        if let override = flushDirtyOverrideForTesting {
            await override()
            return
        }
        guard hasFinishedInitialLoad else { return }
        let script = """
            if (window.__gotooHostDispatch && typeof window.__gotooHostDispatch.flushDirty === "function") {
              return await window.__gotooHostDispatch.flushDirty();
            }
            return { ok: true };
            """
        _ = await evaluateAsyncJSWithTimeout(script, timeoutSeconds: timeoutSeconds)
    }

    /// 请求插件在有界超时内保存当前所有脏绑定文件，返回保存结果供宿主决定是否继续关闭或重载。
    public func saveDirtyBoundFiles(timeoutSeconds: TimeInterval = 3.0) async -> PluginDirtySaveResult {
        if let override = saveDirtyOverrideForTesting {
            return await override()
        }
        guard hasUnsavedBoundFileEdits else { return .saved }
        guard hasFinishedInitialLoad else {
            return .failed(
                GotooL10n.text(
                    "plugin.webview.error.notReadyForSave",
                    defaultValue: "Plugin page is not ready yet and cannot be saved"
                )
            )
        }
        let script = """
            if (window.__gotooHostDispatch && typeof window.__gotooHostDispatch.saveDirty === "function") {
              return await window.__gotooHostDispatch.saveDirty();
            }
            return { saved: true, conflict: false };
            """
        switch await evaluateAsyncJSWithTimeout(script, timeoutSeconds: timeoutSeconds) {
        case .dictionary(let dict):
            if dict["conflict"] == "true" {
                return .conflict
            }
            if dict["saved"] == "true" {
                return .saved
            }
            return .failed(dict["error"] ?? GotooL10n.text("plugin.webview.error.saveIncomplete", defaultValue: "Save did not complete"))
        case .completed:
            return hasUnsavedBoundFileEdits
                ? .failed(GotooL10n.text("plugin.webview.error.saveIncomplete", defaultValue: "Save did not complete"))
                : .saved
        case .timedOut:
            return .timedOut
        case .failed(let message):
            return .failed(message)
        }
    }

    /// 请求插件在有界超时内放弃当前所有脏绑定文件并清理本地影子草稿。
    public func discardDirtyBoundFiles(timeoutSeconds: TimeInterval = 1.5) async {
        if let override = discardDirtyOverrideForTesting {
            await override()
            bridgeHandler.updateDirtyState(PluginDirtyState())
            return
        }
        if hasFinishedInitialLoad {
            let script = """
                if (window.__gotooHostDispatch && typeof window.__gotooHostDispatch.discardDirty === "function") {
                  return await window.__gotooHostDispatch.discardDirty();
                }
                return { ok: true };
                """
            _ = await evaluateAsyncJSWithTimeout(script, timeoutSeconds: timeoutSeconds)
        }
        bridgeHandler.updateDirtyState(PluginDirtyState())
    }

    private enum BoundedJSResult: Sendable {
        case dictionary([String: String])
        case completed
        case timedOut
        case failed(String)
    }

    private func evaluateAsyncJSWithTimeout(
        _ script: String,
        timeoutSeconds: TimeInterval
    ) async -> BoundedJSResult {
        await withCheckedContinuation { continuation in
            let oneShot = OneShotContinuation(continuation)
            let timeoutTask = Task { @MainActor in
                let clampedSeconds = max(0.05, timeoutSeconds)
                try? await Task.sleep(nanoseconds: UInt64(clampedSeconds * 1_000_000_000))
                oneShot.resume(returning: .timedOut)
            }

            Task { @MainActor [weak self] in
                guard let self else {
                    timeoutTask.cancel()
                    oneShot.resume(returning: .failed("WebView host released"))
                    return
                }
                do {
                    let raw = try await self.webView.callAsyncJavaScript(
                        script,
                        arguments: [:],
                        in: nil,
                        contentWorld: .page
                    )
                    timeoutTask.cancel()
                    if let dict = raw as? [String: Any] {
                        var stringified: [String: String] = [:]
                        for (key, value) in dict {
                            if let str = value as? String {
                                stringified[key] = str
                            } else if let bool = value as? Bool {
                                stringified[key] = bool ? "true" : "false"
                            } else if let num = value as? NSNumber {
                                stringified[key] = num.stringValue
                            }
                        }
                        oneShot.resume(returning: .dictionary(stringified))
                    } else {
                        oneShot.resume(returning: .completed)
                    }
                } catch {
                    timeoutTask.cancel()
                    oneShot.resume(returning: .failed(error.localizedDescription))
                }
            }
        }
    }

    public func applyTheme(_ theme: ResolvedTheme, settings: UserSettings) {
        currentTheme = theme
        currentSettings = settings
        bridgeHandler.updateTheme(theme, settings: settings)

        layer?.backgroundColor = NSColor.clear.cgColor
        panelCard.applyTheme(theme, style: .dockedHairline, surfaceColor: theme.surfaceBackground)
        stateOverlayView.applyTheme(theme)

        refreshBootstrapUserScript()
        if hasFinishedInitialLoad, bridgeHandler.hasEffectivePermission(.themeRead) {
            pushThemeToWebView()
        }
    }

    public func applyLocale(_ locale: String) {
        let normalized = GotooL10n.normalizeLocaleIdentifier(locale)
        currentLocale = normalized
        bridgeHandler.updateLocale(normalized)
        stateOverlayView.applyLocale(normalized)
        refreshBootstrapUserScript()
        if hasFinishedInitialLoad {
            pushLocaleToWebView()
        }
    }

    public func applyPluginSystemSettings(_ settings: PluginSystemSettings) {
        currentSettings.pluginSystem = settings
        schemeHandler.updatePluginSystemSettings(settings)
        bridgeHandler.updatePluginSystemSettings(settings)
        refreshBootstrapUserScript()
        webView.isInspectable = settings.developerModeEnabled && settings.enableWebViewInspector
    }

    public func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        guard hasFinishedInitialLoad else { return }
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.visibility(\(visible ? "true" : "false"));"
        webView.evaluateJavaScript(js, completionHandler: nil)
        if visible {
            flushPendingWorkspaceSelectionIfNeeded()
        }
    }

    internal func markWorkspaceSelectionNeedsSync() {
        guard bridgeHandler.hasEffectivePermission(.workspaceReadMetadata) else { return }
        needsSelectionSyncOnReveal = true
    }

    public func notifyWorkspaceSelectionChanged(activeDirectory: URL?, selectedEntries: [FileEntry]) {
        guard bridgeHandler.hasEffectivePermission(.workspaceReadMetadata) else { return }
        guard isPanelVisible, hasFinishedInitialLoad else {
            needsSelectionSyncOnReveal = true
            return
        }
        needsSelectionSyncOnReveal = false
        dispatchWorkspaceSelection(activeDirectory: activeDirectory, selectedEntries: selectedEntries)
    }

    private func flushPendingWorkspaceSelectionIfNeeded() {
        guard needsSelectionSyncOnReveal,
            isPanelVisible,
            hasFinishedInitialLoad,
            bridgeHandler.hasEffectivePermission(.workspaceReadMetadata)
        else { return }
        needsSelectionSyncOnReveal = false
        let activeDirectory = bridgeHandler.hostContext?.activeLocalDirectory()
        let selectedEntries = bridgeHandler.hostContext?.activeSelectedEntries() ?? []
        dispatchWorkspaceSelection(activeDirectory: activeDirectory, selectedEntries: selectedEntries)
    }

    private func dispatchWorkspaceSelection(activeDirectory: URL?, selectedEntries: [FileEntry]) {
        let payload =
            selectionPayloadBuilderForTesting?(activeDirectory, selectedEntries)
            ?? PluginBridgeHandler.makeSelectionPayload(
                activeDirectory: activeDirectory,
                selectedEntries: selectedEntries
            )
        guard let json = PluginBridgeHandler.jsonObjectLiteral(payload) else { return }
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.selection(\(json));"
        onSelectionJavaScriptDispatchedForTesting?(js)
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 受控推送单个关联文件到插件页面；若页面尚未完成首次加载则缓存并在 `didFinish` 时零竞态补发。
    @discardableResult
    public func deliverOpenedFile(at fileURL: URL) -> Bool {
        guard bridgeHandler.hasEffectivePermission(.workspaceReadMetadata) else {
            return false
        }
        guard let entry = PluginBridgeHandler.makeOpenedFileEntry(for: fileURL) else {
            return false
        }
        return deliverOpenedFileEntry(entry)
    }

    @discardableResult
    internal func deliverOpenedFileEntry(_ entry: PluginBridgeHandler.OpenedFileEntry) -> Bool {
        guard bridgeHandler.hasEffectivePermission(.workspaceReadMetadata) else {
            return false
        }
        bridgeHandler.registerHostOpenedFile(canonicalURL: entry.canonicalURL, payload: entry.payload)
        guard let json = PluginBridgeHandler.jsonObjectLiteral(entry.payload) else {
            return false
        }
        if hasFinishedInitialLoad {
            pendingOpenedFilePayload = nil
            let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.openFile(\(json));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        } else {
            pendingOpenedFilePayload = entry.payload
        }
        return true
    }

    private func refreshBootstrapUserScript() {
        userContentController.removeAllUserScripts()
        let script = WKUserScript(
            source: bridgeHandler.makeBootstrapScriptSource(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(script)
    }

    private func pushThemeToWebView() {
        guard let json = PluginBridgeHandler.jsonObjectLiteral(bridgeHandler.currentThemePayload()) else { return }
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.theme(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func pushLocaleToWebView() {
        let literal = PluginBridgeHandler.jsonLiteral(currentLocale)
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.locale(\(literal));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - 快捷键穿透（防止 App 主菜单截胡或系统提示音）

    /// 判断是否属于需透传给插件页面的快捷键；标准编辑键（⌘C/V/X/A/Z/⇧⌘Z）返回 nil 以保留 WebView 原生行为。
    public static func interceptedShortcutPayload(
        key rawKey: String,
        modifiers rawModifiers: NSEvent.ModifierFlags
    ) -> PluginShortcutPayload? {
        let key = rawKey.lowercased()
        let mods = rawModifiers.intersection([.command, .shift, .option, .control])
        guard mods.contains(.command) else { return nil }

        let shouldIntercept: Bool
        switch (key, mods) {
        case ("s", [.command]):
            shouldIntercept = true
        case ("s", [.command, .shift]):
            shouldIntercept = true
        case ("n", [.command]):
            shouldIntercept = true
        case ("c", [.command, .option]):
            shouldIntercept = true
        case ("t", [.command]):
            shouldIntercept = true
        case ("l", [.command, .option]):
            shouldIntercept = true
        default:
            shouldIntercept = false
        }

        guard shouldIntercept else { return nil }
        return PluginShortcutPayload(
            key: key,
            metaKey: mods.contains(.command),
            shiftKey: mods.contains(.shift),
            altKey: mods.contains(.option),
            ctrlKey: mods.contains(.control)
        )
    }

    public static func interceptedShortcutPayload(for event: NSEvent) -> PluginShortcutPayload? {
        let baseChars = event.characters(byApplyingModifiers: [])
        let chars = (baseChars?.isEmpty == false) ? baseChars : event.charactersIgnoringModifiers
        guard let chars, !chars.isEmpty else { return nil }
        return interceptedShortcutPayload(key: chars, modifiers: event.modifierFlags)
    }

    private func isWebViewFirstResponder() -> Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        var cursor: NSView? = responder
        while let view = cursor {
            if view === webView {
                return true
            }
            if view === self {
                return false
            }
            cursor = view.superview
        }
        return false
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isHiddenOrHasHiddenAncestor,
            isWebViewFirstResponder(),
            let payload = Self.interceptedShortcutPayload(for: event)
        {
            dispatchShortcutToWebView(payload)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func dispatchShortcutToWebView(_ payload: PluginShortcutPayload) {
        onDispatchedShortcutForTesting?(payload)
        guard let json = PluginBridgeHandler.jsonObjectLiteral(payload.jsonDictionary) else { return }
        let js = """
            (function() {
              const detail = \(json);
              if (window.__gotooHostDispatch && typeof window.__gotooHostDispatch.shortcut === "function") {
                window.__gotooHostDispatch.shortcut(detail);
              } else {
                window.dispatchEvent(new CustomEvent("gotoo-shortcut", { detail: detail, cancelable: true }));
              }
            })();
            """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if schemeHandler.isAllowedNavigationURL(navigationAction.request.url) {
            decisionHandler(.allow)
        } else {
            DiagnosticsService.logPluginDebug(
                "Blocked external navigation in plugin \(plugin.id): \(navigationAction.request.url?.absoluteString ?? "nil")",
                settings: currentSettings.pluginSystem
            )
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        cancelPendingLoadingOverlayTask()
        loadGeneration &+= 1
        loadState = .ready
        stateOverlayView.update(state: .ready)
        hasFinishedInitialLoad = true
        pushLocaleToWebView()
        if bridgeHandler.hasEffectivePermission(.themeRead) {
            pushThemeToWebView()
        }
        if !isPanelVisible {
            let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.visibility(false);"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        if let pendingPayload = pendingOpenedFilePayload {
            pendingOpenedFilePayload = nil
            if bridgeHandler.hasEffectivePermission(.workspaceReadMetadata),
                let json = PluginBridgeHandler.jsonObjectLiteral(pendingPayload)
            {
                let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.openFile(\(json));"
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
        if isPanelVisible {
            flushPendingWorkspaceSelectionIfNeeded()
        }
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationFailure(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationFailure(error)
    }

    private func handleNavigationFailure(_ error: Error) {
        guard !Self.shouldIgnoreNavigationError(error) else { return }
        cancelPendingLoadingOverlayTask()
        loadGeneration &+= 1
        hasFinishedInitialLoad = false
        DiagnosticsService.logPluginDebug(
            "Navigation failed for plugin \(plugin.id): \(error.localizedDescription)",
            settings: currentSettings.pluginSystem
        )
        let reason = Self.failureReason(for: error)
        loadState = .loadFailed(reason: reason)
        stateOverlayView.update(state: loadState)
    }

    internal static func shouldIgnoreNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }
        // WebKit frame load interrupted by policy change (e.g. blocked external navigation)
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return true
        }
        return false
    }

    internal static func failureReason(for error: Error) -> PluginHostLoadFailureReason {
        let nsError = error as NSError
        if nsError.domain == PluginSchemeHandler.errorDomain {
            let sanitized = sanitizedSchemeErrorMessage(nsError.localizedDescription)
            return .schemeResourceFailure(localizedDetail: sanitized)
        }
        return .navigationFailed
    }

    internal static func sanitizedSchemeErrorMessage(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let forbiddenTokens = [
            "/Users/",
            "/var/",
            "/private/",
            "/tmp/",
            "/Applications/",
            "/Library/",
            "/System/",
            "file://",
            "ErrorDomain",
            "Code=",
        ]
        for token in forbiddenTokens where trimmed.contains(token) {
            return nil
        }
        return trimmed
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = currentDateProviderForTesting()
        crashReloadTimestamps = crashReloadTimestamps.filter { now.timeIntervalSince($0) < 10.0 }
        guard crashReloadTimestamps.count < 2 else {
            cancelPendingLoadingOverlayTask()
            loadGeneration &+= 1
            hasFinishedInitialLoad = false
            loadState = .crashedRepeatedly
            stateOverlayView.update(state: .crashedRepeatedly)
            DiagnosticsService.logPluginDebug(
                "WebContent process terminated repeatedly for plugin \(plugin.id); suppressing auto-reload.",
                settings: currentSettings.pluginSystem
            )
            return
        }
        crashReloadTimestamps.append(now)
        DiagnosticsService.logPluginDebug(
            "WebContent process terminated for plugin \(plugin.id); reloading.",
            settings: currentSettings.pluginSystem
        )
        hasFinishedInitialLoad = false
        let expectedCanonicalURL = bridgeHandler.currentOpenedFileCanonicalURL
        if bridgeHandler.hasEffectivePermission(.workspaceReadMetadata), expectedCanonicalURL != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.bridgeHandler.hasEffectivePermission(.workspaceReadMetadata),
                    let refreshedPayload = await self.bridgeHandler.refreshOpenedFilePayloadFromDiskAsync(),
                    self.bridgeHandler.currentOpenedFileCanonicalURL == expectedCanonicalURL
                {
                    if self.hasFinishedInitialLoad {
                        if let json = PluginBridgeHandler.jsonObjectLiteral(refreshedPayload) {
                            let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.openFile(\(json));"
                            self.webView.evaluateJavaScript(js, completionHandler: nil)
                        }
                    } else {
                        self.pendingOpenedFilePayload = refreshedPayload
                    }
                }
            }
        }
        loadPluginEntry(isCrashRecovery: true)
    }
}
