import CryptoKit
import Foundation
import os

// MARK: - S3 Provider Presets

public enum S3ProviderPreset: String, CaseIterable, Sendable {
    case custom
    case awsS3
    case cloudflareR2
    case backblazeB2
    case digitalOceanSpaces
    case wasabi
    case minio

    public var localizedTitle: String {
        switch self {
        case .custom:
            return GotooL10n.text("s3.preset.custom", defaultValue: "Custom S3 Endpoint")
        case .awsS3:
            return GotooL10n.text("s3.preset.awsS3", defaultValue: "Amazon S3")
        case .cloudflareR2:
            return GotooL10n.text("s3.preset.cloudflareR2", defaultValue: "Cloudflare R2")
        case .backblazeB2:
            return GotooL10n.text("s3.preset.backblazeB2", defaultValue: "Backblaze B2")
        case .digitalOceanSpaces:
            return GotooL10n.text("s3.preset.digitalOceanSpaces", defaultValue: "DigitalOcean Spaces")
        case .wasabi:
            return GotooL10n.text("s3.preset.wasabi", defaultValue: "Wasabi")
        case .minio:
            return GotooL10n.text("s3.preset.minio", defaultValue: "MinIO (Self-Hosted)")
        }
    }

    public var defaultHost: String {
        switch self {
        case .custom: return ""
        case .awsS3: return "s3.us-east-1.amazonaws.com"
        case .cloudflareR2: return "<account-id>.r2.cloudflarestorage.com"
        case .backblazeB2: return "s3.us-west-004.backblazeb2.com"
        case .digitalOceanSpaces: return "nyc3.digitaloceanspaces.com"
        case .wasabi: return "s3.wasabisys.com"
        case .minio: return "127.0.0.1"
        }
    }

    public var defaultRegion: String {
        switch self {
        case .custom: return "us-east-1"
        case .awsS3: return "us-east-1"
        case .cloudflareR2: return "auto"
        case .backblazeB2: return "us-west-004"
        case .digitalOceanSpaces: return "nyc3"
        case .wasabi: return "us-east-1"
        case .minio: return "us-east-1"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .minio: return 9000
        default: return 443
        }
    }

    public var defaultUseTLS: Bool {
        switch self {
        case .minio: return false
        default: return true
        }
    }

    public var defaultUsePathStyle: Bool {
        switch self {
        case .minio, .cloudflareR2, .backblazeB2: return true
        default: return false
        }
    }

    public var isTemplateHost: Bool {
        defaultHost.contains("<") || defaultHost.contains(">")
    }

    public static func infer(from host: String, port: Int? = nil) -> S3ProviderPreset {
        let normalized =
            host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return .custom }
        if normalized == "s3.amazonaws.com"
            || normalized.hasSuffix(".amazonaws.com")
            || normalized.hasSuffix(".amazonaws.com.cn")
        {
            return .awsS3
        }
        if normalized == "r2.cloudflarestorage.com" || normalized.hasSuffix(".r2.cloudflarestorage.com") {
            return .cloudflareR2
        }
        if normalized == "backblazeb2.com" || normalized.hasSuffix(".backblazeb2.com") {
            return .backblazeB2
        }
        if normalized == "digitaloceanspaces.com" || normalized.hasSuffix(".digitaloceanspaces.com") {
            return .digitalOceanSpaces
        }
        if normalized == "wasabisys.com" || normalized.hasSuffix(".wasabisys.com") {
            return .wasabi
        }
        if normalized == "127.0.0.1"
            || normalized == "localhost"
            || normalized == "::1"
            || normalized == "minio"
            || normalized.hasPrefix("minio.")
            || normalized.contains(".minio.")
            || port == 9000
        {
            return .minio
        }
        return .custom
    }
}

// MARK: - S3 Data Models

public struct S3Credentials: Sendable, Equatable {
    public let accessKeyID: String
    public let secretAccessKey: String
    public let sessionToken: String?

    public init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        let trimmed = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sessionToken = (trimmed?.isEmpty == false) ? trimmed : nil
    }
}

public struct S3BucketInfo: Sendable, Equatable {
    public let name: String
    public let creationDate: Date?

    public init(name: String, creationDate: Date? = nil) {
        self.name = name
        self.creationDate = creationDate
    }
}

public struct S3ObjectInfo: Sendable, Equatable {
    public let key: String
    public let size: Int64
    public let lastModified: Date?
    public let eTag: String?
    public let contentType: String?

    public init(
        key: String,
        size: Int64,
        lastModified: Date? = nil,
        eTag: String? = nil,
        contentType: String? = nil
    ) {
        self.key = key
        self.size = size
        self.lastModified = lastModified
        self.eTag = eTag
        self.contentType = contentType
    }
}

public struct S3ListObjectsPage: Sendable, Equatable {
    public let objects: [S3ObjectInfo]
    public let commonPrefixes: [String]
    public let isTruncated: Bool
    public let nextContinuationToken: String?

    public init(
        objects: [S3ObjectInfo],
        commonPrefixes: [String],
        isTruncated: Bool,
        nextContinuationToken: String?
    ) {
        self.objects = objects
        self.commonPrefixes = commonPrefixes
        self.isTruncated = isTruncated
        self.nextContinuationToken = nextContinuationToken
    }
}

public struct S3CompletedPart: Sendable, Equatable {
    public let partNumber: Int
    public let eTag: String

    public init(partNumber: Int, eTag: String) {
        self.partNumber = partNumber
        self.eTag = eTag
    }
}

public struct S3ErrorResponse: Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

// MARK: - AWS Signature Version 4 Signer

public enum S3SigV4Signer: Sendable {
    public static let emptyPayloadSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    public static let unsignedPayload = "UNSIGNED-PAYLOAD"

    public struct SignedRequestComponents: Sendable, Equatable {
        public let canonicalRequest: String
        public let stringToSign: String
        public let signedHeaders: String
        public let signature: String
        public let authorizationHeader: String
        public let amzDate: String
        public let payloadHash: String
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public static func hmacSHA256(key: Data, data: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symKey)
        return Data(mac)
    }

    public static func hmacSHA256Hex(key: Data, data: Data) -> String {
        hmacSHA256(key: key, data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// RFC 3986 URI encoding required by AWS Signature Version 4.
    public static func uriEncode(_ input: String, encodeSlash: Bool = true) -> String {
        var result = ""
        result.reserveCapacity(input.utf8.count)
        for byte in input.utf8 {
            let isUnreserved =
                (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2D
                || byte == 0x5F
                || byte == 0x2E
                || byte == 0x7E
            if isUnreserved || (!encodeSlash && byte == 0x2F) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    public static func canonicalURI(forPath path: String) -> String {
        if path.isEmpty || path == "/" {
            return "/"
        }
        let encoded = uriEncode(path, encodeSlash: false)
        return encoded.hasPrefix("/") ? encoded : "/\(encoded)"
    }

    public static func canonicalQueryString(from queryItems: [(String, String)]) -> String {
        let encoded: [(String, String)] = queryItems.map { (uriEncode($0.0), uriEncode($0.1)) }
        let sorted = encoded.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }
        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    public static func formatAMZDate(_ date: Date) -> (amzDate: String, dateStamp: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let dateStamp = String(
            format: "%04d%02d%02d",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1
        )
        let amzDate = String(
            format: "%@T%02d%02d%02dZ",
            dateStamp,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return (amzDate, dateStamp)
    }

    public static func deriveSigningKey(
        secretAccessKey: String,
        dateStamp: String,
        region: String,
        service: String = "s3"
    ) -> Data {
        let kSecret = Data("AWS4\(secretAccessKey)".utf8)
        let kDate = hmacSHA256(key: kSecret, data: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, data: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, data: Data(service.utf8))
        return hmacSHA256(key: kService, data: Data("aws4_request".utf8))
    }

    private static func normalizeHeaderValue(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var inSpace = false
        for ch in trimmed {
            if ch == " " || ch == "\t" {
                if !inSpace {
                    result.append(" ")
                    inSpace = true
                }
            } else {
                result.append(ch)
                inSpace = false
            }
        }
        return result
    }

    public static func computeSignature(
        method: String,
        canonicalURIPath: String,
        queryItems: [(String, String)] = [],
        headers: [String: String],
        payloadHash: String,
        credentials: S3Credentials,
        region: String,
        service: String = "s3",
        date: Date = Date()
    ) -> SignedRequestComponents {
        let (amzDate, dateStamp) = formatAMZDate(date)
        var lowerHeaders: [String: String] = [:]
        for (key, value) in headers {
            lowerHeaders[key.lowercased()] = normalizeHeaderValue(value)
        }
        lowerHeaders["x-amz-date"] = amzDate
        lowerHeaders["x-amz-content-sha256"] = payloadHash
        if let token = credentials.sessionToken, !token.isEmpty {
            lowerHeaders["x-amz-security-token"] = normalizeHeaderValue(token)
        }

        let sortedKeys = lowerHeaders.keys.sorted()
        let canonicalHeaders = sortedKeys.map { "\($0):\(lowerHeaders[$0] ?? "")\n" }.joined()
        let signedHeaders = sortedKeys.joined(separator: ";")
        let canonicalQuery = canonicalQueryString(from: queryItems)
        let canonicalURIValue = canonicalURI(forPath: canonicalURIPath)

        let canonicalRequest = [
            method.uppercased(),
            canonicalURIValue,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let canonicalRequestHash = sha256Hex(canonicalRequest)
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            canonicalRequestHash,
        ].joined(separator: "\n")

        let signingKey = deriveSigningKey(
            secretAccessKey: credentials.secretAccessKey,
            dateStamp: dateStamp,
            region: region,
            service: service
        )
        let signature = hmacSHA256Hex(key: signingKey, data: Data(stringToSign.utf8))
        let authorization =
            "AWS4-HMAC-SHA256 Credential=\(credentials.accessKeyID)/\(credentialScope), "
            + "SignedHeaders=\(signedHeaders), Signature=\(signature)"

        return SignedRequestComponents(
            canonicalRequest: canonicalRequest,
            stringToSign: stringToSign,
            signedHeaders: signedHeaders,
            signature: signature,
            authorizationHeader: authorization,
            amzDate: amzDate,
            payloadHash: payloadHash
        )
    }

    public static func signRequest(
        _ request: inout URLRequest,
        queryItems: [(String, String)] = [],
        payloadHash: String,
        credentials: S3Credentials,
        region: String,
        service: String = "s3",
        date: Date = Date()
    ) {
        guard let url = request.url else { return }
        let hostHeader: String
        if let port = url.port,
            !(url.scheme?.lowercased() == "https" && port == 443),
            !(url.scheme?.lowercased() == "http" && port == 80)
        {
            hostHeader = "\(url.host ?? ""):\(port)"
        } else {
            hostHeader = url.host ?? ""
        }
        request.setValue(hostHeader, forHTTPHeaderField: "Host")

        var headersToSign: [String: String] = ["host": hostHeader]
        if let existing = request.allHTTPHeaderFields {
            for (k, v) in existing {
                let lower = k.lowercased()
                if lower == "authorization" { continue }
                headersToSign[lower] = v
            }
        }

        let rawPath = url.path.isEmpty ? "/" : url.path
        let components = computeSignature(
            method: request.httpMethod ?? "GET",
            canonicalURIPath: rawPath,
            queryItems: queryItems,
            headers: headersToSign,
            payloadHash: payloadHash,
            credentials: credentials,
            region: region,
            service: service,
            date: date
        )
        request.setValue(components.amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(components.payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        if let token = credentials.sessionToken, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "x-amz-security-token")
        }
        request.setValue(components.authorizationHeader, forHTTPHeaderField: "Authorization")
    }
}

// MARK: - S3 XML Parsing & Assembly

public enum S3XMLCodec: Sendable {
    public static func parseListBuckets(data: Data) throws -> [S3BucketInfo] {
        let delegate = S3ListBucketsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw FileOpError(
                message: GotooL10n.text("s3.error.invalidXML", defaultValue: "Failed to parse S3 XML response")
            )
        }
        return delegate.buckets
    }

    public static func parseListObjectsV2(data: Data) throws -> S3ListObjectsPage {
        let delegate = S3ListObjectsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw FileOpError(
                message: GotooL10n.text("s3.error.invalidXML", defaultValue: "Failed to parse S3 XML response")
            )
        }
        return S3ListObjectsPage(
            objects: delegate.objects,
            commonPrefixes: delegate.commonPrefixes,
            isTruncated: delegate.isTruncated,
            nextContinuationToken: delegate.nextContinuationToken
        )
    }

    public static func parseInitiateMultipartUpload(data: Data) throws -> String {
        let delegate = S3SimpleTagXMLDelegate(targetTags: ["UploadId"])
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let uploadID = delegate.values["UploadId"], !uploadID.isEmpty else {
            throw FileOpError(
                message: GotooL10n.text(
                    "s3.error.missingUploadID",
                    defaultValue: "S3 multipart upload initiation did not return an UploadId"
                )
            )
        }
        return uploadID
    }

    public static func parseErrorResponse(data: Data) -> S3ErrorResponse? {
        let delegate = S3SimpleTagXMLDelegate(targetTags: ["Code", "Message"])
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        let code = delegate.values["Code"] ?? ""
        let message = delegate.values["Message"] ?? ""
        guard !code.isEmpty || !message.isEmpty else { return nil }
        return S3ErrorResponse(code: code, message: message)
    }

    public static func buildCompleteMultipartUploadXML(parts: [S3CompletedPart]) -> Data {
        let sorted = parts.sorted { $0.partNumber < $1.partNumber }
        var lines: [String] = ["<CompleteMultipartUpload>"]
        for part in sorted {
            let escapedETag = xmlEscape(part.eTag)
            lines.append("  <Part>")
            lines.append("    <PartNumber>\(part.partNumber)</PartNumber>")
            lines.append("    <ETag>\(escapedETag)</ETag>")
            lines.append("  </Part>")
        }
        lines.append("</CompleteMultipartUpload>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class S3ListBucketsXMLDelegate: NSObject, XMLParserDelegate {
    var buckets: [S3BucketInfo] = []
    private var inBucket = false
    private var currentElement = ""
    private var currentText = ""
    private var currentName = ""
    private var currentDate: Date?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        currentText = ""
        if elementName == "Bucket" {
            inBucket = true
            currentName = ""
            currentDate = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if inBucket {
            if elementName == "Name" {
                currentName = trimmed
            } else if elementName == "CreationDate" {
                currentDate = LockedISO8601DateParser.parse(trimmed)
            } else if elementName == "Bucket" {
                if !currentName.isEmpty {
                    buckets.append(S3BucketInfo(name: currentName, creationDate: currentDate))
                }
                inBucket = false
            }
        }
        currentElement = ""
        currentText = ""
    }
}

private final class S3ListObjectsXMLDelegate: NSObject, XMLParserDelegate {
    var objects: [S3ObjectInfo] = []
    var commonPrefixes: [String] = []
    var isTruncated = false
    var nextContinuationToken: String?

    private var inContents = false
    private var inCommonPrefixes = false
    private var currentText = ""
    private var currentKey = ""
    private var currentSize: Int64 = 0
    private var currentDate: Date?
    private var currentETag: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        if elementName == "Contents" {
            inContents = true
            currentKey = ""
            currentSize = 0
            currentDate = nil
            currentETag = nil
        } else if elementName == "CommonPrefixes" {
            inCommonPrefixes = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let value = currentText
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if inContents {
            switch elementName {
            case "Key":
                currentKey = value
            case "Size":
                currentSize = Int64(trimmed) ?? 0
            case "LastModified":
                currentDate = LockedISO8601DateParser.parse(trimmed)
            case "ETag":
                currentETag = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            case "Contents":
                if !currentKey.isEmpty {
                    objects.append(
                        S3ObjectInfo(
                            key: currentKey,
                            size: currentSize,
                            lastModified: currentDate,
                            eTag: currentETag
                        )
                    )
                }
                inContents = false
            default:
                break
            }
        } else if inCommonPrefixes {
            if elementName == "Prefix" && !value.isEmpty {
                commonPrefixes.append(value)
            } else if elementName == "CommonPrefixes" {
                inCommonPrefixes = false
            }
        } else {
            switch elementName {
            case "IsTruncated":
                isTruncated = trimmed.lowercased() == "true"
            case "NextContinuationToken":
                if !trimmed.isEmpty {
                    nextContinuationToken = trimmed
                }
            default:
                break
            }
        }
        currentText = ""
    }
}

private final class S3SimpleTagXMLDelegate: NSObject, XMLParserDelegate {
    let targetTags: Set<String>
    var values: [String: String] = [:]
    private var currentText = ""

    init(targetTags: Set<String>) {
        self.targetTags = targetTags
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if targetTags.contains(elementName) {
            values[elementName] = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        currentText = ""
    }
}

// MARK: - S3 Client

public final class S3Client: Sendable {
    public static let defaultMultipartThresholdBytes: Int64 = 5 * 1024 * 1024
    public static let defaultMultipartPartSizeBytes: Int = 5 * 1024 * 1024

    public typealias DataSender = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let customSender: DataSender?
    private let multipartThresholdBytes: Int64
    private let multipartPartSizeBytes: Int

    public init(
        dataSender: DataSender? = nil,
        multipartThresholdBytes: Int64 = S3Client.defaultMultipartThresholdBytes,
        multipartPartSizeBytes: Int = S3Client.defaultMultipartPartSizeBytes
    ) {
        self.customSender = dataSender
        self.multipartThresholdBytes = max(1, multipartThresholdBytes)
        self.multipartPartSizeBytes = max(1, multipartPartSizeBytes)
    }

    // MARK: - Keychain Credential Helpers

    public static func loadCredentials(
        for config: ServerConnectionConfig,
        passwordOverride: String? = nil,
        sessionTokenOverride: String? = nil
    ) -> S3Credentials {
        let secret = passwordOverride ?? KeychainHelper.loadPassword(account: config.id.uuidString) ?? ""
        let token: String?
        if let sessionTokenOverride {
            let trimmed = sessionTokenOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            token = trimmed.isEmpty ? nil : trimmed
        } else {
            token = KeychainHelper.loadPassword(account: config.effectiveS3SessionTokenAccountKey)
        }
        return S3Credentials(
            accessKeyID: config.username.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: secret,
            sessionToken: token
        )
    }

    public static func loadSessionToken(for config: ServerConnectionConfig) -> String? {
        KeychainHelper.loadPassword(account: config.effectiveS3SessionTokenAccountKey)
    }

    @discardableResult
    public static func saveSessionToken(_ token: String?, for config: ServerConnectionConfig) -> Bool {
        let key = config.effectiveS3SessionTokenAccountKey
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            KeychainHelper.deletePassword(account: key)
            return true
        }
        return KeychainHelper.savePassword(trimmed, account: key)
    }

    public static func deleteCredentials(for config: ServerConnectionConfig) {
        KeychainHelper.deletePassword(account: config.id.uuidString)
        KeychainHelper.deletePassword(account: config.effectiveS3SessionTokenAccountKey)
    }

    // MARK: - Path & Endpoint Helpers

    public static func splitBucketAndKey(
        config: ServerConnectionConfig,
        remotePath: String
    ) -> (bucket: String?, key: String) {
        let normalized = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let configuredBucket = config.s3Bucket?.trimmingCharacters(in: .whitespacesAndNewlines),
            !configuredBucket.isEmpty
        {
            return (configuredBucket, normalized)
        }
        if normalized.isEmpty {
            return (nil, "")
        }
        let parts = normalized.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = parts.first else {
            return (nil, "")
        }
        let bucket = String(first)
        let key = parts.count > 1 ? String(parts[1]) : ""
        return (bucket, key)
    }

    public static func buildEndpointURL(
        config: ServerConnectionConfig,
        bucket: String?,
        key: String = "",
        queryItems: [(String, String)] = []
    ) -> URL? {
        let scheme = config.useTLS ? "https" : "http"
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return nil }

        let usePathStyle = config.s3UsePathStyle || isIPOrLoopbackHost(trimmedHost) || bucket == nil
        let targetHost: String
        let rawPath: String

        let trimmedKey = key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let bucket, !bucket.isEmpty {
            if usePathStyle {
                targetHost = trimmedHost
                rawPath = trimmedKey.isEmpty ? "/\(bucket)" : "/\(bucket)/\(trimmedKey)"
            } else {
                targetHost = "\(bucket).\(trimmedHost)"
                rawPath = trimmedKey.isEmpty ? "/" : "/\(trimmedKey)"
            }
        } else {
            targetHost = trimmedHost
            rawPath = "/"
        }

        let isDefaultPort = (config.useTLS && config.port == 443) || (!config.useTLS && config.port == 80)
        let portString = isDefaultPort ? "" : ":\(config.port)"
        let encodedPath = S3SigV4Signer.canonicalURI(forPath: rawPath)
        let query = S3SigV4Signer.canonicalQueryString(from: queryItems)
        let queryPart = query.isEmpty ? "" : "?\(query)"
        return URL(string: "\(scheme)://\(targetHost)\(portString)\(encodedPath)\(queryPart)")
    }

    private static func isIPOrLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" {
            return true
        }
        let octets = lower.split(separator: ".")
        if octets.count == 4, octets.allSatisfy({ Int($0) != nil }) {
            return true
        }
        return lower.contains(":")
    }

    // MARK: - Core Operations

    public func listBuckets(
        config: ServerConnectionConfig,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> [S3BucketInfo] {
        guard let url = Self.buildEndpointURL(config: config, bucket: nil) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "GET"
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "ListBuckets")
        return try S3XMLCodec.parseListBuckets(data: data)
    }

    public func listObjectsV2Page(
        config: ServerConnectionConfig,
        bucket: String,
        prefix: String,
        delimiter: String? = "/",
        continuationToken: String? = nil,
        maxKeys: Int = 1000,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> S3ListObjectsPage {
        var queryItems: [(String, String)] = [
            ("list-type", "2"),
            ("max-keys", "\(max(1, min(1000, maxKeys)))"),
        ]
        if let delimiter, !delimiter.isEmpty {
            queryItems.append(("delimiter", delimiter))
        }
        if !prefix.isEmpty {
            queryItems.append(("prefix", prefix))
        }
        if let continuationToken, !continuationToken.isEmpty {
            queryItems.append(("continuation-token", continuationToken))
        }
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, queryItems: queryItems) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "GET"
        S3SigV4Signer.signRequest(
            &request,
            queryItems: queryItems,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "ListObjectsV2")
        return try S3XMLCodec.parseListObjectsV2(data: data)
    }

    public func listDirectoryEntries(
        config: ServerConnectionConfig,
        remotePath: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> [FileEntry] {
        let (bucketOpt, keyPath) = Self.splitBucketAndKey(config: config, remotePath: remotePath)
        guard let bucket = bucketOpt, !bucket.isEmpty else {
            let buckets = try await listBuckets(config: config, credentials: credentials, tailscaleRoute: tailscaleRoute)
            return buckets.map { bucketInfo in
                let path = "/\(bucketInfo.name)"
                return FileEntry(
                    url: RemoteLocationURL.make(serverID: config.id, remotePath: path),
                    name: bucketInfo.name,
                    isDirectory: true,
                    modificationDate: bucketInfo.creationDate,
                    creationDate: bucketInfo.creationDate,
                    localizedKind: "S3 Bucket",
                    isRemote: true
                )
            }
        }

        let normalizedPrefix: String
        if keyPath.isEmpty {
            normalizedPrefix = ""
        } else {
            normalizedPrefix = keyPath.hasSuffix("/") ? keyPath : "\(keyPath)/"
        }

        var entries: [FileEntry] = []
        var seenPaths = Set<String>()
        var continuationToken: String?

        repeat {
            try Task.checkCancellation()
            let page = try await listObjectsV2Page(
                config: config,
                bucket: bucket,
                prefix: normalizedPrefix,
                delimiter: "/",
                continuationToken: continuationToken,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )

            for commonPrefix in page.commonPrefixes {
                let trimmed = commonPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let folderName = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
                guard !folderName.isEmpty else { continue }
                let entryRemotePath = makeRemotePath(config: config, bucket: bucket, key: trimmed)
                guard seenPaths.insert(entryRemotePath).inserted else { continue }
                entries.append(
                    FileEntry(
                        url: RemoteLocationURL.make(serverID: config.id, remotePath: entryRemotePath),
                        name: folderName,
                        isDirectory: true,
                        localizedKind: "Folder",
                        isRemote: true
                    )
                )
            }

            for object in page.objects {
                if object.key == normalizedPrefix || object.key.hasSuffix("/") {
                    continue
                }
                let relativeKey =
                    normalizedPrefix.isEmpty
                    ? object.key
                    : (object.key.hasPrefix(normalizedPrefix) ? String(object.key.dropFirst(normalizedPrefix.count)) : object.key)
                let fileName = relativeKey.split(separator: "/").last.map(String.init) ?? relativeKey
                guard !fileName.isEmpty else { continue }
                let entryRemotePath = makeRemotePath(config: config, bucket: bucket, key: object.key)
                guard seenPaths.insert(entryRemotePath).inserted else { continue }
                entries.append(
                    FileEntry(
                        url: RemoteLocationURL.make(serverID: config.id, remotePath: entryRemotePath),
                        name: fileName,
                        isDirectory: false,
                        fileSize: object.size,
                        modificationDate: object.lastModified,
                        isRemote: true,
                        remoteMD5Checksum: object.eTag
                    )
                )
            }

            continuationToken = page.isTruncated ? page.nextContinuationToken : nil
        } while continuationToken != nil

        return entries
    }

    public func headObject(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> S3ObjectInfo {
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "HEAD"
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "HeadObject")
        let size = Int64(response.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
        let eTag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let contentType = response.value(forHTTPHeaderField: "Content-Type")
        return S3ObjectInfo(key: key, size: size, lastModified: nil, eTag: eTag, contentType: contentType)
    }

    public func getObjectData(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> Data {
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "GET"
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "GetObject")
        return data
    }

    public func downloadObject(
        config: ServerConnectionConfig,
        remotePath: String,
        to destination: URL,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async throws {
        let (bucketOpt, key) = Self.splitBucketAndKey(config: config, remotePath: remotePath)
        guard let bucket = bucketOpt, !bucket.isEmpty, !key.isEmpty else {
            throw FileOpError(message: GotooL10n.text("s3.error.missingBucketOrKey", defaultValue: "Missing S3 bucket or object key"))
        }
        let data = try await getObjectData(
            config: config,
            bucket: bucket,
            key: key,
            credentials: credentials,
            tailscaleRoute: tailscaleRoute
        )
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        let count = Int64(data.count)
        onProgress?(1.0, count, count)
    }

    public func putObject(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        data: Data,
        contentType: String = "application/octet-stream",
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> String? {
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        let payloadHash = S3SigV4Signer.sha256Hex(data)
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
        request.httpBody = data
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: payloadHash,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (respData, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: respData, action: "PutObject")
        return response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    public func uploadFile(
        config: ServerConnectionConfig,
        localURL: URL,
        remotePath: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async throws {
        let (bucketOpt, key) = Self.splitBucketAndKey(config: config, remotePath: remotePath)
        guard let bucket = bucketOpt, !bucket.isEmpty, !key.isEmpty else {
            throw FileOpError(message: GotooL10n.text("s3.error.missingBucketOrKey", defaultValue: "Missing S3 bucket or object key"))
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: localURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize <= multipartThresholdBytes {
            let data = try Data(contentsOf: localURL)
            _ = try await putObject(
                config: config,
                bucket: bucket,
                key: key,
                data: data,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            onProgress?(1.0, fileSize, fileSize)
            return
        }

        try await uploadMultipartFile(
            config: config,
            bucket: bucket,
            key: key,
            localURL: localURL,
            fileSize: fileSize,
            credentials: credentials,
            tailscaleRoute: tailscaleRoute,
            onProgress: onProgress
        )
    }

    public func uploadMultipartFile(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        localURL: URL,
        fileSize: Int64,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async throws {
        let uploadID = try await initiateMultipartUpload(
            config: config,
            bucket: bucket,
            key: key,
            credentials: credentials,
            tailscaleRoute: tailscaleRoute
        )
        do {
            let handle = try FileHandle(forReadingFrom: localURL)
            defer { try? handle.close() }
            var partNumber = 1
            var uploadedBytes: Int64 = 0
            var completedParts: [S3CompletedPart] = []

            while true {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: multipartPartSizeBytes), !chunk.isEmpty else {
                    break
                }
                let eTag = try await uploadPart(
                    config: config,
                    bucket: bucket,
                    key: key,
                    uploadID: uploadID,
                    partNumber: partNumber,
                    data: chunk,
                    credentials: credentials,
                    tailscaleRoute: tailscaleRoute
                )
                completedParts.append(S3CompletedPart(partNumber: partNumber, eTag: eTag))
                uploadedBytes += Int64(chunk.count)
                let fraction = fileSize > 0 ? min(1.0, Double(uploadedBytes) / Double(fileSize)) : 1.0
                onProgress?(fraction, uploadedBytes, fileSize)
                partNumber += 1
            }

            try await completeMultipartUpload(
                config: config,
                bucket: bucket,
                key: key,
                uploadID: uploadID,
                parts: completedParts,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
        } catch {
            try? await abortMultipartUpload(
                config: config,
                bucket: bucket,
                key: key,
                uploadID: uploadID,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            throw error
        }
    }

    public func initiateMultipartUpload(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> String {
        let queryItems = [("uploads", "")]
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key, queryItems: queryItems) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        S3SigV4Signer.signRequest(
            &request,
            queryItems: queryItems,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "CreateMultipartUpload")
        return try S3XMLCodec.parseInitiateMultipartUpload(data: data)
    }

    public func uploadPart(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        uploadID: String,
        partNumber: Int,
        data: Data,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> String {
        let queryItems = [
            ("partNumber", "\(partNumber)"),
            ("uploadId", uploadID),
        ]
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key, queryItems: queryItems) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        let payloadHash = S3SigV4Signer.sha256Hex(data)
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "PUT"
        request.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
        request.httpBody = data
        S3SigV4Signer.signRequest(
            &request,
            queryItems: queryItems,
            payloadHash: payloadHash,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (respData, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: respData, action: "UploadPart")
        let eTag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return eTag.isEmpty ? "\"\(payloadHash)\"" : eTag
    }

    public func completeMultipartUpload(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        uploadID: String,
        parts: [S3CompletedPart],
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws {
        let queryItems = [("uploadId", uploadID)]
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key, queryItems: queryItems) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        let body = S3XMLCodec.buildCompleteMultipartUploadXML(parts: parts)
        let payloadHash = S3SigV4Signer.sha256Hex(body)
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        request.httpBody = body
        S3SigV4Signer.signRequest(
            &request,
            queryItems: queryItems,
            payloadHash: payloadHash,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (respData, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: respData, action: "CompleteMultipartUpload")
    }

    public func abortMultipartUpload(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        uploadID: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws {
        let queryItems = [("uploadId", uploadID)]
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key, queryItems: queryItems) else {
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "DELETE"
        S3SigV4Signer.signRequest(
            &request,
            queryItems: queryItems,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        _ = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
    }

    public func copyObject(
        config: ServerConnectionConfig,
        sourceBucket: String,
        sourceKey: String,
        destinationBucket: String,
        destinationKey: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws {
        guard let url = Self.buildEndpointURL(config: config, bucket: destinationBucket, key: destinationKey) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        let encodedSource = "/\(S3SigV4Signer.uriEncode(sourceBucket))/\(S3SigV4Signer.uriEncode(sourceKey, encodeSlash: false))"
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "PUT"
        request.setValue(encodedSource, forHTTPHeaderField: "x-amz-copy-source")
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "CopyObject")
    }

    public func deleteObject(
        config: ServerConnectionConfig,
        bucket: String,
        key: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws {
        guard let url = Self.buildEndpointURL(config: config, bucket: bucket, key: key) else {
            throw FileOpError(message: GotooL10n.text("s3.error.invalidEndpoint", defaultValue: "Invalid S3 endpoint URL"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "DELETE"
        S3SigV4Signer.signRequest(
            &request,
            payloadHash: S3SigV4Signer.emptyPayloadSHA256,
            credentials: credentials,
            region: config.effectiveS3Region
        )
        let (data, response) = try await send(request, config: config, tailscaleRoute: tailscaleRoute)
        try validateHTTP(response: response, data: data, action: "DeleteObject")
    }

    public func createFolder(
        config: ServerConnectionConfig,
        remotePath: String,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws {
        let (bucketOpt, key) = Self.splitBucketAndKey(config: config, remotePath: remotePath)
        guard let bucket = bucketOpt, !bucket.isEmpty, !key.isEmpty else {
            throw FileOpError(message: GotooL10n.text("s3.error.missingBucketOrKey", defaultValue: "Missing S3 bucket or object key"))
        }
        let folderKey = key.hasSuffix("/") ? key : "\(key)/"
        _ = try await putObject(
            config: config,
            bucket: bucket,
            key: folderKey,
            data: Data(),
            contentType: "application/x-directory",
            credentials: credentials,
            tailscaleRoute: tailscaleRoute
        )
    }

    public func testConnection(
        config: ServerConnectionConfig,
        credentials: S3Credentials,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) async throws -> String {
        if let bucket = config.s3Bucket, !bucket.isEmpty {
            let page = try await listObjectsV2Page(
                config: config,
                bucket: bucket,
                prefix: "",
                delimiter: "/",
                maxKeys: 1,
                credentials: credentials,
                tailscaleRoute: tailscaleRoute
            )
            let count = page.objects.count + page.commonPrefixes.count
            return String(
                format: GotooL10n.text("s3.test.bucketSuccess", defaultValue: "Connected to S3 bucket %@ (%lld items sampled)"),
                bucket,
                Int64(count)
            )
        }
        let buckets = try await listBuckets(config: config, credentials: credentials, tailscaleRoute: tailscaleRoute)
        return String(
            format: GotooL10n.text("s3.test.serviceSuccess", defaultValue: "Connected to S3 (%lld buckets)"),
            Int64(buckets.count)
        )
    }

    // MARK: - Transport & Validation

    private func makeRemotePath(config: ServerConnectionConfig, bucket: String, key: String) -> String {
        let trimmed = key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let configuredBucket = config.s3Bucket, !configuredBucket.isEmpty {
            return trimmed.isEmpty ? "/" : "/\(trimmed)"
        }
        return trimmed.isEmpty ? "/\(bucket)" : "/\(bucket)/\(trimmed)"
    }

    internal static func makeURLSession(
        for request: URLRequest,
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?
    ) -> URLSession {
        let sessionConfig = NetworkService.makeWebDAVConfiguration(
            tailscaleRoute: tailscaleRoute,
            timeoutInterval: request.timeoutInterval
        )
        let allowInsecureTLS = config.useTLS && config.allowInsecureTLS
        if allowInsecureTLS || tailscaleRoute != nil {
            let delegateHost = request.url?.host ?? config.host
            let delegate = WebDAVSessionDelegate(
                host: delegateHost,
                allowInsecureTLS: allowInsecureTLS,
                tailscaleRoute: tailscaleRoute
            )
            return URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
        }
        return URLSession(configuration: sessionConfig)
    }

    private func send(
        _ request: URLRequest,
        config: ServerConnectionConfig,
        tailscaleRoute: TailscaleDialRoute?
    ) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let hostLabel = request.url?.host ?? config.host
        let pathOnly = request.url?.path ?? "/"
        ProtocolTranscriptStore.shared.record(
            protocolKind: .s3,
            direction: .command,
            host: hostLabel,
            message: "\(method) \(pathOnly)"
        )
        do {
            let result: (Data, HTTPURLResponse)
            if let customSender {
                result = try await customSender(request)
            } else {
                let session = Self.makeURLSession(
                    for: request,
                    config: config,
                    tailscaleRoute: tailscaleRoute
                )
                defer { session.finishTasksAndInvalidate() }
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw FileOpError(message: GotooL10n.text("s3.error.invalidResponse", defaultValue: "Invalid HTTP response from S3 endpoint"))
                }
                result = (data, http)
            }
            let ok = (200...299).contains(result.1.statusCode)
            ProtocolTranscriptStore.shared.record(
                protocolKind: .s3,
                direction: ok ? .response : .error,
                host: hostLabel,
                message: "HTTP \(result.1.statusCode) (\(result.0.count) bytes) \(method) \(pathOnly)"
            )
            return result
        } catch {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .s3,
                direction: .error,
                host: hostLabel,
                message: "\(method) \(pathOnly) failed: \(error.localizedDescription)"
            )
            throw error
        }
    }

    private func validateHTTP(response: HTTPURLResponse, data: Data, action: String) throws {
        guard (200...299).contains(response.statusCode) else {
            if let s3Error = S3XMLCodec.parseErrorResponse(data: data) {
                throw FileOpError(
                    message: "S3 \(action) failed (HTTP \(response.statusCode) \(s3Error.code)): \(s3Error.message)"
                )
            }
            throw FileOpError(message: "S3 \(action) failed (HTTP \(response.statusCode))")
        }
    }
}
