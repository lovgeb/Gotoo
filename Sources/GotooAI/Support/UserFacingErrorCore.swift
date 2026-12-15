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
        return "\(message)。\(recoverySuggestion)"
    }

    /// 适用于弹窗正文的易读文本。
    public var alertInformativeText: String {
        guard let recoverySuggestion, !recoverySuggestion.isEmpty else {
            return message
        }
        return "\(message)\n\n建议：\(recoverySuggestion)"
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
            fallbackMessage = "无法\(action)"
        } else {
            fallbackMessage = "操作未能完成"
        }
        return UserFacingError(
            message: fallbackMessage,
            recoverySuggestion: "请稍后重试，或展开技术详情查看具体原因。",
            technicalDetail: detail
        )
    }

    public static func mapPOSIXCode(_ code: Int32, action: String? = nil) -> UserFacingError {
        if let posixCode = POSIXErrorCode(rawValue: code) {
            return map(POSIXError(posixCode), action: action)
        }
        let message = action.map { "无法\($0)" } ?? "系统操作未能完成"
        return UserFacingError(
            message: message,
            recoverySuggestion: "请稍后重试，或检查目标文件状态。",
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
                message: prefixed("没有访问或修改此项目的权限", action: action),
                recoverySuggestion: "请在「显示简介」中检查读写权限，或在系统设置中授予 Gotoo 对应文件夹的访问权限。",
                technicalDetail: detail
            )
        case .fileLocking:
            return UserFacingError(
                message: prefixed("文件当前已被锁定或正在被其他应用占用", action: action),
                recoverySuggestion: "请先在「显示简介」中取消勾选锁定，或关闭正在使用该文件的应用后重试。",
                technicalDetail: detail
            )
        case .fileWriteVolumeReadOnly:
            return UserFacingError(
                message: prefixed("目标磁盘处于只读状态，无法写入更改", action: action),
                recoverySuggestion: "请改存到本机可写文件夹，或检查外接磁盘的写保护与挂载权限。",
                technicalDetail: detail
            )
        case .fileWriteOutOfSpace:
            return UserFacingError(
                message: prefixed("磁盘可用空间不足", action: action),
                recoverySuggestion: "请清理废纸篓或释放部分存储空间后再重试。",
                technicalDetail: detail
            )
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return UserFacingError(
                message: prefixed("找不到目标文件或文件夹", action: action),
                recoverySuggestion: "该项目可能已被移动、重命名或删除，请刷新目录后重试。",
                technicalDetail: detail
            )
        case .fileWriteFileExists:
            return UserFacingError(
                message: prefixed("目标位置已存在同名项目", action: action),
                recoverySuggestion: "请更换名称或选择替换/保留两者后再继续。",
                technicalDetail: detail
            )
        case .fileWriteInvalidFileName, .fileReadInvalidFileName:
            return UserFacingError(
                message: prefixed("文件名包含系统不支持的字符或格式无效", action: action),
                recoverySuggestion: "请移除斜杠、冒号等特殊字符并缩短名称后重试。",
                technicalDetail: detail
            )
        case .fileReadCorruptFile:
            return UserFacingError(
                message: prefixed("文件已损坏或格式无法识别", action: action),
                recoverySuggestion: "请确认文件完整无损，或尝试重新下载后再打开。",
                technicalDetail: detail
            )
        case .userCancelled:
            return UserFacingError(
                message: "操作已取消",
                recoverySuggestion: nil,
                technicalDetail: detail
            )
        case .featureUnsupported:
            return UserFacingError(
                message: prefixed("当前位置不支持此操作", action: action),
                recoverySuggestion: "请尝试将文件移至本机文件夹后再执行该操作。",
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
                message: prefixed("没有访问或修改此项目的权限", action: action),
                recoverySuggestion: "请检查文件权限设置，或在系统设置中授予 Gotoo 对应文件夹的访问权限。",
                technicalDetail: detail
            )
        case .EBUSY, .ETXTBSY, .ENOLCK:
            return UserFacingError(
                message: prefixed("文件或磁盘正在被其他应用占用", action: action),
                recoverySuggestion: "请关闭正在打开或使用该项目的应用程序后再重试。",
                technicalDetail: detail
            )
        case .EROFS:
            return UserFacingError(
                message: prefixed("目标磁盘处于只读状态，无法写入更改", action: action),
                recoverySuggestion: "请改存到本机可写文件夹，或检查外接磁盘的写入权限。",
                technicalDetail: detail
            )
        case .ENOSPC, .EDQUOT:
            return UserFacingError(
                message: prefixed("磁盘可用空间不足", action: action),
                recoverySuggestion: "请清理废纸篓或释放部分存储空间后再重试。",
                technicalDetail: detail
            )
        case .ENOENT:
            return UserFacingError(
                message: prefixed("找不到目标文件或文件夹", action: action),
                recoverySuggestion: "该项目可能已被移动、重命名或删除，请刷新目录后重试。",
                technicalDetail: detail
            )
        case .EEXIST:
            return UserFacingError(
                message: prefixed("目标位置已存在同名项目", action: action),
                recoverySuggestion: "请更换名称后再重试。",
                technicalDetail: detail
            )
        case .ENOTEMPTY:
            return UserFacingError(
                message: prefixed("文件夹不为空，无法直接移除", action: action),
                recoverySuggestion: "请先清空文件夹内的项目后再重试。",
                technicalDetail: detail
            )
        case .EXDEV:
            return UserFacingError(
                message: prefixed("无法跨磁盘直接移动该项目", action: action),
                recoverySuggestion: "请改用复制操作，完成后再删除原文件。",
                technicalDetail: detail
            )
        case .ECANCELED:
            return UserFacingError(
                message: "操作已取消",
                recoverySuggestion: nil,
                technicalDetail: detail
            )
        case .ENETUNREACH, .ENETDOWN, .EHOSTUNREACH:
            return UserFacingError(
                message: prefixed("当前无法连接到网络或目标服务器", action: action),
                recoverySuggestion: "请检查网络连接状态后重试。",
                technicalDetail: detail
            )
        case .ECONNREFUSED, .ECONNRESET:
            return UserFacingError(
                message: prefixed("目标服务器拒绝了连接或连接已中断", action: action),
                recoverySuggestion: "请确认服务器已启动且地址、端口填写正确。",
                technicalDetail: detail
            )
        case .ETIMEDOUT:
            return UserFacingError(
                message: prefixed("连接超时，服务器未及时响应", action: action),
                recoverySuggestion: "请检查网络连接或稍后重试。",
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
                message: prefixed("当前未连接到互联网", action: action),
                recoverySuggestion: "请检查 Wi-Fi 或有线网络连接后再重试。",
                technicalDetail: detail
            )
        case .networkConnectionLost:
            return UserFacingError(
                message: prefixed("网络连接在传输过程中意外中断", action: action),
                recoverySuggestion: "请确认网络稳定后重新尝试。",
                technicalDetail: detail
            )
        case .timedOut:
            return UserFacingError(
                message: prefixed("网络请求超时", action: action),
                recoverySuggestion: "服务器响应较慢或网络不稳定，请稍后重试。",
                technicalDetail: detail
            )
        case .cannotFindHost, .dnsLookupFailed:
            return UserFacingError(
                message: prefixed("无法解析或找到目标服务器地址", action: action),
                recoverySuggestion: "请核对服务器地址拼写及当前网络设置。",
                technicalDetail: detail
            )
        case .cannotConnectToHost:
            return UserFacingError(
                message: prefixed("无法连接到目标服务器", action: action),
                recoverySuggestion: "请确认服务器在线、端口开放且网络未被防火墙拦截。",
                technicalDetail: detail
            )
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return UserFacingError(
                message: prefixed("无法与服务器建立安全连接", action: action),
                recoverySuggestion: "请检查本机系统时间是否正确，或确认服务器证书有效。",
                technicalDetail: detail
            )
        case .userAuthenticationRequired:
            return UserFacingError(
                message: prefixed("登录凭据已失效或需要重新验证", action: action),
                recoverySuggestion: "请重新登录账号或核对用户名与密码。",
                technicalDetail: detail
            )
        case .badURL:
            return UserFacingError(
                message: prefixed("服务器地址格式无效", action: action),
                recoverySuggestion: "请检查网址是否以 https:// 或 http:// 开头且没有多余空格。",
                technicalDetail: detail
            )
        case .badServerResponse:
            return UserFacingError(
                message: prefixed("服务器返回了异常响应", action: action),
                recoverySuggestion: "请稍后重试，或检查服务端运行状态。",
                technicalDetail: detail
            )
        case .cancelled:
            return UserFacingError(
                message: "操作已取消",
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
        return "\(action)失败：\(reason)"
    }

    private static func formatTechnicalDetail(for nsError: NSError) -> String {
        var parts = ["\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"]
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("Underlying: \(underlying.domain) (\(underlying.code)): \(underlying.localizedDescription)")
        }
        return parts.joined(separator: "\n")
    }
}
