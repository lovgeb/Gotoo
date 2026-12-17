import Foundation

/// 面向普通用户的可读错误信息，包含通俗原因、下一步建议与可选技术详情。
public struct UserFacingError: Equatable, Sendable {
    public let message: String
    public let recoverySuggestion: String?
    public let technicalDetail: String?

    public init(message: String, recoverySuggestion: String? = nil, technicalDetail: String? = nil) {
        self.message = message
        self.recoverySuggestion = recoverySuggestion
        self.technicalDetail = technicalDetail
    }

    /// 适用于状态栏或单行提示的精简文本。
    public var inlineSummary: String {
        guard let recoverySuggestion, !recoverySuggestion.isEmpty else {
            return message
        }
        return String(
            format: GotooAIL10n.text("error.format.inlineSummary", defaultValue: "%@. %@"),
            message,
            recoverySuggestion
        )
    }

    /// 适用于弹窗正文的易读文本。
    public var alertInformativeText: String {
        guard let recoverySuggestion, !recoverySuggestion.isEmpty else {
            return message
        }
        return String(
            format: GotooAIL10n.text("error.format.alertInformative", defaultValue: "%@\n\nSuggestion: %@"),
            message,
            recoverySuggestion
        )
    }
}

/// Foundation 级通用错误翻译器（不依赖 AppKit），供 `GotooAI` 与 `GotooCore` 共享。
public enum UserFacingErrorCore {

    public static func map(_ error: Error, action: String? = nil) -> UserFacingError {
        let nsError = error as NSError
        let detail = formatTechnicalDetail(for: nsError)

        if let mapped = mapKnownError(error, nsError: nsError, action: action, detail: detail) {
            return mapped
        }

        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
            let mappedUnderlying = mapKnownError(underlying, nsError: underlying, action: action, detail: detail)
        {
            return mappedUnderlying
        }

        let fallbackMessage: String
        if let action, !action.isEmpty {
            fallbackMessage = String(
                format: GotooAIL10n.text("error.fallback.unableToAction", defaultValue: "Unable to %@"),
                action
            )
        } else {
            fallbackMessage = GotooAIL10n.text("error.fallback.operationIncomplete", defaultValue: "The operation could not be completed")
        }
        return UserFacingError(
            message: fallbackMessage,
            recoverySuggestion: GotooAIL10n.text(
                "error.fallback.retryOrInspectDetails",
                defaultValue: "Please try again later, or expand Technical Details to see the cause."
            ),
            technicalDetail: detail
        )
    }

    public static func mapPOSIXCode(_ code: Int32, action: String? = nil) -> UserFacingError {
        if let posixCode = POSIXErrorCode(rawValue: code) {
            return map(POSIXError(posixCode), action: action)
        }
        let message: String
        if let action, !action.isEmpty {
            message = String(
                format: GotooAIL10n.text("error.fallback.unableToAction", defaultValue: "Unable to %@"),
                action
            )
        } else {
            message = GotooAIL10n.text("error.fallback.systemOperationIncomplete", defaultValue: "The system operation could not be completed")
        }
        return UserFacingError(
            message: message,
            recoverySuggestion: GotooAIL10n.text(
                "error.fallback.retryOrCheckTarget",
                defaultValue: "Please try again later or check the target file status."
            ),
            technicalDetail: "NSPOSIXErrorDomain (\(code))"
        )
    }

    /// 判断字符串是否已经包含原始系统错误域或未翻译的底层技术前缀。
    public static func looksLikeRawSystemError(_ text: String) -> Bool {
        let markers = [
            "NSCocoaErrorDomain",
            "NSPOSIXErrorDomain",
            "NSURLErrorDomain",
            "NSOSStatusErrorDomain",
            "kCFErrorDomain",
            "The operation couldn’t be completed",
            "The operation couldn't be completed",
            "Code=",
        ]
        return markers.contains { text.contains($0) }
    }

    // MARK: - Private Mapping

    private static func mapKnownError(
        _ error: Error,
        nsError: NSError,
        action: String?,
        detail: String
    ) -> UserFacingError? {
        if let cocoaError = error as? CocoaError {
            return mapCocoaCode(cocoaError.code, action: action, detail: detail)
        }
        if nsError.domain == NSCocoaErrorDomain {
            return mapCocoaCode(CocoaError.Code(rawValue: nsError.code), action: action, detail: detail)
        }

        if let posixError = error as? POSIXError {
            return mapPOSIXErrorCode(posixError.code, action: action, detail: detail)
        }
        if nsError.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(nsError.code)) {
            return mapPOSIXErrorCode(code, action: action, detail: detail)
        }

        if let urlError = error as? URLError {
            return mapURLCode(urlError.code, action: action, detail: detail)
        }
        if nsError.domain == NSURLErrorDomain {
            return mapURLCode(URLError.Code(rawValue: nsError.code), action: action, detail: detail)
        }

        return nil
    }

    private static func mapCocoaCode(_ code: CocoaError.Code, action: String?, detail: String) -> UserFacingError? {
        switch code {
        case .fileReadNoPermission, .fileWriteNoPermission:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.permissionDenied.message", defaultValue: "You do not have permission to access or modify this item"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.permissionDenied.recovery",
                    defaultValue: "Check read/write permissions in Get Info, or grant Gotoo folder access in System Settings."
                ),
                technicalDetail: detail
            )
        case .fileLocking:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.cocoa.fileLocked.message", defaultValue: "The file is currently locked or in use by another app"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.fileLocked.recovery",
                    defaultValue: "Unlock the item in Get Info or close the app using this file, then try again."
                ),
                technicalDetail: detail
            )
        case .fileWriteVolumeReadOnly:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.volumeReadOnly.message", defaultValue: "The destination volume is read-only and cannot be modified"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.volumeReadOnly.recovery",
                    defaultValue: "Save to a writable local folder, or check write protection and mount permissions on the external drive."
                ),
                technicalDetail: detail
            )
        case .fileWriteOutOfSpace:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.outOfSpace.message", defaultValue: "Not enough free disk space"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.outOfSpace.recovery",
                    defaultValue: "Empty the Trash or free up some storage space, then try again."
                ),
                technicalDetail: detail
            )
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.notFound.message", defaultValue: "The target file or folder could not be found"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.notFound.recovery",
                    defaultValue: "The item may have been moved, renamed, or deleted. Refresh the folder and try again."
                ),
                technicalDetail: detail
            )
        case .fileWriteFileExists:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.fileExists.message", defaultValue: "An item with the same name already exists at the destination"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.fileExists.recovery",
                    defaultValue: "Choose a different name, or select Replace / Keep Both to continue."
                ),
                technicalDetail: detail
            )
        case .fileWriteInvalidFileName, .fileReadInvalidFileName:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.cocoa.invalidFileName.message", defaultValue: "The file name contains unsupported characters or is invalid"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.invalidFileName.recovery",
                    defaultValue: "Remove special characters such as slashes or colons and shorten the name, then try again."
                ),
                technicalDetail: detail
            )
        case .fileReadCorruptFile:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.cocoa.corruptFile.message", defaultValue: "The file is corrupted or in an unrecognized format"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.corruptFile.recovery",
                    defaultValue: "Verify that the file is intact, or download it again before opening."
                ),
                technicalDetail: detail
            )
        case .userCancelled:
            return UserFacingError(
                message: GotooAIL10n.text("error.cancelled.message", defaultValue: "The operation was cancelled"),
                recoverySuggestion: nil,
                technicalDetail: detail
            )
        case .featureUnsupported:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.cocoa.unsupported.message", defaultValue: "This operation is not supported at the current location"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.cocoa.unsupported.recovery",
                    defaultValue: "Move the file to a local folder and try the operation again."
                ),
                technicalDetail: detail
            )
        default:
            return nil
        }
    }

    private static func mapPOSIXErrorCode(_ code: POSIXErrorCode, action: String?, detail: String) -> UserFacingError? {
        switch code {
        case .EACCES, .EPERM:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.permissionDenied.message", defaultValue: "You do not have permission to access or modify this item"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.permissionDenied.recovery",
                    defaultValue: "Check file permissions, or grant Gotoo folder access in System Settings."
                ),
                technicalDetail: detail
            )
        case .EBUSY, .ETXTBSY, .ENOLCK:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.busy.message", defaultValue: "The file or volume is in use by another app"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.busy.recovery",
                    defaultValue: "Close any apps currently using this item and try again."
                ),
                technicalDetail: detail
            )
        case .EROFS:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.volumeReadOnly.message", defaultValue: "The destination volume is read-only and cannot be modified"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.volumeReadOnly.recovery",
                    defaultValue: "Save to a writable local folder, or check write permissions on the external drive."
                ),
                technicalDetail: detail
            )
        case .ENOSPC, .EDQUOT:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.outOfSpace.message", defaultValue: "Not enough free disk space"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.outOfSpace.recovery",
                    defaultValue: "Empty the Trash or free up some storage space, then try again."
                ),
                technicalDetail: detail
            )
        case .ENOENT:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.notFound.message", defaultValue: "The target file or folder could not be found"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.notFound.recovery",
                    defaultValue: "The item may have been moved, renamed, or deleted. Refresh the folder and try again."
                ),
                technicalDetail: detail
            )
        case .EEXIST:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.fileExists.message", defaultValue: "An item with the same name already exists at the destination"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.fileExists.recovery",
                    defaultValue: "Choose a different name and try again."
                ),
                technicalDetail: detail
            )
        case .ENOTEMPTY:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.notEmpty.message", defaultValue: "The folder is not empty and cannot be removed directly"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.notEmpty.recovery",
                    defaultValue: "Empty the items inside the folder first, then try again."
                ),
                technicalDetail: detail
            )
        case .EXDEV:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.crossDevice.message", defaultValue: "Cannot move this item directly across volumes"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.crossDevice.recovery",
                    defaultValue: "Copy the item instead, then delete the original after copying completes."
                ),
                technicalDetail: detail
            )
        case .ECANCELED:
            return UserFacingError(
                message: GotooAIL10n.text("error.cancelled.message", defaultValue: "The operation was cancelled"),
                recoverySuggestion: nil,
                technicalDetail: detail
            )
        case .ENETUNREACH, .ENETDOWN, .EHOSTUNREACH:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.networkUnreachable.message", defaultValue: "Unable to reach the network or target server"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.networkUnreachable.recovery",
                    defaultValue: "Check your network connection and try again."
                ),
                technicalDetail: detail
            )
        case .ECONNREFUSED, .ECONNRESET:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.connectionRefused.message", defaultValue: "The target server refused or closed the connection"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.connectionRefused.recovery",
                    defaultValue: "Verify that the server is running and the host address and port are correct."
                ),
                technicalDetail: detail
            )
        case .ETIMEDOUT:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.posix.timedOut.message", defaultValue: "Connection timed out; the server did not respond in time"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.posix.timedOut.recovery",
                    defaultValue: "Check your network connection or try again later."
                ),
                technicalDetail: detail
            )
        default:
            return nil
        }
    }

    private static func mapURLCode(_ code: URLError.Code, action: String?, detail: String) -> UserFacingError? {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.offline.message", defaultValue: "Not connected to the internet"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.offline.recovery",
                    defaultValue: "Check your Wi-Fi or wired network connection and try again."
                ),
                technicalDetail: detail
            )
        case .networkConnectionLost:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.connectionLost.message", defaultValue: "The network connection was interrupted during transfer"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.connectionLost.recovery",
                    defaultValue: "Make sure your network is stable and try again."
                ),
                technicalDetail: detail
            )
        case .timedOut:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.timedOut.message", defaultValue: "The network request timed out"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.timedOut.recovery",
                    defaultValue: "The server is responding slowly or the network is unstable. Please try again later."
                ),
                technicalDetail: detail
            )
        case .cannotFindHost, .dnsLookupFailed:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.cannotFindHost.message", defaultValue: "Could not resolve or locate the server address"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.cannotFindHost.recovery",
                    defaultValue: "Check the spelling of the server address and your network settings."
                ),
                technicalDetail: detail
            )
        case .cannotConnectToHost:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.cannotConnect.message", defaultValue: "Unable to connect to the target server"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.cannotConnect.recovery",
                    defaultValue: "Confirm that the server is online, the port is open, and no firewall is blocking the connection."
                ),
                technicalDetail: detail
            )
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.secureConnectionFailed.message", defaultValue: "Could not establish a secure connection to the server"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.secureConnectionFailed.recovery",
                    defaultValue: "Check that your system clock is accurate and that the server certificate is valid."
                ),
                technicalDetail: detail
            )
        case .userAuthenticationRequired:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.authRequired.message", defaultValue: "Sign-in credentials have expired or require re-authentication"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.authRequired.recovery",
                    defaultValue: "Sign in again or verify your username and password."
                ),
                technicalDetail: detail
            )
        case .badURL:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.badURL.message", defaultValue: "The server address format is invalid"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.badURL.recovery",
                    defaultValue: "Ensure the URL starts with https:// or http:// and contains no extra spaces."
                ),
                technicalDetail: detail
            )
        case .badServerResponse:
            return UserFacingError(
                message: prefixed(
                    GotooAIL10n.text("error.url.badServerResponse.message", defaultValue: "The server returned an unexpected response"),
                    action: action
                ),
                recoverySuggestion: GotooAIL10n.text(
                    "error.url.badServerResponse.recovery",
                    defaultValue: "Please try again later or check the server status."
                ),
                technicalDetail: detail
            )
        case .cancelled:
            return UserFacingError(
                message: GotooAIL10n.text("error.cancelled.message", defaultValue: "The operation was cancelled"),
                recoverySuggestion: nil,
                technicalDetail: detail
            )
        default:
            return nil
        }
    }

    private static func prefixed(_ reason: String, action: String?) -> String {
        guard let action, !action.isEmpty else {
            return reason
        }
        return String(
            format: GotooAIL10n.text("error.format.actionFailedReason", defaultValue: "%@ failed: %@"),
            action,
            reason
        )
    }

    private static func formatTechnicalDetail(for nsError: NSError) -> String {
        var parts = ["\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"]
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("Underlying: \(underlying.domain) (\(underlying.code)): \(underlying.localizedDescription)")
        }
        return parts.joined(separator: "\n")
    }
}
