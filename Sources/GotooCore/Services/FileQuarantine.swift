import CoreServices
import Darwin
import Foundation

/// 远程与云端下载文件的 macOS Gatekeeper 隔离属性（`com.apple.quarantine`）共享助手。
///
/// 仅在远程 / 云端下载落盘与打开前调用；本地文件管理操作不触发隔离标记。
public enum FileQuarantine {

    public static let attributeName = "com.apple.quarantine"
    public static let agentName = "Gotoo"
    public static let agentBundleIdentifier = "com.gotoo.app"
    private static let quarantineFlags = "0081"

    /// 清理来源 URL：移除用户名、密码、查询参数与片段，避免将凭据、Bearer Token 或签名直链参数写入隔离元数据。
    /// 本地 `file://` URL 返回 `nil`。
    public static func sanitizeSourceURL(_ url: URL?) -> URL? {
        guard let url, !url.isFileURL else { return nil }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let scheme = comps.scheme?.trimmingCharacters(in: .whitespacesAndNewlines),
            !scheme.isEmpty
        else {
            return nil
        }
        comps.user = nil
        comps.password = nil
        comps.queryItems = nil
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    /// 提取来源站点 Origin URL（仅保留 scheme / host / port，不含凭据、路径、查询参数或片段）。
    public static func sanitizeOriginURL(_ url: URL?) -> URL? {
        guard let sanitized = sanitizeSourceURL(url),
            var comps = URLComponents(url: sanitized, resolvingAgainstBaseURL: true),
            let host = comps.host, !host.isEmpty
        else {
            return nil
        }
        comps.user = nil
        comps.password = nil
        comps.path = ""
        comps.queryItems = nil
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    /// 检查文件是否已带有非空的 `com.apple.quarantine` 扩展属性（不跟随符号链接）。
    public static func hasQuarantineAttribute(at url: URL) -> Bool {
        getxattr(url.path, attributeName, nil, 0, 0, XATTR_NOFOLLOW) > 0
    }

    /// 读取 `com.apple.quarantine` 扩展属性文本值（不跟随符号链接）。
    public static func readQuarantineAttribute(at url: URL) -> String? {
        let len = getxattr(url.path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard len > 0 else { return nil }
        var buffer = Data(count: len)
        let readLen = buffer.withUnsafeMutableBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return getxattr(url.path, attributeName, base, len, 0, XATTR_NOFOLLOW)
        }
        guard readLen > 0 else { return nil }
        return String(data: buffer.prefix(readLen), encoding: .utf8)
    }

    /// 对单个常规文件或目录树（递归遍历所有常规文件）应用 `com.apple.quarantine`。
    ///
    /// 遍历过程中使用 `lstat` 显式跳过所有符号链接，绝不跟随符号链接修改下载目录之外的文件。
    public static func apply(
        to url: URL,
        sourceURL: URL? = nil,
        originURL: URL? = nil
    ) -> OpResult {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            return .failure(FileOpError(message: "无法读取下载文件状态：\(String(cString: strerror(errno)))"))
        }

        let sanitizedDataURL = sanitizeSourceURL(sourceURL)
        let sanitizedOriginURL = sanitizeOriginURL(originURL ?? sourceURL)
        let fileType = st.st_mode & S_IFMT

        if fileType == S_IFLNK {
            return .success(())
        }
        if fileType == S_IFREG {
            return applyToItem(at: url, dataURL: sanitizedDataURL, originURL: sanitizedOriginURL)
        }
        if fileType == S_IFDIR {
            return applyRecursively(toDirectory: url, dataURL: sanitizedDataURL, originURL: sanitizedOriginURL)
        }
        return .success(())
    }

    /// 在调用 `NSWorkspace.shared.open` 之前校验并确保目标文件带有 `com.apple.quarantine`。
    ///
    /// - 对缺失隔离属性的历史缓存文件会补写隔离属性。
    /// - 失败关闭（Fail-closed）：若文件不存在、为符号链接或写入/校验失败，返回 `.failure` 阻止打开。
    public static func ensureQuarantined(
        at url: URL,
        sourceURL: URL? = nil,
        originURL: URL? = nil
    ) -> OpResult {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            return .failure(FileOpError(message: "无法读取目标文件状态：\(String(cString: strerror(errno)))"))
        }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return .failure(FileOpError(message: "目标为符号链接，已阻止绕过安全隔离检查"))
        }

        if fileType == S_IFREG {
            if hasQuarantineAttribute(at: url) {
                return .success(())
            }
            let applyResult = apply(to: url, sourceURL: sourceURL, originURL: originURL)
            if case .failure(let err) = applyResult {
                return .failure(err)
            }
            guard hasQuarantineAttribute(at: url) else {
                return .failure(FileOpError(message: "未能验证文件的安全隔离属性"))
            }
            return .success(())
        }

        if fileType == S_IFDIR {
            let applyResult = apply(to: url, sourceURL: sourceURL, originURL: originURL)
            if case .failure(let err) = applyResult {
                return .failure(err)
            }
            if !hasQuarantineAttribute(at: url) {
                let dirTag = applyToItem(
                    at: url,
                    dataURL: sanitizeSourceURL(sourceURL),
                    originURL: sanitizeOriginURL(originURL ?? sourceURL)
                )
                if case .failure(let err) = dirTag {
                    return .failure(err)
                }
            }
            guard hasQuarantineAttribute(at: url) else {
                return .failure(FileOpError(message: "未能验证目录的安全隔离属性"))
            }
            return .success(())
        }

        return .failure(FileOpError(message: "不支持打开非标准文件类型"))
    }

    /// 将来源归档的 `com.apple.quarantine` 扩展属性递归传播至已解压的暂存根目录（含常规文件与目录/应用包）。
    ///
    /// - 若来源归档不带隔离属性（使用 `XATTR_NOFOLLOW` 检查），则不做任何修改并返回 `.success(())`。
    /// - 若来源归档带隔离属性，优先保留其原始 `com.apple.quarantine` 文本值；若属性文本格式异常则回退至 `apply`。
    /// - 遍历过程中使用 `lstat` 显式跳过所有符号链接，绝不跟随符号链接修改暂存目录之外的目标。
    /// - 失败关闭（Fail-closed）：任意读取状态、遍历目录或写入属性失败均返回 `.failure`。
    public static func propagate(from sourceArchive: URL, to extractedRoot: URL) -> OpResult {
        guard hasQuarantineAttribute(at: sourceArchive) else {
            return .success(())
        }

        let rawValue: String?
        if let existing = readQuarantineAttribute(at: sourceArchive), isValidQuarantineValue(existing) {
            rawValue = existing
        } else {
            rawValue = nil
        }

        var st = stat()
        guard lstat(extractedRoot.path, &st) == 0 else {
            let errCode = errno
            return .failure(FileOpError(message: "无法读取已解压文件状态：\(String(cString: strerror(errCode)))"))
        }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return .success(())
        }
        if fileType == S_IFREG {
            return applyPropagatedValue(rawValue, to: extractedRoot)
        }
        if fileType == S_IFDIR {
            return propagateRecursively(rawValue: rawValue, toDirectory: extractedRoot)
        }
        return .success(())
    }

    // MARK: - 内部实现

    private static func isValidQuarantineValue(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("\0") else { return false }
        let parts = value.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return false }
        guard !parts[0].isEmpty, UInt32(parts[0], radix: 16) != nil else { return false }
        guard !parts[1].isEmpty, UInt64(parts[1], radix: 16) != nil else { return false }
        return true
    }

    private static func applyPropagatedValue(_ rawValue: String?, to url: URL) -> OpResult {
        if let rawValue {
            return writeRawQuarantineAttribute(rawValue, to: url)
        }
        return applyToItem(at: url, dataURL: nil, originURL: nil)
    }

    private static func writeRawQuarantineAttribute(_ value: String, to url: URL) -> OpResult {
        let data = Data(value.utf8)
        let rc = data.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return setxattr(url.path, attributeName, base, data.count, 0, XATTR_NOFOLLOW)
        }
        guard rc == 0 else {
            let errCode = errno
            return .failure(FileOpError(message: "写入安全隔离属性失败 (errno \(errCode)：\(String(cString: strerror(errCode))))"))
        }
        return .success(())
    }

    private static func propagateRecursively(rawValue: String?, toDirectory rootURL: URL) -> OpResult {
        let fm = FileManager.default
        var pendingDirectories: [URL] = [rootURL]

        while let dirURL = pendingDirectories.popLast() {
            if case .failure(let err) = applyPropagatedValue(rawValue, to: dirURL) {
                return .failure(err)
            }

            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch {
                return .failure(FileOpError.from(error, action: "传播归档安全隔离属性"))
            }

            for childURL in children {
                var childStat = stat()
                guard lstat(childURL.path, &childStat) == 0 else {
                    let errCode = errno
                    return .failure(FileOpError(message: "读取子项状态失败（\(childURL.lastPathComponent)）：\(String(cString: strerror(errCode)))"))
                }
                let childType = childStat.st_mode & S_IFMT
                if childType == S_IFLNK {
                    continue
                }
                if childType == S_IFDIR {
                    pendingDirectories.append(childURL)
                } else if childType == S_IFREG {
                    if case .failure(let err) = applyPropagatedValue(rawValue, to: childURL) {
                        return .failure(err)
                    }
                }
            }
        }
        return .success(())
    }

    private static func applyRecursively(
        toDirectory rootURL: URL,
        dataURL: URL?,
        originURL: URL?
    ) -> OpResult {
        let fm = FileManager.default
        var pendingDirectories: [URL] = [rootURL]

        while let dirURL = pendingDirectories.popLast() {
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch {
                return .failure(FileOpError.from(error, action: "标记已下载文件安全属性"))
            }

            for childURL in children {
                var childStat = stat()
                guard lstat(childURL.path, &childStat) == 0 else {
                    return .failure(FileOpError(message: "读取子项状态失败（\(childURL.lastPathComponent)）：\(String(cString: strerror(errno)))"))
                }
                let childType = childStat.st_mode & S_IFMT
                if childType == S_IFLNK {
                    continue
                }
                if childType == S_IFDIR {
                    pendingDirectories.append(childURL)
                } else if childType == S_IFREG {
                    if case .failure(let err) = applyToItem(at: childURL, dataURL: dataURL, originURL: originURL) {
                        return .failure(err)
                    }
                }
            }
        }
        return .success(())
    }

    private static func applyToItem(
        at url: URL,
        dataURL: URL?,
        originURL: URL?
    ) -> OpResult {
        var properties: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: agentName,
            kLSQuarantineAgentBundleIdentifierKey as String: agentBundleIdentifier,
            kLSQuarantineTimeStampKey as String: Date(),
        ]
        if let dataURL {
            properties[kLSQuarantineDataURLKey as String] = dataURL
        }
        if let originURL {
            properties[kLSQuarantineOriginURLKey as String] = originURL
        }

        var resourceValues = URLResourceValues()
        resourceValues.quarantineProperties = properties
        var mutableURL = url
        do {
            try mutableURL.setResourceValues(resourceValues)
            if let existing = readQuarantineAttribute(at: url) {
                if existing.contains(agentName) {
                    return .success(())
                }
                var parts = existing.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 3, parts[2].isEmpty {
                    parts[2] = agentName
                    let patched = parts.joined(separator: ";")
                    let patchedData = Data(patched.utf8)
                    let rc = patchedData.withUnsafeBytes { ptr -> Int32 in
                        guard let base = ptr.baseAddress else { return -1 }
                        return setxattr(url.path, attributeName, base, patchedData.count, 0, XATTR_NOFOLLOW)
                    }
                    if rc == 0 {
                        return .success(())
                    }
                }
            }
        } catch {
            // 回退至 setxattr（XATTR_NOFOLLOW）直接写入 com.apple.quarantine
        }

        return applyWithSetXAttr(at: url)
    }

    private static func applyWithSetXAttr(at url: URL) -> OpResult {
        let timestampHex = String(format: "%08llx", Int64(Date().timeIntervalSince1970))
        let value = "\(quarantineFlags);\(timestampHex);\(agentName);"
        let data = Data(value.utf8)
        let rc = data.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return setxattr(url.path, attributeName, base, data.count, 0, XATTR_NOFOLLOW)
        }
        guard rc == 0 else {
            return .failure(FileOpError(message: "写入安全隔离属性失败 (errno \(errno)：\(String(cString: strerror(errno))))"))
        }
        return .success(())
    }
}
