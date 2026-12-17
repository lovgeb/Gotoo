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
/// - 像素级复用 `ShadowCardHostView` + `InnerRimCardView`，与预览检查器/内置终端边框完全对齐；
/// - 透明背景 + `.atDocumentStart` 注入 `--gotoo-*` 变量，零白闪融入 5 套主题与明暗外观；
/// - 拦截插件热键（`⌘S`/`⇧⌘S`/`⌘N`/`⌥⌘C`/`⌘T`/`⌥⌘L`）透传 `gotoo-shortcut`，防止被主菜单截胡，同时保留标准编辑键。
@MainActor
public final class PluginWebViewHost: NSView, WKNavigationDelegate {

    public private(set) var plugin: LoadedPlugin
    public let webView: WKWebView
    public let bridgeHandler: PluginBridgeHandler

    private let schemeHandler: PluginSchemeHandler
    private let userContentController: WKUserContentController
    private let shadowHost = ShadowCardHostView(frame: .zero)
    private let cardContainer = InnerRimCardView(frame: .zero)

    private var currentTheme: ResolvedTheme
    private var currentSettings: UserSettings
    private var currentLocale: String
    private var isPanelVisible: Bool = true
    private var hasFinishedInitialLoad: Bool = false
    private var pendingOpenedFilePayload: [String: Any]?
    private var crashReloadTimestamps: [Date] = []

    internal var onDispatchedShortcutForTesting: ((PluginShortcutPayload) -> Void)?
    internal var hasPendingOpenedFileForTesting: Bool { pendingOpenedFilePayload != nil }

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
            ?? (try? PluginManager.shared.pluginDataDirectory(for: plugin.id))
            ?? SettingsStore.defaultPluginDataDirectory.appendingPathComponent(plugin.id, isDirectory: true)

        self.plugin = plugin
        self.currentTheme = resolvedTheme
        self.currentSettings = resolvedSettings
        self.currentLocale = resolvedLocale
        self.schemeHandler = PluginSchemeHandler(plugin: plugin)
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
        super.init(frame: frame)

        setupLayoutAndWebView()
        applyTheme(resolvedTheme, settings: resolvedSettings)
        applyPluginSystemSettings(resolvedSettings.pluginSystem)
        loadPluginEntry()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayoutAndWebView() {
        wantsLayer = true
        clipsToBounds = false

        shadowHost.cornerRadius = DesignTokens.paneCornerRadius
        shadowHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowHost)

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(cardContainer)

        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(webView)

        NSLayoutConstraint.activate([
            shadowHost.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shadowHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            shadowHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            cardContainer.topAnchor.constraint(equalTo: shadowHost.topAnchor),
            cardContainer.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),

            webView.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            webView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
        ])
    }

    /// 显式释放桥接订阅，便于卸载或停用插件时及时回收 `WKWebView`。
    public func teardown() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        userContentController.removeScriptMessageHandler(forName: PluginBridgeHandler.channelName, contentWorld: .page)
        userContentController.removeAllUserScripts()
    }

    public func focusWebView() {
        window?.makeFirstResponder(webView)
    }

    public func loadPluginEntry() {
        guard let url = PluginSchemeHandler.entryURL(for: plugin) else { return }
        hasFinishedInitialLoad = false
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    public func reload() {
        refreshBootstrapUserScript()
        loadPluginEntry()
    }

    public func updatePlugin(_ updatedPlugin: LoadedPlugin) {
        let shouldReload =
            updatedPlugin.revision != plugin.revision
            || updatedPlugin.rootURL != plugin.rootURL
            || updatedPlugin.manifest != plugin.manifest
        plugin = updatedPlugin
        schemeHandler.updatePlugin(updatedPlugin)
        bridgeHandler.updatePlugin(updatedPlugin)
        if shouldReload {
            reload()
        }
    }

    public func applyTheme() {
        applyTheme(AppState.shared.resolvedTheme, settings: AppState.shared.settings)
    }

    public func applyTheme(_ theme: ResolvedTheme, settings: UserSettings) {
        currentTheme = theme
        currentSettings = settings
        bridgeHandler.updateTheme(theme, settings: settings)

        layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.shadowColor = theme.shadowColor.cgColor
        shadowHost.layer?.shadowOpacity = theme.isDark ? 0.16 : 0.035
        shadowHost.layer?.shadowRadius = 2.5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -1)

        cardContainer.layer?.backgroundColor = theme.surfaceBackground.cgColor
        cardContainer.layer?.borderWidth = DesignTokens.strokeHairline
        cardContainer.layer?.borderColor = (theme.isDark ? theme.paneBorderOuter : theme.hairline).cgColor
        cardContainer.innerRimLayer.isHidden = !theme.isDark
        cardContainer.innerRimLayer.borderColor = theme.paneInnerRim.cgColor

        refreshBootstrapUserScript()
        if hasFinishedInitialLoad, plugin.manifest.hasPermission(.themeRead) {
            pushThemeToWebView()
        }
    }

    public func applyLocale(_ locale: String) {
        let normalized = GotooL10n.normalizeLocaleIdentifier(locale)
        currentLocale = normalized
        bridgeHandler.updateLocale(normalized)
        refreshBootstrapUserScript()
        if hasFinishedInitialLoad {
            pushLocaleToWebView()
        }
    }

    public func applyPluginSystemSettings(_ settings: PluginSystemSettings) {
        currentSettings.pluginSystem = settings
        bridgeHandler.updatePluginSystemSettings(settings)
        webView.isInspectable = settings.developerModeEnabled && settings.enableWebViewInspector
    }

    public func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        guard hasFinishedInitialLoad else { return }
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.visibility(\(visible ? "true" : "false"));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    public func notifyWorkspaceSelectionChanged(activeDirectory: URL?, selectedEntries: [FileEntry]) {
        guard hasFinishedInitialLoad, plugin.manifest.hasPermission(.workspaceReadMetadata) else { return }
        let payload = PluginBridgeHandler.makeSelectionPayload(
            activeDirectory: activeDirectory,
            selectedEntries: selectedEntries
        )
        guard let json = PluginBridgeHandler.jsonObjectLiteral(payload) else { return }
        let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.selection(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    public func notifyWorkspaceSelectionChanged() {
        notifyWorkspaceSelectionChanged(
            activeDirectory: bridgeHandler.hostContext?.activeLocalDirectory(),
            selectedEntries: bridgeHandler.hostContext?.activeSelectedEntries() ?? []
        )
    }

    /// 受控推送单个关联文件到插件页面；若页面尚未完成首次加载则缓存并在 `didFinish` 时零竞态补发。
    @discardableResult
    public func deliverOpenedFile(at fileURL: URL) -> Bool {
        guard let entry = PluginBridgeHandler.makeOpenedFileEntry(for: fileURL) else {
            return false
        }
        return deliverOpenedFileEntry(entry)
    }

    @discardableResult
    internal func deliverOpenedFileEntry(_ entry: PluginBridgeHandler.OpenedFileEntry) -> Bool {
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
        hasFinishedInitialLoad = true
        pushLocaleToWebView()
        if plugin.manifest.hasPermission(.themeRead) {
            pushThemeToWebView()
        }
        if !isPanelVisible {
            let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.visibility(false);"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        if let pendingPayload = pendingOpenedFilePayload {
            pendingOpenedFilePayload = nil
            if let json = PluginBridgeHandler.jsonObjectLiteral(pendingPayload) {
                let js = "window.__gotooHostDispatch && window.__gotooHostDispatch.openFile(\(json));"
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        crashReloadTimestamps = crashReloadTimestamps.filter { now.timeIntervalSince($0) < 10.0 }
        guard crashReloadTimestamps.count < 2 else {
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
        loadPluginEntry()
    }
}
