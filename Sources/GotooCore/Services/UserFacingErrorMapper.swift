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

        if let pluginError = error as? PluginValidationError {
            return mapPluginValidationError(pluginError, action: action)
        }

        if let bridgeError = error as? PluginBridgeError {
            return mapPluginBridgeError(bridgeError, action: action)
        }

        if let presetError = error as? SyncPresetPersistenceError {
            if let underlying = presetError.underlyingError {
                return UserFacingErrorCore.map(underlying, action: action)
            }
            return UserFacingError(
                message: applyActionPrefix(presetError.localizedDescription, action: action),
                recoverySuggestion: nil,
                technicalDetail: nil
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
        let trimmedDetail = mapped.technicalDetail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detailText = (trimmedDetail?.isEmpty == false) ? trimmedDetail : nil
        let okTitle = GotooL10n.text("common.ok", defaultValue: "OK")

        if WindowSheetCoordinator.alertHandlerForTesting == nil,
            !WindowSheetCoordinator.hasVisibleHostWindow(preferred: window)
        {
            AppState.shared.setStatus(mapped.inlineSummary, severity: .error)
            return
        }

        Task { @MainActor in
            let response = await WindowSheetCoordinator.presentAlert(
                in: window,
                title: title,
                message: mapped.alertInformativeText,
                buttons: [okTitle],
                style: style,
                accessoryViewProvider: detailText.map { detail in
                    { @MainActor alert in
                        TechnicalDetailDisclosureView(detailText: detail, alert: alert)
                    }
                }
            )
            if response == nil {
                AppState.shared.setStatus(mapped.inlineSummary, severity: .error)
            }
        }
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

    private static func mapPluginValidationError(_ error: PluginValidationError, action: String?) -> UserFacingError {
        switch error {
        case .manifestNotFound(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.manifestNotFound.message", defaultValue: "The plugin package is missing manifest.json"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.manifestNotFound.recovery",
                    defaultValue: "Select a valid Gotoo plugin folder or .zip archive that contains manifest.json at its root."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .manifestDecodeFailed(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text(
                        "errorMapper.plugin.manifestDecodeFailed.message",
                        defaultValue: "The plugin manifest (manifest.json) is invalid or unreadable"
                    ),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.manifestDecodeFailed.recovery",
                    defaultValue: "Verify that manifest.json is valid UTF-8 JSON matching the Gotoo plugin format, or reinstall the plugin."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .unsupportedSchemaVersion(let version):
            return UserFacingError(
                message: applyActionPrefix(
                    String(
                        format: GotooL10n.text(
                            "errorMapper.plugin.unsupportedSchema.message",
                            defaultValue: "This plugin uses an unsupported manifest version (%lld)"
                        ),
                        Int64(version)
                    ),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.unsupportedSchema.recovery",
                    defaultValue: "Update Gotoo or install a version of this plugin compatible with schema version 1."
                ),
                technicalDetail: "schemaVersion=\(version)"
            )
        case .invalidPluginID(let id):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.invalidID.message", defaultValue: "The plugin identifier is invalid"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.invalidID.recovery",
                    defaultValue: "Use a reverse-domain plugin ID such as com.example.plugin and try again."
                ),
                technicalDetail: id.isEmpty ? nil : id
            )
        case .reservedPluginID(let id):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text(
                        "errorMapper.plugin.reservedID.message",
                        defaultValue: "This plugin uses a reserved built-in or official Gotoo identifier"
                    ),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.reservedID.recovery",
                    defaultValue: "Third-party plugins cannot use built-in IDs or the com.gotoo.* namespace. Use a different plugin ID."
                ),
                technicalDetail: id.isEmpty ? nil : id
            )
        case .pluginAlreadyInstalled(let id):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text(
                        "errorMapper.plugin.alreadyInstalled.message",
                        defaultValue: "A plugin with this identifier is already installed"
                    ),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.alreadyInstalled.recovery",
                    defaultValue: "Confirm replacement when installing, or uninstall the existing plugin first."
                ),
                technicalDetail: id.isEmpty ? nil : id
            )
        case .missingRequiredField(let field):
            return UserFacingError(
                message: applyActionPrefix(
                    String(
                        format: GotooL10n.text(
                            "errorMapper.plugin.missingField.message",
                            defaultValue: "The plugin manifest is missing a required field (%@)"
                        ),
                        field
                    ),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.missingField.recovery",
                    defaultValue: "Contact the plugin author or add the required field to manifest.json."
                ),
                technicalDetail: field.isEmpty ? nil : field
            )
        case .invalidSlotConfiguration(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.invalidSlot.message", defaultValue: "The plugin panel or file association settings are invalid"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.invalidSlot.recovery",
                    defaultValue: "Review the plugin's slot and widget configuration in manifest.json."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .unsafeRelativePath(let path):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.unsafePath.message", defaultValue: "The plugin references an unsafe file path"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.securityBlocked.recovery",
                    defaultValue: "Loading was blocked to protect your system. Verify that the plugin comes from a trusted source."
                ),
                technicalDetail: path.isEmpty ? nil : path
            )
        case .missingReferencedFile(let path):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.missingFile.message", defaultValue: "A file referenced by the plugin is missing"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.missingFile.recovery",
                    defaultValue: "Re-download the complete plugin package and try again."
                ),
                technicalDetail: path.isEmpty ? nil : path
            )
        case .checksumMismatch(let expected, let actual):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.checksumMismatch.message", defaultValue: "The plugin package failed integrity verification"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.checksumMismatch.recovery",
                    defaultValue: "The download may be corrupted or modified. Download the plugin again from a trusted source."
                ),
                technicalDetail: "expected=\(expected), actual=\(actual)"
            )
        case .unsafeArchive(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.unsafeArchive.message", defaultValue: "The plugin archive failed security checks"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.securityBlocked.recovery",
                    defaultValue: "Loading was blocked to protect your system. Verify that the plugin comes from a trusted source."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .symlinkEscape(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.symlinkEscape.message", defaultValue: "The plugin contains an unsafe or broken symbolic link"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.symlinkEscape.recovery",
                    defaultValue: "Loading was blocked for security. Remove external symbolic links from the plugin folder and try again."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .unsupportedPackageFormat(let detail):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.unsupportedFormat.message", defaultValue: "This plugin package format is not supported"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.unsupportedFormat.recovery",
                    defaultValue: "Select an unpacked plugin folder, .gotooplugin bundle, or .zip archive."
                ),
                technicalDetail: detail.isEmpty ? nil : detail
            )
        case .installFailed(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let recovery = GotooL10n.text(
                "errorMapper.plugin.installFailed.recovery",
                defaultValue: "Check folder permissions, available disk space, and archive integrity, then try again."
            )
            if trimmed.isEmpty || UserFacingErrorCore.looksLikeRawSystemError(trimmed) {
                return UserFacingError(
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.plugin.installFailed.message", defaultValue: "Could not install the plugin"),
                        action: action
                    ),
                    recoverySuggestion: recovery,
                    technicalDetail: trimmed.isEmpty ? nil : trimmed
                )
            }
            return UserFacingError(
                message: applyActionPrefix(trimmed, action: action),
                recoverySuggestion: recovery,
                technicalDetail: trimmed
            )
        case .uninstallNotAllowed(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let message =
                (!trimmed.isEmpty && !UserFacingErrorCore.looksLikeRawSystemError(trimmed))
                ? trimmed
                : GotooL10n.text("errorMapper.plugin.uninstallNotAllowed.message", defaultValue: "This plugin cannot be uninstalled here")
            return UserFacingError(
                message: applyActionPrefix(message, action: action),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.uninstallNotAllowed.recovery",
                    defaultValue: "Built-in plugins cannot be removed; remove local developer plugins from Developer settings."
                ),
                technicalDetail: nil
            )
        case .pluginNotFound(let id):
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.plugin.notFound.message", defaultValue: "The specified plugin could not be found"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.plugin.notFound.recovery",
                    defaultValue: "Reload the plugin list and try again."
                ),
                technicalDetail: id.isEmpty ? nil : id
            )
        case .ioError(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let recovery = GotooL10n.text(
                "errorMapper.plugin.ioError.recovery",
                defaultValue: "Check folder permissions and available disk space, then try again."
            )
            if trimmed.isEmpty || UserFacingErrorCore.looksLikeRawSystemError(trimmed) {
                return UserFacingError(
                    message: applyActionPrefix(
                        GotooL10n.text("errorMapper.plugin.ioError.message", defaultValue: "Could not read or write plugin files"),
                        action: action
                    ),
                    recoverySuggestion: recovery,
                    technicalDetail: trimmed.isEmpty ? nil : trimmed
                )
            }
            return UserFacingError(
                message: applyActionPrefix(trimmed, action: action),
                recoverySuggestion: recovery,
                technicalDetail: trimmed
            )
        }
    }

    private static func mapPluginBridgeError(_ error: PluginBridgeError, action: String?) -> UserFacingError {
        let trimmed = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let technical = trimmed.isEmpty ? error.code : "\(error.code): \(trimmed)"
        let isRaw = trimmed.isEmpty || UserFacingErrorCore.looksLikeRawSystemError(trimmed)

        switch error.code {
        case "io_error":
            let recovery = GotooL10n.text(
                "errorMapper.plugin.ioError.recovery",
                defaultValue: "Check folder permissions and available disk space, then try again."
            )
            let message =
                isRaw
                ? GotooL10n.text("errorMapper.pluginBridge.ioError.message", defaultValue: "Could not read or write plugin data")
                : trimmed
            return UserFacingError(
                message: applyActionPrefix(message, action: action),
                recoverySuggestion: recovery,
                technicalDetail: technical
            )
        case "permission_denied":
            let message =
                isRaw
                ? GotooL10n.text("errorMapper.pluginBridge.permissionDenied.message", defaultValue: "This plugin does not have permission for that action")
                : trimmed
            return UserFacingError(
                message: applyActionPrefix(message, action: action),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.permissionDenied.recovery",
                    defaultValue: "Review the plugin's declared permissions in manifest.json."
                ),
                technicalDetail: technical
            )
        case "storage_limit_exceeded":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.storageLimit.message", defaultValue: "Plugin local storage has reached its 4 MB limit"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.storageLimit.recovery",
                    defaultValue: "Remove older saved data in this plugin and try again."
                ),
                technicalDetail: technical
            )
        case "file_too_large":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.fileTooLarge.message", defaultValue: "The file content exceeds the 10 MB save limit"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.fileTooLarge.recovery",
                    defaultValue: "Reduce the document size and try saving again."
                ),
                technicalDetail: technical
            )
        case "file_exists":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.fileExists.message", defaultValue: "A file with the same name already exists"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.fileExists.recovery",
                    defaultValue: "Choose a different file name or folder and try again."
                ),
                technicalDetail: technical
            )
        case "overwrite_not_authorized":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.overwriteDenied.message", defaultValue: "Saving over this file is not authorized"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.overwriteDenied.recovery",
                    defaultValue: "Save as a new file instead, or reopen the file from Gotoo first."
                ),
                technicalDetail: technical
            )
        case "unsafe_path":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.unsafePath.message", defaultValue: "The selected location is protected and cannot be modified"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.unsafePath.recovery",
                    defaultValue: "Choose a regular user folder such as Documents or Desktop and try again."
                ),
                technicalDetail: technical
            )
        case "host_unavailable":
            return UserFacingError(
                message: applyActionPrefix(
                    GotooL10n.text("errorMapper.pluginBridge.hostUnavailable.message", defaultValue: "The host window is currently unavailable"),
                    action: action
                ),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.hostUnavailable.recovery",
                    defaultValue: "Focus a Gotoo window and try again."
                ),
                technicalDetail: technical
            )
        default:
            let message =
                isRaw
                ? GotooL10n.text("errorMapper.pluginBridge.generic.message", defaultValue: "The plugin action could not be completed")
                : trimmed
            return UserFacingError(
                message: applyActionPrefix(message, action: action),
                recoverySuggestion: GotooL10n.text(
                    "errorMapper.pluginBridge.generic.recovery",
                    defaultValue: "Please try again, or reload the plugin if the issue persists."
                ),
                technicalDetail: technical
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

        toggleButton.bezelStyle = .badge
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
