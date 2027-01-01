import AppKit

/// 脏文档关闭/退出/重载时的原生三选一结果。
public enum SaveDiscardCancelChoice: Equatable, Sendable {
    case save
    case discard
    case cancel
}

/// 统一窗口级 Sheet 协调器：以非阻塞 `NSAlert.beginSheetModal(for:)`、`NSWindow.beginSheet(_:)` 与文件面板 Sheet 替代阻塞主事件循环的 `runModal()`。
@MainActor
public final class WindowSheetCoordinator {

    public static let shared = WindowSheetCoordinator()

    public init() {}

    /// 供单元测试注入的确认回调钩子（为 `nil` 时走真实窗口 Sheet）。
    public static var confirmHandlerForTesting:
        ((_ title: String, _ message: String, _ confirmTitle: String, _ cancelTitle: String, _ style: NSAlert.Style, _ isDestructive: Bool) -> Bool)?

    /// 供单元测试注入的保存/放弃/取消三选一钩子（为 `nil` 时走真实窗口 Sheet）。
    public static var saveDiscardCancelHandlerForTesting:
        ((_ title: String, _ message: String, _ saveTitle: String, _ discardTitle: String, _ cancelTitle: String) -> SaveDiscardCancelChoice)?

    /// 供单元测试注入的文本输入回调钩子（为 `nil` 时走真实窗口 Sheet）。
    public static var promptTextHandlerForTesting:
        ((_ title: String, _ message: String, _ initialValue: String, _ placeholder: String?, _ confirmTitle: String, _ cancelTitle: String) -> String?)?

    /// 供单元测试注入的信息提示回调钩子（为 `nil` 时走真实窗口 Sheet）。
    public static var informHandlerForTesting: ((_ title: String, _ message: String, _ okTitle: String) -> Void)?

    /// 供单元测试注入的通用弹窗回调钩子（为 `nil` 时走真实窗口 Sheet）。
    public static var alertHandlerForTesting:
        ((_ title: String, _ message: String, _ buttons: [String], _ style: NSAlert.Style) -> NSApplication.ModalResponse?)?

    /// 供单元测试强制模拟“无可见宿主窗口”状态，避免受同进程其他测试遗留窗口干扰。
    internal static var suppressHostWindowLookupForTesting = false

    /// 返回当前是否存在可用于挂载窗口级 Sheet 的可见宿主窗口。
    public static func hasVisibleHostWindow(preferred: NSWindow?) -> Bool {
        resolveHostWindow(preferred: preferred) != nil
    }

    /// 以窗口级信息 Sheet 展示帮助或诊断摘要，不阻塞其他 Gotoo 窗口，并与同窗口其他 Sheet 串行化。
    public static func inform(
        in window: NSWindow?,
        title: String,
        message: String,
        okTitle: String = "OK",
        style: NSAlert.Style = .informational
    ) {
        if let hook = informHandlerForTesting {
            hook(title, message, okTitle)
            return
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return
        }
        Task { @MainActor in
            _ = await presentSerializedAlert(
                in: hostWindow,
                title: title,
                message: message,
                buttons: [okTitle],
                style: style
            )
        }
    }

    /// 以串行化窗口级 Alert Sheet 展示自定义按钮与可选附件视图；无可见宿主窗口时返回 `nil`。
    @discardableResult
    public static func presentAlert(
        in window: NSWindow?,
        title: String,
        message: String,
        buttons: [String] = [GotooL10n.text("common.ok", defaultValue: "OK")],
        style: NSAlert.Style = .informational,
        destructiveButtonIndices: Set<Int> = [],
        accessoryViewProvider: (@MainActor (NSAlert) -> NSView?)? = nil
    ) async -> NSApplication.ModalResponse? {
        let effectiveButtons = buttons.isEmpty ? [GotooL10n.text("common.ok", defaultValue: "OK")] : buttons
        if let hook = alertHandlerForTesting {
            return hook(title, message, effectiveButtons, style)
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return nil
        }
        return await presentSerializedAlert(
            in: hostWindow,
            title: title,
            message: message,
            buttons: effectiveButtons,
            style: style,
            destructiveButtonIndices: destructiveButtonIndices,
            accessoryViewProvider: accessoryViewProvider
        )
    }

    private static func presentSerializedAlert(
        in hostWindow: NSWindow,
        title: String,
        message: String,
        buttons: [String],
        style: NSAlert.Style,
        destructiveButtonIndices: Set<Int> = [],
        accessoryViewProvider: (@MainActor (NSAlert) -> NSView?)? = nil
    ) async -> NSApplication.ModalResponse {
        await withSerializedSheetPresentation(for: hostWindow) {
            let alert = NSAlert()
            alert.alertStyle = style
            alert.messageText = title
            alert.informativeText = message
            for (index, buttonTitle) in buttons.enumerated() {
                let button = alert.addButton(withTitle: buttonTitle)
                if index == 0 {
                    button.keyEquivalent = "\r"
                }
                if destructiveButtonIndices.contains(index) {
                    button.hasDestructiveAction = true
                }
            }
            if let accessoryView = accessoryViewProvider?(alert) {
                if let responsiveAccessory = accessoryView as? any TextScaleResponsive {
                    responsiveAccessory.applyTextScale()
                }
                alert.accessoryView = accessoryView
                alert.layout()
            }
            alert.window.appearance = AppState.shared.resolvedTheme.appearance

            return await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: hostWindow) { response in
                    alert.window.orderOut(nil)
                    continuation.resume(returning: response)
                }
            }
        }
    }

    /// 供单元测试注入的打开面板回调钩子（为 `nil` 时走真实窗口 Sheet 或无窗非阻塞面板）。
    public static var openPanelHandlerForTesting: ((_ panel: NSOpenPanel, _ hostWindow: NSWindow?) -> [URL]?)?

    /// 以窗口级非阻塞 Sheet 呈现预配置的 `NSAlert`（例如含自定义 `accessoryView` 的编辑弹窗）。
    public static func presentConfiguredAlert(
        _ alert: NSAlert,
        in window: NSWindow?
    ) async -> NSApplication.ModalResponse {
        alert.window.appearance = AppState.shared.resolvedTheme.appearance
        if let responsiveAccessory = alert.accessoryView as? any TextScaleResponsive {
            responsiveAccessory.applyTextScale()
        }
        if alert.accessoryView != nil {
            alert.layout()
        }
        if let hook = alertHandlerForTesting {
            let titles = alert.buttons.map(\.title)
            if let response = hook(alert.messageText, alert.informativeText, titles, alert.alertStyle) {
                return response
            }
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return .cancel
        }
        return await withSerializedSheetPresentation(for: hostWindow) {
            await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: hostWindow) { response in
                    alert.window.orderOut(nil)
                    continuation.resume(returning: response)
                }
            }
        }
    }

    /// 供单元测试注入的保存面板回调钩子（为 `nil` 时走真实窗口 Sheet 或无窗非阻塞面板）。
    public static var savePanelHandlerForTesting: ((_ panel: NSSavePanel, _ hostWindow: NSWindow?) -> URL?)?

    private static var activeSheetWindows: Set<ObjectIdentifier> = []
    private static var pendingSheetWaiters: [ObjectIdentifier: [CheckedContinuation<Void, Never>]] = [:]

    /// 以窗口级确认 Sheet 请求用户确认，不阻塞其他 Gotoo 窗口。
    public static func confirm(
        in window: NSWindow?,
        title: String,
        message: String,
        confirmTitle: String = GotooL10n.text("common.ok", defaultValue: "OK"),
        cancelTitle: String = GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: NSAlert.Style = .warning,
        isDestructive: Bool = false
    ) async -> Bool {
        if let hook = confirmHandlerForTesting {
            return hook(title, message, confirmTitle, cancelTitle, style, isDestructive)
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return false
        }
        return await withSerializedSheetPresentation(for: hostWindow) {
            let alert = NSAlert()
            alert.alertStyle = style
            alert.messageText = title
            alert.informativeText = message
            let confirmButton = alert.addButton(withTitle: confirmTitle)
            confirmButton.keyEquivalent = "\r"
            if isDestructive {
                confirmButton.hasDestructiveAction = true
            }
            let cancelButton = alert.addButton(withTitle: cancelTitle)
            cancelButton.keyEquivalent = "\u{1b}"
            alert.window.appearance = AppState.shared.resolvedTheme.appearance

            return await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: hostWindow) { response in
                    alert.window.orderOut(nil)
                    continuation.resume(returning: response == .alertFirstButtonReturn)
                }
            }
        }
    }

    /// 以窗口级三选一 Sheet 请求用户选择保存、放弃更改或取消。
    public static func chooseSaveDiscardCancel(
        in window: NSWindow?,
        title: String,
        message: String,
        saveTitle: String = GotooL10n.text("common.save", defaultValue: "Save"),
        discardTitle: String = GotooL10n.text("common.discardChanges", defaultValue: "Discard Changes"),
        cancelTitle: String = GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: NSAlert.Style = .warning
    ) async -> SaveDiscardCancelChoice {
        if let hook = saveDiscardCancelHandlerForTesting {
            return hook(title, message, saveTitle, discardTitle, cancelTitle)
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return .cancel
        }
        return await withSerializedSheetPresentation(for: hostWindow) {
            let alert = NSAlert()
            alert.alertStyle = style
            alert.messageText = title
            alert.informativeText = message

            let saveButton = alert.addButton(withTitle: saveTitle)
            saveButton.keyEquivalent = "\r"

            let cancelButton = alert.addButton(withTitle: cancelTitle)
            cancelButton.keyEquivalent = "\u{1b}"

            let discardButton = alert.addButton(withTitle: discardTitle)
            discardButton.hasDestructiveAction = true

            alert.window.appearance = AppState.shared.resolvedTheme.appearance

            return await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: hostWindow) { response in
                    alert.window.orderOut(nil)
                    switch response {
                    case .alertFirstButtonReturn:
                        continuation.resume(returning: .save)
                    case .alertThirdButtonReturn:
                        continuation.resume(returning: .discard)
                    default:
                        continuation.resume(returning: .cancel)
                    }
                }
            }
        }
    }

    /// 以 Gotoo 主题化文本输入 Sheet（`GotooCapsuleTextField` + `GotooPillButton`）请求用户输入文本。
    public static func promptText(
        in window: NSWindow?,
        title: String,
        message: String,
        initialValue: String = "",
        placeholder: String? = nil,
        confirmTitle: String = GotooL10n.text("common.ok", defaultValue: "OK"),
        cancelTitle: String = GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        allowEmpty: Bool = false
    ) async -> String? {
        if let hook = promptTextHandlerForTesting {
            let raw = hook(title, message, initialValue, placeholder, confirmTitle, cancelTitle)
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !allowEmpty && trimmed.isEmpty { return nil }
            return trimmed
        }
        guard let hostWindow = resolveHostWindow(preferred: window) else {
            return nil
        }
        let controller = TextPromptSheetController(
            title: title,
            message: message,
            initialValue: initialValue,
            placeholder: placeholder,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            allowEmpty: allowEmpty
        )
        guard let sheetWindow = controller.window else { return nil }
        let response = await presentCustomSheet(sheetWindow, in: hostWindow)
        guard response == .OK else { return nil }
        let trimmed = controller.submittedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !allowEmpty && trimmed.isEmpty { return nil }
        return trimmed
    }

    /// 以窗口级非阻塞 Sheet（无可见窗口时回退为非阻塞 `begin(completionHandler:)`）呈现 `NSOpenPanel`。
    public static func presentOpenPanel(
        _ panel: NSOpenPanel,
        in window: NSWindow?
    ) async -> [URL]? {
        panel.appearance = AppState.shared.resolvedTheme.appearance
        let hostWindow = resolveHostWindow(preferred: window)
        if let hook = openPanelHandlerForTesting {
            guard let urls = hook(panel, hostWindow), !urls.isEmpty else { return nil }
            return urls
        }
        guard let hostWindow else {
            return await withCheckedContinuation { continuation in
                panel.begin { response in
                    panel.orderOut(nil)
                    let selected = response == .OK && !panel.urls.isEmpty ? panel.urls : nil
                    continuation.resume(returning: selected)
                }
            }
        }
        return await withSerializedSheetPresentation(for: hostWindow) {
            await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: hostWindow) { response in
                    panel.orderOut(nil)
                    let selected = response == .OK && !panel.urls.isEmpty ? panel.urls : nil
                    continuation.resume(returning: selected)
                }
            }
        }
    }

    /// 便捷方法：呈现单选 `NSOpenPanel`，确认时返回首个选中 URL，取消时返回 `nil`。
    public static func presentSingleOpenPanel(
        _ panel: NSOpenPanel,
        in window: NSWindow?
    ) async -> URL? {
        guard let urls = await presentOpenPanel(panel, in: window) else { return nil }
        return urls.first
    }

    /// 以窗口级非阻塞 Sheet（无可见窗口时回退为非阻塞 `begin(completionHandler:)`）呈现 `NSSavePanel`。
    public static func presentSavePanel(
        _ panel: NSSavePanel,
        in window: NSWindow?
    ) async -> URL? {
        panel.appearance = AppState.shared.resolvedTheme.appearance
        let hostWindow = resolveHostWindow(preferred: window)
        if let hook = savePanelHandlerForTesting {
            return hook(panel, hostWindow)
        }
        guard let hostWindow else {
            return await withCheckedContinuation { continuation in
                panel.begin { response in
                    panel.orderOut(nil)
                    continuation.resume(returning: response == .OK ? panel.url : nil)
                }
            }
        }
        return await withSerializedSheetPresentation(for: hostWindow) {
            await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: hostWindow) { response in
                    panel.orderOut(nil)
                    continuation.resume(returning: response == .OK ? panel.url : nil)
                }
            }
        }
    }

    /// 以窗口级自定义 Sheet 呈现任意 `NSWindow`（自动同步主题外观），不阻塞其他窗口。
    public static func presentCustomSheet(
        _ sheetWindow: NSWindow,
        in hostWindow: NSWindow?
    ) async -> NSApplication.ModalResponse {
        guard let target = resolveHostWindow(preferred: hostWindow) else {
            return .cancel
        }
        return await withSerializedSheetPresentation(for: target) {
            sheetWindow.appearance = AppState.shared.resolvedTheme.appearance
            if let accessible = sheetWindow.windowController as? GotooAccessibleWindowController {
                accessible.rebuildKeyViewLoop()
            }
            return await withCheckedContinuation { continuation in
                target.beginSheet(sheetWindow) { response in
                    sheetWindow.orderOut(nil)
                    continuation.resume(returning: response)
                }
                if let accessible = sheetWindow.windowController as? GotooAccessibleWindowController,
                    let initialResponder = accessible.preferredInitialFirstResponder()
                {
                    sheetWindow.makeFirstResponder(initialResponder)
                }
            }
        }
    }

    /// 结束当前已附加到宿主窗口的自定义 Sheet。
    public static func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        if let parent = sheetWindow.sheetParent {
            parent.endSheet(sheetWindow, returnCode: returnCode)
        } else {
            sheetWindow.orderOut(nil)
        }
    }

    internal static func withSerializedSheetPresentation<T>(
        for hostWindow: NSWindow,
        operation: () async -> T
    ) async -> T {
        let key = ObjectIdentifier(hostWindow)
        if activeSheetWindows.contains(key) {
            await withCheckedContinuation { continuation in
                pendingSheetWaiters[key, default: []].append(continuation)
            }
        }
        activeSheetWindows.insert(key)
        defer {
            if var waiters = pendingSheetWaiters[key], !waiters.isEmpty {
                let next = waiters.removeFirst()
                if waiters.isEmpty {
                    pendingSheetWaiters.removeValue(forKey: key)
                } else {
                    pendingSheetWaiters[key] = waiters
                }
                next.resume()
            } else {
                activeSheetWindows.remove(key)
            }
        }
        return await operation()
    }

    private static func resolveHostWindow(preferred: NSWindow?) -> NSWindow? {
        if suppressHostWindowLookupForTesting { return nil }
        if let preferred, preferred.isVisible { return preferred }
        if let key = NSApp?.keyWindow, key.isVisible { return key }
        if let main = NSApp?.mainWindow, main.isVisible { return main }
        return NSApp?.windows.first(where: { $0.isVisible && $0.canBecomeMain })
    }
}

/// 主题化单行文本输入 Sheet（供 `WindowSheetCoordinator.promptText` 与单元测试验证）。
@MainActor
public final class TextPromptSheetController: GotooAccessibleWindowController {

    public let titleLabel = NSTextField(labelWithString: "")
    public let messageLabel = NSTextField(wrappingLabelWithString: "")
    public let inputField = GotooCapsuleTextField(frame: .zero)
    public let cancelButton: GotooPillButton
    public let confirmButton: GotooPillButton

    public private(set) var submittedText: String?
    private let allowEmpty: Bool
    private var didFinish = false

    public init(
        title: String,
        message: String,
        initialValue: String = "",
        placeholder: String? = nil,
        confirmTitle: String = GotooL10n.text("common.ok", defaultValue: "OK"),
        cancelTitle: String = GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        allowEmpty: Bool = false
    ) {
        self.allowEmpty = allowEmpty
        self.cancelButton = GotooPillButton(title: cancelTitle, style: .neutral)
        self.confirmButton = GotooPillButton(title: confirmTitle, style: .accent)

        let hasMessage = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let sheetHeight: CGFloat = hasMessage ? 186 : 148
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: sheetHeight),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI(
            title: title,
            message: message,
            initialValue: initialValue,
            placeholder: placeholder
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(
        title: String,
        message: String,
        initialValue: String,
        placeholder: String?
    ) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let pad: CGFloat = 20
        let contentW = content.bounds.width - pad * 2
        let hasMessage = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        titleLabel.stringValue = title
        titleLabel.font = DesignTokens.fontTitle(14)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: pad, y: content.bounds.height - 42, width: contentW, height: 22)
        content.addSubview(titleLabel)

        let inputY: CGFloat
        if hasMessage {
            messageLabel.stringValue = message
            messageLabel.font = DesignTokens.fontSmall(12)
            messageLabel.textColor = theme.inkSecondary
            messageLabel.maximumNumberOfLines = 2
            messageLabel.frame = NSRect(x: pad, y: content.bounds.height - 84, width: contentW, height: 34)
            content.addSubview(messageLabel)
            inputY = 62
        } else {
            messageLabel.isHidden = true
            inputY = 62
        }

        inputField.stringValue = initialValue
        inputField.placeholderString = placeholder ?? message
        inputField.font = DesignTokens.fontBody(13)
        inputField.frame = NSRect(x: pad, y: inputY, width: contentW, height: 30)
        inputField.applyTheme()
        inputField.onTextChanged = { [weak self] _ in
            self?.updateConfirmEnabled()
        }
        inputField.onSubmit = { [weak self] _ in
            self?.confirmAction()
        }
        GotooAccessibilityHelpers.associateLabel(titleLabel, with: inputField, fallbackLabel: title)
        if hasMessage {
            inputField.setAccessibilityHelp(message)
        }
        content.addSubview(inputField)

        confirmButton.target = self
        confirmButton.action = #selector(confirmAction)
        confirmButton.keyEquivalent = "\r"
        let confirmW = max(84, ceil(confirmButton.intrinsicContentSize.width) + 12)
        confirmButton.frame = NSRect(x: content.bounds.width - pad - confirmW, y: 18, width: confirmW, height: 28)
        content.addSubview(confirmButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        let cancelW = max(76, ceil(cancelButton.intrinsicContentSize.width) + 12)
        cancelButton.frame = NSRect(x: confirmButton.frame.minX - 10 - cancelW, y: 18, width: cancelW, height: 28)
        content.addSubview(cancelButton)

        updateConfirmEnabled()
        rebuildKeyViewLoop()

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            win.makeFirstResponder(self.inputField.textField)
            self.inputField.textField.currentEditor()?.selectAll(nil)
        }
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        inputField.textField
    }

    private func updateConfirmEnabled() {
        let trimmed = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldEnable = allowEmpty || !trimmed.isEmpty
        if confirmButton.isEnabled != shouldEnable {
            confirmButton.isEnabled = shouldEnable
            rebuildKeyViewLoop()
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    @objc public func confirmAction() {
        guard !didFinish else { return }
        let trimmed = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !trimmed.isEmpty else { return }
        didFinish = true
        submittedText = trimmed
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        submittedText = nil
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
