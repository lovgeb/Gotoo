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
                message: action.map {
                    String(format: GotooL10n.text("errorMapper.format.actionFailed", defaultValue: "%@ failed"), $0)
                } ?? GotooL10n.text("errorMapper.fallback.operationIncomplete", defaultValue: "The operation could not be completed"),
                recoverySuggestion: fileOp.recoverySuggestion
                    ?? GotooL10n.text(
                        "errorMapper.fallback.retryOrInspectDetails",
                        defaultValue: "Please try again later, or expand Technical Details to see the cause."
                    ),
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
            let ejectRecovery = GotooL10n.text(
                "errorMapper.diskImage.recovery",
                defaultValue: "Make sure the disk image is not in use by Finder or another app, then try again."
            )
            if !trimmed.isEmpty, !UserFacingErrorCore.looksLikeRawSystemError(trimmed) {
                return UserFacingError(
                    message: applyActionPrefix(trimmed, action: action),
                    recoverySuggestion: ejectRecovery,
                    technicalDetail: trimmed
                )
            }
            return UserFacingError(
                message: action.map {
                    String(format: GotooL10n.text("errorMapper.format.actionFailed", defaultValue: "%@ failed"), $0)
                } ?? GotooL10n.text("errorMapper.diskImage.failed", defaultValue: "Could not complete the disk operation"),
                recoverySuggestion: ejectRecovery,
                technicalDetail: trimmed.isEmpty ? nil : trimmed
            )
        }

        if let journalError = error as? TransactionJournal.JournalError {
            let journalRecovery = GotooL10n.text(
                "errorMapper.journal.recovery",
                defaultValue: "Check that the related files still exist and are not in use."
            )
            if !UserFacingErrorCore.looksLikeRawSystemError(journalError.message) {
                return UserFacingError(
                    message: applyActionPrefix(journalError.message, action: action),
                    recoverySuggestion: journalRecovery,
                    technicalDetail: nil
                )
            }
            return UserFacingError(
                message: action.map {
                    String(format: GotooL10n.text("errorMapper.format.actionFailed", defaultValue: "%@ failed"), $0)
                } ?? GotooL10n.text("errorMapper.journal.undoFailed", defaultValue: "The undo operation could not be completed"),
                recoverySuggestion: journalRecovery,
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
        alert.addButton(withTitle: GotooL10n.text("common.ok", defaultValue: "OK"))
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
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.installer.busy.message", defaultValue: "The disk image or app is currently in use by another program"),
                        action: action
                    ),
                    recoverySuggestion: GotooL10n.text(
                        "errorMapper.installer.busy.recovery",
                        defaultValue: "Close related windows or running apps and try again."
                    ),
                    technicalDetail: technical
                )
            }
            if lower.contains("permission denied") || lower.contains("operation not permitted") {
                return UserFacingError(
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.installer.permission.message", defaultValue: "Insufficient permissions to complete installation"),
                        action: action
                    ),
                    recoverySuggestion: GotooL10n.text(
                        "errorMapper.installer.permission.recovery",
                        defaultValue: "Verify that your account has write permission to the Applications folder and try again."
                    ),
                    technicalDetail: technical
                )
            }
            if lower.contains("no space left") {
                return UserFacingError(
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.installer.noSpace.message", defaultValue: "Not enough free disk space"),
                        action: action
                    ),
                    recoverySuggestion: GotooL10n.text(
                        "errorMapper.installer.noSpace.recovery",
                        defaultValue: "Free up some storage space and retry the installation."
                    ),
                    technicalDetail: technical
                )
            }
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.installer.commandFailed.message", defaultValue: "A system step during installation could not be completed"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.installer.commandFailed.recovery",
                    defaultValue: "Verify that the installer package is intact and retry, or expand Technical Details to see the cause."
                ),
                technicalDetail: technical
            )
        case .invalidMountPlist(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.installer.invalidMount.message", defaultValue: "Could not read disk image contents"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.installer.invalidMount.recovery",
                    defaultValue: "The installer package may be damaged or in an unsupported format. Download it again and retry."
                ),
                technicalDetail: detail
            )
        case .unsafeArchive(let detail):
            return UserFacingError(
                message: applyActionPrefix(detail, action: action),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.installer.unsafeArchive.recovery",
                    defaultValue: "Extraction was blocked to protect your system. Verify that the package comes from a trusted source."
                ),
                technicalDetail: detail
            )
        case .fileSystemError(let detail):
            let fsRecovery = GotooL10n.text(
                "errorMapper.installer.fileSystem.recovery",
                defaultValue: "Check destination folder permissions and available disk space, then try again."
            )
            if UserFacingErrorCore.looksLikeRawSystemError(detail) {
                return UserFacingError(
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.installer.fileSystem.message", defaultValue: "Failed to write to or access the destination folder"),
                        action: action
                    ),
                    recoverySuggestion: fsRecovery,
                    technicalDetail: detail
                )
            }
            return UserFacingError(
                message: applyActionPrefix(detail, action: action),
                recoverySuggestion: fsRecovery,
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
        return String(
            format: GotooL10n.text("errorMapper.format.actionFailedReason", defaultValue: "%@ failed: %@"),
            action,
            message
        )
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
        self.toggleButton = NSButton(
            title: GotooL10n.text("errorMapper.button.showTechnicalDetails", defaultValue: "Show Technical Details"),
            target: nil,
            action: nil
        )
        self.scrollView = NSScrollView(frame: .zero)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.collapsedHeight))

        toggleButton.bezelStyle = .inline
        toggleButton.isBordered = false
        toggleButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        toggleButton.contentTintColor = .secondaryLabelColor
        toggleButton.alignment = .left
        toggleButton.target = self
        toggleButton.action = #selector(toggleExpanded)
        toggleButton.frame = NSRect(x: 0, y: 2, width: Self.panelWidth, height: 20)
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
        toggleButton.title =
            isExpanded
            ? GotooL10n.text("errorMapper.button.hideTechnicalDetails", defaultValue: "Hide Technical Details")
            : GotooL10n.text("errorMapper.button.showTechnicalDetails", defaultValue: "Show Technical Details")
        scrollView.isHidden = !isExpanded
        let newHeight = isExpanded ? Self.expandedHeight : Self.collapsedHeight
        frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: newHeight)
        toggleButton.frame = NSRect(x: 0, y: newHeight - 22, width: Self.panelWidth, height: 20)
        scrollView.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 92)
        alert?.layout()
    }
}
