import CryptoKit
import Foundation
import GotooAI

/// Native Swift 6 link metadata fetcher with disk caching, in-flight deduplication, and offline fallback.
public actor LinkMetadataService {
    public static let shared = LinkMetadataService()

    public typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let allowedPreviewImageExtensions: Set<String> = [
        "png",
        "jpg",
        "jpeg",
        "webp",
        "gif",
        "ico",
        "bmp",
        "tiff",
        "avif",
    ]

    private let cacheDirectory: URL
    private let fetcher: DataFetcher
    private let cacheTTL: TimeInterval
    private let allowLoopbackForTesting: Bool
    private let dnsResolver: CloudURLValidator.DNSResolver
    private var memoryCache: [String: WebLinkMetadata] = [:]
    private var inFlightTasks: [String: Task<WebLinkMetadata, Never>] = [:]

    public static var defaultCacheDirectory: URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return
            appSupport
            .appendingPathComponent("Gotoo", isDirectory: true)
            .appendingPathComponent("LinkMetadataCache", isDirectory: true)
    }

    public init(
        cacheDirectory: URL = LinkMetadataService.defaultCacheDirectory,
        cacheTTL: TimeInterval = 60 * 60 * 24 * 7,
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost,
        fetcher: DataFetcher? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.cacheTTL = cacheTTL
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.dnsResolver = dnsResolver
        if let fetcher {
            self.fetcher = fetcher
        } else {
            self.fetcher = { request in
                let session = Self.makeSession(
                    allowLoopbackForTesting: allowLoopbackForTesting,
                    dnsResolver: dnsResolver
                )
                defer { session.finishTasksAndInvalidate() }
                return try await session.data(for: request)
            }
        }
    }

    /// Validates that a URL is an allowed public `http`/`https` outbound destination,
    /// checking both the host literal and DNS-resolved IP addresses against `OutboundHostPolicy`.
    internal static func isAllowedOutboundURL(
        _ url: URL,
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost
    ) async -> Bool {
        guard isSupportedWebURL(url), let rawHost = url.host else {
            return false
        }
        let normalizedHost = OutboundHostPolicy.normalizedHost(rawHost)
        guard !normalizedHost.isEmpty else {
            return false
        }
        if OutboundHostPolicy.isForbiddenHost(normalizedHost, allowLoopbackForTesting: allowLoopbackForTesting) {
            return false
        }
        if OutboundHostPolicy.isIPLiteral(normalizedHost) {
            return true
        }
        do {
            let resolvedAddresses = try await dnsResolver(normalizedHost)
            try CloudURLValidator.validateResolvedAddresses(
                resolvedAddresses,
                forHost: normalizedHost,
                allowLoopbackForTesting: allowLoopbackForTesting
            )
            return true
        } catch {
            return false
        }
    }

    /// Builds the redirect delegate that blocks HTTPS-to-HTTP downgrades, non-HTTP(S) schemes,
    /// and redirects to forbidden hosts or DNS-resolved private/loopback IPs.
    internal static func makeRedirectPolicyDelegate(
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost
    ) -> HTTPRedirectPolicyDelegate {
        HTTPRedirectPolicyDelegate.makeAsync { sourceURL, responseURL, redirectedRequest in
            guard
                let sanitized = HTTPRedirectPolicy.sanitizedRedirectRequest(
                    originalRequest: sourceURL.map { URLRequest(url: $0) },
                    responseURL: responseURL,
                    newRequest: redirectedRequest
                ),
                let targetURL = sanitized.url,
                await Self.isAllowedOutboundURL(
                    targetURL,
                    allowLoopbackForTesting: allowLoopbackForTesting,
                    dnsResolver: dnsResolver
                )
            else {
                return nil
            }
            return sanitized
        }
    }

    internal static func makeSession(
        configuration: URLSessionConfiguration? = nil,
        allowLoopbackForTesting: Bool = false,
        dnsResolver: @escaping CloudURLValidator.DNSResolver = CloudURLValidator.systemResolveHost
    ) -> URLSession {
        let config = (configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let redirectDelegate = makeRedirectPolicyDelegate(
            allowLoopbackForTesting: allowLoopbackForTesting,
            dnsResolver: dnsResolver
        )
        return URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }

    /// Returns host-derived metadata immediately without touching the network.
    public static func fallbackMetadata(for url: URL) -> WebLinkMetadata {
        let host = url.host ?? url.absoluteString
        return WebLinkMetadata(
            urlString: url.absoluteString,
            title: host,
            siteName: host,
            host: host,
            previewImagePath: nil,
            fetchedAt: nil
        )
    }

    /// Validates that a URL is a supported `http` or `https` web URL with a non-empty host.
    public static func isSupportedWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host,
            !host.isEmpty
        else {
            return false
        }
        return true
    }

    /// Reads cached metadata from memory or local disk without network I/O.
    public func cachedMetadata(for url: URL) -> WebLinkMetadata? {
        let key = normalizedKey(for: url)
        if let cached = memoryCache[key] {
            return cached
        }
        if let disk = loadMetadataFromDisk(key: key) {
            memoryCache[key] = disk
            return disk
        }
        return nil
    }

    /// Fetches link metadata off the main actor, returning cached or host-derived fallback when offline.
    public func fetchMetadata(for url: URL, allowNetwork: Bool = true, forceRefresh: Bool = false) async -> WebLinkMetadata {
        guard Self.isSupportedWebURL(url) else {
            return Self.fallbackMetadata(for: url)
        }
        let key = normalizedKey(for: url)
        if !forceRefresh, let existing = cachedMetadata(for: url) {
            if let fetchedAt = existing.fetchedAt, Date().timeIntervalSince(fetchedAt) < cacheTTL {
                return existing
            }
            if !allowNetwork {
                return existing
            }
        }
        guard allowNetwork else {
            return cachedMetadata(for: url) ?? Self.fallbackMetadata(for: url)
        }
        if let existingTask = inFlightTasks[key] {
            return await existingTask.value
        }

        let fallback = cachedMetadata(for: url) ?? Self.fallbackMetadata(for: url)
        let fetcher = self.fetcher
        let task = Task<WebLinkMetadata, Never> {
            await self.performFetch(url: url, key: key, fallback: fallback, fetcher: fetcher)
        }
        inFlightTasks[key] = task
        let result = await task.value
        inFlightTasks[key] = nil
        return result
    }

    private func performFetch(
        url: URL,
        key: String,
        fallback: WebLinkMetadata,
        fetcher: @escaping DataFetcher
    ) async -> WebLinkMetadata {
        guard
            await Self.isAllowedOutboundURL(
                url,
                allowLoopbackForTesting: allowLoopbackForTesting,
                dnsResolver: dnsResolver
            )
        else {
            return fallback
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Gotoo/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await fetcher(request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return fallback
            }
            let cappedData = data.prefix(512 * 1024)
            let html = String(data: cappedData, encoding: .utf8) ?? String(data: cappedData, encoding: .isoLatin1) ?? ""
            let parsed = Self.parseHTMLMetadata(html, baseURL: url)

            var previewPath = fallback.previewImagePath
            if let imageURL = parsed.imageURL, Self.isSupportedWebURL(imageURL) {
                if let savedPath = await fetchAndCachePreviewImage(from: imageURL, key: key, fetcher: fetcher) {
                    previewPath = savedPath
                }
            }

            let metadata = WebLinkMetadata(
                urlString: url.absoluteString,
                title: parsed.title ?? fallback.title ?? url.host,
                siteName: parsed.siteName ?? fallback.siteName ?? url.host,
                host: url.host ?? fallback.host,
                previewImagePath: previewPath,
                fetchedAt: Date()
            )
            memoryCache[key] = metadata
            saveMetadataToDisk(metadata, key: key)
            return metadata
        } catch {
            return fallback
        }
    }

    private func fetchAndCachePreviewImage(
        from imageURL: URL,
        key: String,
        fetcher: @escaping DataFetcher
    ) async -> String? {
        guard
            await Self.isAllowedOutboundURL(
                imageURL,
                allowLoopbackForTesting: allowLoopbackForTesting,
                dnsResolver: dnsResolver
            )
        else {
            return nil
        }

        var req = URLRequest(url: imageURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        do {
            let (data, response) = try await fetcher(req)
            guard let http = response as? HTTPURLResponse,
                (200..<300).contains(http.statusCode)
            else {
                return nil
            }
            let contentType =
                (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                .split(separator: ";", maxSplits: 1)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            guard contentType.hasPrefix("image/"), contentType.count > "image/".count else {
                return nil
            }
            guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else {
                return nil
            }
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let rawExt = imageURL.pathExtension.lowercased()
            let safeExt = Self.allowedPreviewImageExtensions.contains(rawExt) ? rawExt : "img"
            let fileURL = cacheDirectory.appendingPathComponent("\(key).\(safeExt)")
            try data.write(to: fileURL, options: .atomic)
            return fileURL.path
        } catch {
            return nil
        }
    }

    /// Parses `<title>`, `og:title`, `og:site_name`, and `og:image` from an HTML payload.
    public static func parseHTMLMetadata(
        _ html: String,
        baseURL: URL
    ) -> (title: String?, siteName: String?, imageURL: URL?) {
        let ogTitle = extractMetaContent(in: html, keys: ["og:title", "twitter:title"])
        let titleTag = extractTitleTag(in: html)
        let siteName = extractMetaContent(in: html, keys: ["og:site_name", "application-name"])
        let rawImage = extractMetaContent(in: html, keys: ["og:image", "twitter:image"])
        let imageURL: URL? = rawImage.flatMap { raw in
            URL(string: raw, relativeTo: baseURL)?.absoluteURL
        }
        let resolvedTitle = [ogTitle, titleTag]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let resolvedSite = siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            title: resolvedTitle.map(decodeBasicHTMLEntities),
            siteName: (resolvedSite?.isEmpty == false) ? resolvedSite.map(decodeBasicHTMLEntities) : nil,
            imageURL: imageURL
        )
    }

    private static func extractTitleTag(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
            let contentRange = Range(match.range(at: 1), in: html)
        else {
            return nil
        }
        return String(html[contentRange])
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractMetaContent(in html: String, keys: [String]) -> String? {
        guard let metaRegex = try? NSRegularExpression(pattern: "<meta\\s+[^>]+>", options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = metaRegex.matches(in: html, options: [], range: range)
        let loweredKeys = Set(keys.map { $0.lowercased() })

        for match in matches {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let prop = extractAttribute("property", from: tag)?.lowercased()
            let name = extractAttribute("name", from: tag)?.lowercased()
            let matchedKey = prop ?? name ?? ""
            guard loweredKeys.contains(matchedKey) else { continue }
            if let content = extractAttribute("content", from: tag), !content.isEmpty {
                return content
            }
        }
        return nil
    }

    private static func extractAttribute(_ attrName: String, from tag: String) -> String? {
        let pattern = "(?i)\\b\(NSRegularExpression.escapedPattern(for: attrName))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = regex.firstMatch(in: tag, options: [], range: range) else { return nil }
        if let r1 = Range(match.range(at: 1), in: tag) {
            return String(tag[r1])
        }
        if let r2 = Range(match.range(at: 2), in: tag) {
            return String(tag[r2])
        }
        return nil
    }

    private static func decodeBasicHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private func normalizedKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func metadataFileURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent("\(key).json")
    }

    private func loadMetadataFromDisk(key: String) -> WebLinkMetadata? {
        let fileURL = metadataFileURL(for: key)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(WebLinkMetadata.self, from: data)
    }

    private func saveMetadataToDisk(_ metadata: WebLinkMetadata, key: String) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(metadata)
            try data.write(to: metadataFileURL(for: key), options: .atomic)
        } catch {
            // Non-fatal cache write error; keep in-memory cache intact.
        }
    }
}
