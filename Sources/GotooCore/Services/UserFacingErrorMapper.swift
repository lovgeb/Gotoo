import AppKit
import Foundation
import GotooAI

/// 集中式用户可读错误映射与展示服务：将 `CocoaError`、`POSIXError`、`URLError` 及业务错误
/// 转换为通俗中文说明、下一步恢复建议与可展开的技术详情。
public enum UserFacingErrorMapper {

    public static func map(_ error: Error, action: String? = nil) -> UserFacingError {
        if let fileOp = error as? FileOpError {
            if !UserFacingErrorCore.looksLikeRawSystemError(fileOp.message) {
                let msg = applyActionPrefix(fileOp.message, action: action)
                return UserFacingError(
                    message: msg,
                    recoverySuggestion: fileOp.recoverySuggestion,
                    technicalDetail: fileOp.technicalDetail
                )
            }
            return UserFacingError(
                message: action.map { "\($0)失败" } ?? "操作未能完成",
                recoverySuggestion: fileOp.recoverySuggestion ?? "请稍后重试，或展开技术详情查看具体原因。",
                technicalDetail: fileOp.technicalDetail ?? fileOp.message
            )
        }

        if let installerError = error as? AppInstallerError {
            return mapAppInstallerError(installerError, action: action)
        }

        if let ejectError = error as? DiskImageEjectError,
            case .commandFailed(let rawDetail) = ejectError
        {
            let trimmed = rawDetail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !UserFacingErrorCore.looksLikeRawSystemError(trimmed) {
                return UserFacingError(
                    message: applyActionPrefix(trimmed, action: action),
                    recoverySuggestion: "请确认磁盘映像未被访达或其他应用占用后重试。",
                    technicalDetail: trimmed
                )
            }
            return UserFacingError(
                message: action.map { "\($0)失败" } ?? "未能执行磁盘操作",
                recoverySuggestion: "请确认磁盘映像未被访达或其他应用占用后重试。",
                technicalDetail: trimmed.isEmpty ? nil : trimmed
            )
        }

        if let journalError = error as? TransactionJournal.JournalError {
            if !UserFacingErrorCore.looksLikeRawSystemError(journalError.message) {
                return UserFacingError(
                    message: applyActionPrefix(journalError.message, action: action),
                    recoverySuggestion: "请检查相关文件是否仍存在且未被占用。",
                    technicalDetail: nil
                )
            }
            return UserFacingError(
                message: action.map { "\($0)失败" } ?? "撤回操作未能完成",
                recoverySuggestion: "请检查相关文件是否仍存在且未被占用。",
                technicalDetail: journalError.message
            )
        }

        return UserFacingErrorCore.map(error, action: action)
    }

    public static func fileOpError(from error: Error, action: String? = nil) -> FileOpError {
        let mapped = map(error, action: action)
        return FileOpError(
            message: mapped.message,
            recoverySuggestion: mapped.recoverySuggestion,
            technicalDetail: mapped.technicalDetail
        )
    }

    public static func mapPOSIXCode(_ code: Int32, action: String? = nil) -> UserFacingError {
        UserFacingErrorCore.mapPOSIXCode(code, action: action)
    }

    /// 统一以窗口级 Sheet 非阻塞展示错误说明、恢复建议，并在存在技术详情时提供可折叠诊断区；若当前无可见宿主窗口则退化为状态栏错误提示。
    @MainActor
    public static func presentAlert(
        title: String,
        error: FileOpError,
        style: NSAlert.Style = .warning,
        for window: NSWindow? = nil
    ) {
        let mapped = map(error)
        presentAlert(title: title, mapped: mapped, style: style, for: window)
    }

    @MainActor
    public static func presentAlert(
        title: String,
        error: Error,
        action: String? = nil,
        style: NSAlert.Style = .warning,
        for window: NSWindow? = nil
    ) {
        let mapped = map(error, action: action)
        presentAlert(title: title, mapped: mapped, style: style, for: window)
    }

    @MainActor
    public static func presentAlert(
        title: String,
        mapped: UserFacingError,
        style: NSAlert.Style = .warning,
        for window: NSWindow? = nil
    ) {
        guard
            let hostWindow = window
                ?? NSApp?.keyWindow
                ?? NSApp?.mainWindow
                ?? NSApp?.windows.first(where: { $0.isVisible && !$0.isSheet && $0.attachedSheet == nil })
        else {
            AppState.shared.setStatus(mapped.inlineSummary, severity: .error)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = mapped.alertInformativeText
        alert.addButton(withTitle: "好")
        if let detail = mapped.technicalDetail?.trimmingCharacters(in: .whitespacesAndNewlines),
            !detail.isEmpty
        {
            alert.accessoryView = TechnicalDetailDisclosureView(detailText: detail, alert: alert)
        }
        alert.window.appearance = AppState.shared.resolvedTheme.appearance
        alert.beginSheetModal(for: hostWindow) { _ in }
    }

    // MARK: - Private Helpers

    private static func mapAppInstallerError(_ error: AppInstallerError, action: String?) -> UserFacingError {
        switch error {
        case .commandFailed(let command, let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let technical = trimmed.isEmpty ? "\(command) exited with status \(status)" : "\(command) (status \(status)): \(trimmed)"
            let lower = trimmed.lowercased()
            if lower.contains("resource busy") || lower.contains("busy") {
                return UserFacingError(
                    message: applyActionPrefix("磁盘镜像或应用正在被其他程序占用", action: action),
                    recoverySuggestion: "请关闭相关窗口或正在运行的应用后重试。",
                    technicalDetail: technical
                )
            }
            if lower.contains("permission denied") || lower.contains("operation not permitted") {
                return UserFacingError(
                    message: applyActionPrefix("没有足够的权限完成安装步骤", action: action),
                    recoverySuggestion: "请确认当前账号对「应用程序」目录有写入权限后重试。",
                    technicalDetail: technical
                )
            }
            if lower.contains("no space left") {
                return UserFacingError(
                    message: applyActionPrefix("磁盘可用空间不足", action: action),
                    recoverySuggestion: "请释放部分存储空间后再重试安装。",
                    technicalDetail: technical
                )
            }
            return UserFacingError(
                message: applyActionPrefix("安装过程中的系统步骤未能完成", action: action),
                recoverySuggestion: "请确认安装包完整无损并重试，或展开技术详情查看原因。",
                technicalDetail: technical
            )
        case .invalidMountPlist(let detail):
            return UserFacingError(
                message: applyActionPrefix("未能读取磁盘镜像内容", action: action),
                recoverySuggestion: "该安装包可能已损坏或格式不受支持，请重新下载后再试。",
                technicalDetail: detail
            )
        case .unsafeArchive(let detail):
            return UserFacingError(
                message: applyActionPrefix(detail, action: action),
                recoverySuggestion: "为保护系统安全，已阻止此次解压，请确认安装包来源可信。",
                technicalDetail: detail
            )
        case .fileSystemError(let detail):
            if UserFacingErrorCore.looksLikeRawSystemError(detail) {
                return UserFacingError(
                    message: applyActionPrefix("写入或访问目标目录失败", action: action),
                    recoverySuggestion: "请检查目标文件夹权限与可用空间后重试。",
                    technicalDetail: detail
                )
            }
            return UserFacingError(
                message: applyActionPrefix(detail, action: action),
                recoverySuggestion: "请检查目标文件夹权限与可用空间后重试。",
                technicalDetail: nil
            )
        }
    }

    private static func applyActionPrefix(_ message: String, action: String?) -> String {
        guard let action, !action.isEmpty else {
            return message
        }
        if message.hasPrefix(action) {
            return message
        }
        return "\(action)失败：\(message)"
    }
}

/// 弹窗内可折叠的技术详情视图，默认收起以保持主界面简洁。
@MainActor
private final class TechnicalDetailDisclosureView: NSView {
    private let toggleButton: NSButton
    private let scrollView: NSScrollView
    private weak var alert: NSAlert?
    private var isExpanded = false

    private static let collapsedHeight: CGFloat = 24
    private static let expandedHeight: CGFloat = 122
    private static let panelWidth: CGFloat = 340

    init(detailText: String, alert: NSAlert) {
        self.alert = alert
        self.toggleButton = NSButton(title: "查看技术详情", target: nil, action: nil)
        self.scrollView = NSScrollView(frame: .zero)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.collapsedHeight))

        toggleButton.bezelStyle = .inline
        toggleButton.isBordered = false
        toggleButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        toggleButton.contentTintColor = .secondaryLabelColor
        toggleButton.alignment = .left
        toggleButton.target = self
        toggleButton.action = #selector(toggleExpanded)
        toggleButton.frame = NSRect(x: 0, y: 2, width: 140, height: 20)
        addSubview(toggleButton)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: Self.panelWidth - 16, height: 88))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        textView.textColor = .secondaryLabelColor
        textView.string = detailText
        textView.textContainerInset = NSSize(width: 4, height: 4)

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.5)
        scrollView.isHidden = true
        scrollView.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 92)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func toggleExpanded() {
        isExpanded.toggle()
        toggleButton.title = isExpanded ? "隐藏技术详情" : "查看技术详情"
        scrollView.isHidden = !isExpanded
        let newHeight = isExpanded ? Self.expandedHeight : Self.collapsedHeight
        frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: newHeight)
        toggleButton.frame = NSRect(x: 0, y: newHeight - 22, width: 140, height: 20)
        scrollView.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 92)
        alert?.layout()
    }
}
