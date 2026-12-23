import Foundation
import WebKit

/// 自定义 Scheme 资源响应模型（同时供单测直接校验 MIME、CSP 与安全边界）。
public struct PluginSchemeResponse: Equatable, Sendable {
    public let data: Data
    public let mimeType: String
    public let headers: [String: String]
    public let statusCode: Int

    public init(data: Data, mimeType: String, headers: [String: String], statusCode: Int = 200) {
        self.data = data
        self.mimeType = mimeType
        self.headers = headers
        self.statusCode = statusCode
    }
}

/// 自定义 Scheme 加载错误。
public enum PluginSchemeError: Error, LocalizedError, Equatable, Sendable {
    case invalidScheme(String)
    case hostMismatch(expected: String, actual: String)
    case unsafePath(String)
    case resourceNotFound(String)
    case ioError(String)

    public var statusCode: Int {
        switch self {
        case .invalidScheme, .hostMismatch, .unsafePath:
            return 403
        case .resourceNotFound:
            return 404
        case .ioError:
            return 500
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidScheme(let scheme):
            return String(
                format: GotooL10n.text("plugin.scheme.error.invalidScheme", defaultValue: "Disallowed plugin URL scheme: %@"),
                scheme
            )
        case .hostMismatch(let expected, let actual):
            return String(
                format: GotooL10n.text(
                    "plugin.scheme.error.hostMismatch",
                    defaultValue: "Cross-plugin resource access denied (expected %@, got %@)"
                ),
                expected,
                actual
            )
        case .unsafePath(let path):
            return String(
                format: GotooL10n.text("plugin.scheme.error.unsafePath", defaultValue: "Rejected unsafe plugin resource path: %@"),
                path
            )
        case .resourceNotFound(let path):
            return String(
                format: GotooL10n.text("plugin.scheme.error.resourceNotFound", defaultValue: "Plugin resource not found: %@"),
                path
            )
        case .ioError(let detail):
            return String(
                format: GotooL10n.text("plugin.scheme.error.ioError", defaultValue: "Failed to read plugin resource: %@"),
                detail
            )
        }
    }
}

/// 插件本地资源自定义协议处理器：`gotoo-plugin://<plugin-id>/<relPath>`。
/// 严格执行同源主机校验、路径防穿越、符号链接防逃逸与 CSP 隔离。
@MainActor
public final class PluginSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated public static let scheme = "gotoo-plugin"
    nonisolated public static let errorDomain = "com.gotoo.plugin.scheme"
    nonisolated public static let maxAssetByteSize = 32 * 1024 * 1024

    private struct ResolveSnapshot: Sendable {
        let pluginID: String
        let pluginRootURL: URL
        let contentSecurityPolicy: String
    }

    public let plugin: LoadedPlugin
    private var pluginSystemSettings: PluginSystemSettings
    private let fileManager: FileManager
    private var activeTasks: [ObjectIdentifier: any WKURLSchemeTask] = [:]
    private var stoppedTasks: Set<ObjectIdentifier> = []

    internal var resolveOverrideForTesting: (@Sendable (URL) async -> Result<PluginSchemeResponse, PluginSchemeError>)?
    internal var pendingTaskCountForTesting: Int { activeTasks.count }

    public init(
        plugin: LoadedPlugin,
        pluginSystemSettings: PluginSystemSettings = AppState.shared.settings.pluginSystem,
        fileManager: FileManager = .default
    ) {
        self.plugin = plugin
        self.pluginSystemSettings = pluginSystemSettings
        self.fileManager = fileManager
        super.init()
    }

    public func updatePluginSystemSettings(_ settings: PluginSystemSettings) {
        pluginSystemSettings = settings
    }

    /// 构造插件微件入口 URL：`gotoo-plugin://<plugin-id>/<entry>`。
    public static func entryURL(for plugin: LoadedPlugin) -> URL? {
        guard let rawEntry = plugin.manifest.widget?.entry else { return nil }
        let trimmed = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = plugin.id
        components.path = "/" + trimmed
        return components.url
    }

    /// 校验某个 URL 是否属于当前插件的受信任同源地址。
    public func isAllowedNavigationURL(_ url: URL?) -> Bool {
        guard let url,
            url.scheme?.lowercased() == Self.scheme,
            url.host?.lowercased() == plugin.id.lowercased()
        else {
            return false
        }
        return true
    }

    /// 根据插件已生效权限生成严格内容安全策略（未声明或未获用户批准 `network.outbound` 时强制 `connect-src 'none'`）。
    public func contentSecurityPolicy() -> String {
        let origin = "\(Self.scheme)://\(plugin.id)"
        let hasOutbound = pluginSystemSettings.isPermissionEffective(.networkOutbound, for: plugin)
        let connectSrc = hasOutbound ? "\(origin) https:" : "'none'"
        return
            "default-src \(origin); script-src \(origin); style-src \(origin) 'unsafe-inline'; "
            + "img-src \(origin) data: blob:; font-src \(origin) data:; "
            + "connect-src \(connectSrc); object-src 'none'; base-uri 'none'; "
            + "frame-ancestors 'none'; form-action 'none'"
    }

    /// 映射静态资源 MIME 类型。
    nonisolated public static func mimeType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "html", "htm":
            return "text/html; charset=utf-8"
        case "css":
            return "text/css; charset=utf-8"
        case "js", "mjs":
            return "application/javascript; charset=utf-8"
        case "json":
            return "application/json; charset=utf-8"
        case "svg":
            return "image/svg+xml"
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "webp":
            return "image/webp"
        case "gif":
            return "image/gif"
        case "ico":
            return "image/x-icon"
        case "woff2":
            return "font/woff2"
        case "woff":
            return "font/woff"
        case "ttf":
            return "font/ttf"
        case "otf":
            return "font/otf"
        case "txt", "md":
            return "text/plain; charset=utf-8"
        default:
            return "application/octet-stream"
        }
    }

    private func makeResolveSnapshot() -> ResolveSnapshot {
        ResolveSnapshot(
            pluginID: plugin.id,
            pluginRootURL: plugin.rootURL,
            contentSecurityPolicy: contentSecurityPolicy()
        )
    }

    /// 解析并校验自定义 Scheme 请求，返回内存数据与安全响应头。
    public func resolveResource(for requestURL: URL) -> Result<PluginSchemeResponse, PluginSchemeError> {
        Self.resolveResourceOffMain(
            for: requestURL,
            snapshot: makeResolveSnapshot(),
            fileManager: fileManager
        )
    }

    nonisolated private static func resolveResourceOffMain(
        for requestURL: URL,
        snapshot: ResolveSnapshot,
        fileManager: FileManager
    ) -> Result<PluginSchemeResponse, PluginSchemeError> {
        let actualScheme = requestURL.scheme?.lowercased() ?? ""
        guard actualScheme == scheme else {
            return .failure(.invalidScheme(actualScheme))
        }

        let actualHost = requestURL.host?.lowercased() ?? ""
        guard actualHost == snapshot.pluginID.lowercased() else {
            return .failure(.hostMismatch(expected: snapshot.pluginID, actual: actualHost))
        }

        // 先检查未解码的原始路径段，拦截百分号编码的 `..`、`\` 与 NUL。
        let rawEncodedPath = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? requestURL.path
        let lowerEncoded = rawEncodedPath.lowercased()
        if lowerEncoded.contains("%5c")
            || lowerEncoded.contains("%00")
            || lowerEncoded.contains("\\")
            || lowerEncoded.contains("\0")
            || lowerEncoded.contains("%2e%2e")
            || lowerEncoded.contains("/..")
            || lowerEncoded.contains("../")
        {
            return .failure(.unsafePath(rawEncodedPath))
        }

        var relativePath = requestURL.path
        if relativePath.hasPrefix("/") {
            relativePath.removeFirst()
        }
        guard !relativePath.isEmpty else {
            return .failure(.unsafePath(requestURL.path))
        }

        let fileURL: URL
        switch PluginManifest.resolveContainedFileURL(
            relativePath: relativePath,
            in: snapshot.pluginRootURL,
            fileManager: fileManager
        ) {
        case .success(let resolved):
            fileURL = resolved
        case .failure(.unsafeRelativePath(let bad)), .failure(.symlinkEscape(let bad)):
            return .failure(.unsafePath(bad))
        case .failure(.missingReferencedFile(let missing)):
            return .failure(.resourceNotFound(missing))
        case .failure(let err):
            return .failure(.ioError(err.localizedDescription))
        }

        let data: Data
        do {
            let attrs = try fileManager.attributesOfItem(atPath: fileURL.path)
            if let sizeNum = attrs[.size] as? NSNumber, sizeNum.intValue > maxAssetByteSize {
                return .failure(
                    .ioError(
                        GotooL10n.text("plugin.scheme.error.assetTooLarge", defaultValue: "Plugin static asset exceeds the 32 MB limit")
                    )
                )
            }
            data = try Data(contentsOf: fileURL)
        } catch {
            return .failure(.ioError(error.localizedDescription))
        }

        let contentType = mimeType(for: fileURL.pathExtension)
        let headers: [String: String] = [
            "Content-Type": contentType,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Content-Security-Policy": snapshot.contentSecurityPolicy,
        ]
        return .success(PluginSchemeResponse(data: data, mimeType: contentType, headers: headers, statusCode: 200))
    }

    // MARK: - WKURLSchemeHandler

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        guard !stoppedTasks.contains(taskID) else {
            stoppedTasks.remove(taskID)
            return
        }

        guard let requestURL = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(
                NSError(
                    domain: Self.errorDomain,
                    code: 400,
                    userInfo: [
                        NSLocalizedDescriptionKey: GotooL10n.text(
                            "plugin.scheme.error.missingRequestURL",
                            defaultValue: "Missing plugin request URL"
                        )
                    ]
                )
            )
            return
        }

        let snapshot = makeResolveSnapshot()
        let customResolver = resolveOverrideForTesting
        activeTasks[taskID] = urlSchemeTask

        Task { @MainActor [weak self] in
            let result: Result<PluginSchemeResponse, PluginSchemeError>
            if let customResolver {
                result = await customResolver(requestURL)
            } else {
                result = await BlockingIOExecutor.run(qos: .userInitiated) {
                    Self.resolveResourceOffMain(
                        for: requestURL,
                        snapshot: snapshot,
                        fileManager: FileManager()
                    )
                }
            }
            guard let self else { return }
            self.deliverResult(result, for: taskID, requestURL: requestURL)
        }
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        stoppedTasks.insert(taskID)
        activeTasks.removeValue(forKey: taskID)
    }

    private func deliverResult(
        _ result: Result<PluginSchemeResponse, PluginSchemeError>,
        for taskID: ObjectIdentifier,
        requestURL: URL
    ) {
        guard !stoppedTasks.contains(taskID) else {
            stoppedTasks.remove(taskID)
            activeTasks.removeValue(forKey: taskID)
            return
        }
        guard let urlSchemeTask = activeTasks.removeValue(forKey: taskID) else {
            return
        }

        switch result {
        case .success(let response):
            if let httpResponse = HTTPURLResponse(
                url: requestURL,
                statusCode: response.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: response.headers
            ) {
                urlSchemeTask.didReceive(httpResponse)
                urlSchemeTask.didReceive(response.data)
                urlSchemeTask.didFinish()
            } else {
                urlSchemeTask.didFailWithError(
                    NSError(
                        domain: Self.errorDomain,
                        code: 500,
                        userInfo: [
                            NSLocalizedDescriptionKey: GotooL10n.text(
                                "plugin.scheme.error.responseBuildFailed",
                                defaultValue: "Unable to construct plugin resource response"
                            )
                        ]
                    )
                )
            }
        case .failure(let error):
            urlSchemeTask.didFailWithError(
                NSError(
                    domain: Self.errorDomain,
                    code: error.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: error.localizedDescription]
                )
            )
        }
    }
}
