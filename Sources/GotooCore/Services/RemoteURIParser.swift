import Foundation

/// Parsed representation of a remote server URI such as `sftp://user@host:2222/var/www`,
/// `ftps://host/pub`, `webdavs://host/files`, or `smb://host/share`.
///
/// Embedded passwords are kept in memory only and excluded from `redactedDisplayURI`
/// and `description` so credentials never leak into logs, history, or status banners.
public struct ParsedRemoteURI: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let scheme: String
    public let kind: ServerProtocolKind
    public let host: String
    public let port: Int
    public let hasExplicitPort: Bool
    public let username: String?
    public let password: String?
    public let remotePath: String
    public let useTLS: Bool

    public init(
        scheme: String,
        kind: ServerProtocolKind,
        host: String,
        port: Int,
        hasExplicitPort: Bool,
        username: String?,
        password: String?,
        remotePath: String,
        useTLS: Bool
    ) {
        self.scheme = scheme
        self.kind = kind
        self.host = host
        self.port = port
        self.hasExplicitPort = hasExplicitPort
        self.username = username
        self.password = password
        self.remotePath = remotePath
        self.useTLS = useTLS
    }

    /// Host formatted for URI display, wrapping IPv6 literals in square brackets.
    public var formattedHost: String {
        if host.contains(":"), !(host.hasPrefix("[") && host.hasSuffix("]")) {
            return "[\(host)]"
        }
        return host
    }

    /// URI string with any embedded password stripped.
    public var redactedDisplayURI: String {
        let userPrefix: String
        if let username, !username.isEmpty {
            userPrefix = "\(username)@"
        } else {
            userPrefix = ""
        }
        let defaultPort = RemoteURIParser.defaultPort(forScheme: scheme)
        let portSuffix = (hasExplicitPort || port != defaultPort) ? ":\(port)" : ""
        let pathSuffix: String
        if kind == .ssh, remotePath.isEmpty {
            pathSuffix = ""
        } else if remotePath.isEmpty {
            pathSuffix = "/"
        } else if remotePath.hasPrefix("/") {
            pathSuffix = remotePath
        } else {
            pathSuffix = "/\(remotePath)"
        }
        return "\(scheme)://\(userPrefix)\(formattedHost)\(portSuffix)\(pathSuffix)"
    }

    public var description: String {
        redactedDisplayURI
    }

    /// Builds an ephemeral `ServerConnectionConfig` for transient remote sessions.
    public func makeTransientConfig(id: UUID = UUID()) -> ServerConnectionConfig {
        let displayName: String
        if let username, !username.isEmpty {
            displayName = "\(username)@\(formattedHost)"
        } else {
            displayName = formattedHost
        }
        return ServerConnectionConfig(
            id: id,
            name: displayName,
            kind: kind,
            host: host,
            port: port,
            username: username ?? "",
            basePath: remotePath,
            useTLS: useTLS
        )
    }

    /// Finds an existing saved server matching protocol, host, port, and username.
    public func matchingSavedServer(in savedServers: [ServerConnectionConfig]) -> ServerConnectionConfig? {
        let normalizedHost = host.lowercased()
        let normalizedUser = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let endpointMatches = savedServers.filter { server in
            guard server.kind == kind,
                server.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedHost,
                server.port == port
            else {
                return false
            }
            if kind == .webdav || kind == .ftp {
                return server.useTLS == useTLS
            }
            return true
        }

        if !normalizedUser.isEmpty {
            return endpointMatches.first {
                $0.username.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedUser
            }
        }

        if let anonymousMatch = endpointMatches.first(where: {
            $0.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return anonymousMatch
        }

        if endpointMatches.count == 1 {
            return endpointMatches[0]
        }

        return nil
    }
}

/// Errors produced when parsing a remote server URI.
public enum RemoteURIParseError: Error, Equatable, Sendable {
    case missingScheme
    case unsupportedScheme(String)
    case missingHost
    case invalidPort(String)
    case invalidURI

    public var localizedMessage: String {
        switch self {
        case .missingScheme:
            return GotooL10n.text(
                "remoteURI.error.missingScheme",
                defaultValue: "Remote URI is missing a protocol scheme (for example sftp:// or smb://)"
            )
        case .unsupportedScheme(let scheme):
            return String(
                format: GotooL10n.text(
                    "remoteURI.error.unsupportedScheme",
                    defaultValue: "Unsupported remote protocol scheme: %@"
                ),
                scheme
            )
        case .missingHost:
            return GotooL10n.text(
                "remoteURI.error.missingHost",
                defaultValue: "Remote URI is missing a host address"
            )
        case .invalidPort(let rawPort):
            return String(
                format: GotooL10n.text(
                    "remoteURI.error.invalidPort",
                    defaultValue: "Invalid port \"%@\". Enter a number between 1 and 65535."
                ),
                rawPort
            )
        case .invalidURI:
            return GotooL10n.text(
                "remoteURI.error.invalidURI",
                defaultValue: "Invalid remote server URI"
            )
        }
    }
}

/// Pure-Swift remote server URI parser backed by Foundation `URLComponents`.
public enum RemoteURIParser: Sendable {
    public static let supportedSchemes: Set<String> = [
        "sftp",
        "ssh",
        "ftp",
        "ftps",
        "smb",
        "webdav",
        "webdavs",
        "http",
        "https",
    ]

    /// Returns `true` when `rawInput` begins with a supported remote URI scheme followed by `://`.
    public static func looksLikeRemoteURI(_ rawInput: String) -> Bool {
        guard let scheme = extractExplicitScheme(rawInput) else { return false }
        return supportedSchemes.contains(scheme)
    }

    /// Parses `rawInput` only if it starts with a supported remote URI scheme; returns `nil` otherwise.
    public static func parseIfRemoteURI(_ rawInput: String) -> Result<ParsedRemoteURI, RemoteURIParseError>? {
        guard looksLikeRemoteURI(rawInput) else { return nil }
        return parse(rawInput)
    }

    /// Returns the default port for a supported URI scheme.
    public static func defaultPort(forScheme scheme: String) -> Int {
        switch scheme.lowercased() {
        case "sftp":
            return ServerProtocolKind.sftp.defaultPort
        case "ssh":
            return ServerProtocolKind.ssh.defaultPort
        case "ftp":
            return ServerProtocolKind.ftp.defaultPort
        case "ftps":
            return 990
        case "smb":
            return ServerProtocolKind.smb.defaultPort
        case "webdav", "http":
            return 80
        case "webdavs", "https":
            return ServerProtocolKind.webdav.defaultPort
        default:
            return ServerProtocolKind.webdav.defaultPort
        }
    }

    /// Parses a remote server URI into a `ParsedRemoteURI` or returns a structured `RemoteURIParseError`.
    public static func parse(_ rawInput: String) -> Result<ParsedRemoteURI, RemoteURIParseError> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let schemeRange = trimmed.range(of: "://") else {
            return .failure(.missingScheme)
        }

        let rawScheme = String(trimmed[..<schemeRange.lowerBound])
        guard isValidSchemeSyntax(rawScheme) else {
            return .failure(.missingScheme)
        }

        let scheme = rawScheme.lowercased()
        guard let spec = protocolSpec(forScheme: scheme) else {
            return .failure(.unsupportedScheme(rawScheme))
        }

        let remainder = trimmed[schemeRange.upperBound...]
        let authorityEnd = remainder.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? remainder.endIndex
        let authority = remainder[..<authorityEnd]
        guard !authority.isEmpty else {
            return .failure(.missingHost)
        }

        let hostPortPart: Substring
        if let atIndex = authority.lastIndex(of: "@") {
            hostPortPart = authority[authority.index(after: atIndex)...]
        } else {
            hostPortPart = authority
        }

        guard !hostPortPart.isEmpty else {
            return .failure(.missingHost)
        }

        let explicitPort: Int?
        if hostPortPart.hasPrefix("[") {
            guard let closingBracket = hostPortPart.firstIndex(of: "]") else {
                return .failure(.invalidURI)
            }
            let innerHost = hostPortPart[hostPortPart.index(after: hostPortPart.startIndex)..<closingBracket]
            guard !innerHost.isEmpty else {
                return .failure(.missingHost)
            }
            let afterBracket = hostPortPart[hostPortPart.index(after: closingBracket)...]
            if afterBracket.isEmpty {
                explicitPort = nil
            } else if afterBracket.hasPrefix(":") {
                let rawPort = String(afterBracket.dropFirst())
                guard let validPort = parseValidPort(rawPort) else {
                    return .failure(.invalidPort(rawPort))
                }
                explicitPort = validPort
            } else {
                return .failure(.invalidURI)
            }
        } else if let firstColon = hostPortPart.firstIndex(of: ":") {
            let afterFirstColon = hostPortPart[hostPortPart.index(after: firstColon)...]
            if afterFirstColon.contains(":") {
                return .failure(.invalidURI)
            }
            let hostOnly = hostPortPart[..<firstColon]
            guard !hostOnly.isEmpty else {
                return .failure(.missingHost)
            }
            let rawPort = String(afterFirstColon)
            guard let validPort = parseValidPort(rawPort) else {
                return .failure(.invalidPort(rawPort))
            }
            explicitPort = validPort
        } else {
            explicitPort = nil
        }

        guard let components = URLComponents(string: trimmed) else {
            return .failure(.invalidURI)
        }

        guard var parsedHost = components.host, !parsedHost.isEmpty else {
            return .failure(.missingHost)
        }
        if parsedHost.hasPrefix("[") && parsedHost.hasSuffix("]") && parsedHost.count >= 2 {
            parsedHost = String(parsedHost.dropFirst().dropLast())
        }
        guard !parsedHost.isEmpty else {
            return .failure(.missingHost)
        }

        let resolvedPort: Int
        if let explicitPort {
            resolvedPort = explicitPort
        } else if let componentPort = components.port {
            guard (1...65535).contains(componentPort) else {
                return .failure(.invalidPort("\(componentPort)"))
            }
            resolvedPort = componentPort
        } else {
            resolvedPort = spec.defaultPort
        }

        let username: String? = {
            guard let user = components.user, !user.isEmpty else { return nil }
            return user
        }()

        let password: String? = {
            guard let pass = components.password, !pass.isEmpty else { return nil }
            return pass
        }()

        let decodedPath = components.path
        let normalizedPath: String
        if decodedPath.isEmpty {
            normalizedPath = (spec.kind == .ssh) ? "" : "/"
        } else if decodedPath.hasPrefix("/") {
            normalizedPath = decodedPath
        } else {
            normalizedPath = "/\(decodedPath)"
        }

        return .success(
            ParsedRemoteURI(
                scheme: scheme,
                kind: spec.kind,
                host: parsedHost,
                port: resolvedPort,
                hasExplicitPort: explicitPort != nil,
                username: username,
                password: password,
                remotePath: normalizedPath,
                useTLS: spec.useTLS
            )
        )
    }

    // MARK: - Helpers

    private static func protocolSpec(forScheme scheme: String) -> (kind: ServerProtocolKind, defaultPort: Int, useTLS: Bool)? {
        switch scheme {
        case "sftp":
            return (.sftp, ServerProtocolKind.sftp.defaultPort, true)
        case "ssh":
            return (.ssh, ServerProtocolKind.ssh.defaultPort, true)
        case "ftp":
            return (.ftp, ServerProtocolKind.ftp.defaultPort, false)
        case "ftps":
            return (.ftp, 990, true)
        case "smb":
            return (.smb, ServerProtocolKind.smb.defaultPort, false)
        case "webdav", "http":
            return (.webdav, 80, false)
        case "webdavs", "https":
            return (.webdav, ServerProtocolKind.webdav.defaultPort, true)
        default:
            return nil
        }
    }

    private static func extractExplicitScheme(_ rawInput: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: "://") else { return nil }
        let candidate = String(trimmed[..<range.lowerBound])
        guard isValidSchemeSyntax(candidate) else { return nil }
        return candidate.lowercased()
    }

    private static func isValidSchemeSyntax(_ candidate: String) -> Bool {
        guard let first = candidate.unicodeScalars.first else { return false }
        let isAlpha: (UnicodeScalar) -> Bool = { scalar in
            (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
        }
        guard isAlpha(first) else { return false }
        return candidate.unicodeScalars.dropFirst().allSatisfy { scalar in
            isAlpha(scalar)
                || (scalar >= "0" && scalar <= "9")
                || scalar == "+"
                || scalar == "-"
                || scalar == "."
        }
    }

    private static func parseValidPort(_ rawPort: String) -> Int? {
        guard !rawPort.isEmpty, rawPort.allSatisfy(\.isASCII), rawPort.allSatisfy(\.isNumber) else {
            return nil
        }
        guard let value = Int(rawPort), (1...65535).contains(value) else {
            return nil
        }
        return value
    }
}
