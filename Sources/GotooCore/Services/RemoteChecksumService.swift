import Foundation
import os

/// Protocol-native remote checksum resolver for SFTP, FTP/FTPS, WebDAV, and cloud drives,
/// with explicit local streaming fallback when a remote server does not expose checksums.
public enum RemoteChecksumService {

    public enum ChecksumSource: Sendable, Equatable {
        case local
        case server(protocolLabel: String)
        case streamedFallback

        public var badgeText: String {
            switch self {
            case .local:
                return GotooL10n.text("remoteChecksum.source.local", defaultValue: "Local")
            case .server(let protocolLabel):
                return String(
                    format: GotooL10n.text("remoteChecksum.source.serverFormat", defaultValue: "Server · %@"),
                    protocolLabel
                )
            case .streamedFallback:
                return GotooL10n.text("remoteChecksum.source.streamed", defaultValue: "Streamed Locally")
            }
        }
    }

    public struct RemoteChecksumResult: Sendable, Equatable {
        public let fileName: String
        public let byteCount: Int64?
        public let digests: [ChecksumAlgorithm: String]
        public let source: ChecksumSource
        public let unavailableReason: String?

        public init(
            fileName: String,
            byteCount: Int64? = nil,
            digests: [ChecksumAlgorithm: String],
            source: ChecksumSource,
            unavailableReason: String? = nil
        ) {
            self.fileName = fileName
            self.byteCount = byteCount
            var normalized: [ChecksumAlgorithm: String] = [:]
            for (algo, raw) in digests {
                if let valid = RemoteChecksumService.normalizedHexDigest(raw, for: algo) {
                    normalized[algo] = valid
                }
            }
            self.digests = normalized
            self.source = source
            self.unavailableReason = unavailableReason
        }

        public func digest(for algorithm: ChecksumAlgorithm) -> String? {
            digests[algorithm]
        }

        public var isComplete: Bool {
            ChecksumAlgorithm.allCases.allSatisfy { digests[$0] != nil }
        }

        public func matchingAlgorithm(for expected: String) -> ChecksumAlgorithm? {
            let needle = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { return nil }
            for algo in ChecksumAlgorithm.allCases {
                if let val = digests[algo], val.lowercased() == needle {
                    return algo
                }
            }
            return nil
        }

        public var asFileHashResult: FileHashResult {
            FileHashResult(
                fileName: fileName,
                byteCount: byteCount ?? 0,
                md5: digests[.md5] ?? "",
                sha1: digests[.sha1] ?? "",
                sha256: digests[.sha256] ?? "",
                sha384: digests[.sha384] ?? "",
                sha512: digests[.sha512] ?? "",
                crc32: digests[.crc32] ?? ""
            )
        }
    }

    public enum RemoteChecksumResolution: Sendable, Equatable {
        case resolved(RemoteChecksumResult)
        case serverUnsupported(reason: String)
        case cancelled
        case failed(FileOpError)

        public static func == (lhs: RemoteChecksumResolution, rhs: RemoteChecksumResolution) -> Bool {
            switch (lhs, rhs) {
            case (.resolved(let a), .resolved(let b)):
                return a == b
            case (.serverUnsupported(let a), .serverUnsupported(let b)):
                return a == b
            case (.cancelled, .cancelled):
                return true
            case (.failed(let a), .failed(let b)):
                return a.message == b.message
            default:
                return false
            }
        }
    }

    public enum FTPChecksumCapability: String, Hashable, Sendable {
        case hashSHA256
        case hashSHA1
        case hashMD5
        case hashCRC32
        case hashSHA512
        case xsha256
        case xsha1
        case xmd5
        case xcrc
    }

    // MARK: - Hex Normalization

    public static func normalizedHexDigest(_ raw: String, for algorithm: ChecksumAlgorithm) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == algorithm.expectedHexLength else { return nil }
        guard
            trimmed.unicodeScalars.allSatisfy({
                ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
            })
        else {
            return nil
        }
        return trimmed
    }

    // MARK: - Unified Entry Point

    public static func resolveChecksums(
        for target: HashTarget,
        algorithms: [ChecksumAlgorithm] = ChecksumAlgorithm.allCases,
        timeoutSeconds: TimeInterval = 30,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> RemoteChecksumResolution {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }

        switch target.location {
        case .local(let url, _):
            let res = await BlockingIOExecutor.run(qos: .userInitiated) {
                FileService.computeHashes(for: url, isCancelled: isCancelled)
            }
            if isCancelled() || Task.isCancelled {
                return .cancelled
            }
            switch res {
            case .success(let h):
                return .resolved(
                    RemoteChecksumResult(
                        fileName: h.fileName,
                        byteCount: h.byteCount,
                        digests: [
                            .md5: h.md5,
                            .sha1: h.sha1,
                            .sha256: h.sha256,
                            .sha384: h.sha384,
                            .sha512: h.sha512,
                            .crc32: h.crc32,
                        ],
                        source: .local
                    )
                )
            case .failure(let err):
                return .failed(err)
            }

        case .sftp(let config, let remotePath, let password, let tailscaleRoute):
            return await resolveSFTPChecksums(
                config: config,
                remotePath: remotePath,
                displayName: target.displayName,
                byteCount: target.byteCount,
                password: password,
                tailscaleRoute: tailscaleRoute,
                algorithms: algorithms,
                timeoutSeconds: timeoutSeconds,
                isCancelled: isCancelled
            )

        case .ftp(let config, let remotePath, let password, let tailscaleRoute):
            return await resolveFTPChecksums(
                config: config,
                remotePath: remotePath,
                displayName: target.displayName,
                byteCount: target.byteCount,
                password: password,
                tailscaleRoute: tailscaleRoute,
                algorithms: algorithms,
                timeoutSeconds: timeoutSeconds,
                isCancelled: isCancelled
            )

        case .webdav(let config, let remotePath, let password, let tailscaleRoute):
            return await resolveWebDAVChecksums(
                config: config,
                remotePath: remotePath,
                displayName: target.displayName,
                byteCount: target.byteCount,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeoutSeconds,
                isCancelled: isCancelled
            )

        case .cloud(let account, _, _, let cachedMD5, let materializedLocalURL):
            if let md5 = cachedMD5, let normalized = normalizedHexDigest(md5, for: .md5) {
                let reason = GotooL10n.text(
                    "remoteChecksum.cloud.md5OnlyNote",
                    defaultValue: "Only MD5 is provided by cloud metadata. Stream locally to calculate SHA-1/SHA-256/SHA-512/CRC32."
                )
                return .resolved(
                    RemoteChecksumResult(
                        fileName: target.displayName,
                        byteCount: target.byteCount,
                        digests: [.md5: normalized],
                        source: .server(protocolLabel: account.provider.displayName),
                        unavailableReason: reason
                    )
                )
            }
            if let localURL = materializedLocalURL, FileManager.default.fileExists(atPath: localURL.path) {
                let res = await BlockingIOExecutor.run(qos: .userInitiated) {
                    FileService.computeHashes(for: localURL, isCancelled: isCancelled)
                }
                if isCancelled() || Task.isCancelled {
                    return .cancelled
                }
                switch res {
                case .success(let h):
                    return .resolved(
                        RemoteChecksumResult(
                            fileName: target.displayName,
                            byteCount: h.byteCount,
                            digests: [
                                .md5: h.md5,
                                .sha1: h.sha1,
                                .sha256: h.sha256,
                                .sha384: h.sha384,
                                .sha512: h.sha512,
                                .crc32: h.crc32,
                            ],
                            source: .local
                        )
                    )
                case .failure(let err):
                    return .failed(err)
                }
            }
            return .serverUnsupported(
                reason: GotooL10n.text(
                    "remoteChecksum.cloud.noMetadataDigest",
                    defaultValue: "This cloud item does not expose a server-side checksum. Stream the file locally to compute hashes."
                )
            )
        }
    }

    // MARK: - SFTP (SSH Command via SSHControlMasterPool)

    public static func buildSFTPChecksumCommand(
        remotePath: String,
        algorithms: [ChecksumAlgorithm] = ChecksumAlgorithm.allCases
    ) -> Result<String, FileOpError> {
        let validPath: String
        switch NetworkService.validateRemoteShellPath(remotePath) {
        case .success(let path):
            validPath = path
        case .failure(let err):
            return .failure(err)
        }
        let quoted = QuickLaunchService.shellQuote(validPath)
        let requested = Set(algorithms)
        var snippets: [String] = []
        snippets.append("p=\(quoted)")
        snippets.append("[ -f \"$p\" ] || { echo 'GOTOO_ERR:NOT_FOUND'; exit 2; }")

        if requested.contains(.sha256) {
            snippets.append(
                "(command -v sha256sum >/dev/null 2>&1 && printf 'GOTOO_SHA256:' && sha256sum -- \"$p\" | awk '{print $1}')"
                    + " || (command -v shasum >/dev/null 2>&1 && printf 'GOTOO_SHA256:' && shasum -a 256 -- \"$p\" | awk '{print $1}')"
                    + " || true"
            )
        }
        if requested.contains(.md5) {
            snippets.append(
                "(command -v md5sum >/dev/null 2>&1 && printf 'GOTOO_MD5:' && md5sum -- \"$p\" | awk '{print $1}')"
                    + " || (command -v md5 >/dev/null 2>&1 && printf 'GOTOO_MD5:' && md5 -q -- \"$p\")"
                    + " || true"
            )
        }
        if requested.contains(.sha1) {
            snippets.append(
                "(command -v sha1sum >/dev/null 2>&1 && printf 'GOTOO_SHA1:' && sha1sum -- \"$p\" | awk '{print $1}')"
                    + " || (command -v shasum >/dev/null 2>&1 && printf 'GOTOO_SHA1:' && shasum -a 1 -- \"$p\" | awk '{print $1}')"
                    + " || true"
            )
        }
        if requested.contains(.sha384) {
            snippets.append(
                "(command -v sha384sum >/dev/null 2>&1 && printf 'GOTOO_SHA384:' && sha384sum -- \"$p\" | awk '{print $1}')"
                    + " || (command -v shasum >/dev/null 2>&1 && printf 'GOTOO_SHA384:' && shasum -a 384 -- \"$p\" | awk '{print $1}')"
                    + " || true"
            )
        }
        if requested.contains(.sha512) {
            snippets.append(
                "(command -v sha512sum >/dev/null 2>&1 && printf 'GOTOO_SHA512:' && sha512sum -- \"$p\" | awk '{print $1}')"
                    + " || (command -v shasum >/dev/null 2>&1 && printf 'GOTOO_SHA512:' && shasum -a 512 -- \"$p\" | awk '{print $1}')"
                    + " || true"
            )
        }
        if requested.contains(.crc32) {
            let pyCRC32 = """
                import sys,zlib; f=open(sys.argv[1],'rb'); c=0
                while True:
                 b=f.read(65536)
                 if not b: break
                 c=zlib.crc32(b,c)
                print(format(c&0xffffffff,'08x'))
                """
            snippets.append(
                "(command -v crc32 >/dev/null 2>&1 && printf 'GOTOO_CRC32:' && crc32 -- \"$p\" | awk '{print $1}')"
                    + " || (command -v python3 >/dev/null 2>&1 && printf 'GOTOO_CRC32:' && python3 -c \"\(pyCRC32)\" \"$p\")"
                    + " || true"
            )
        }
        return .success(snippets.joined(separator: "; "))
    }

    public static func parseSFTPChecksumOutput(_ output: String) -> [ChecksumAlgorithm: String] {
        var digests: [ChecksumAlgorithm: String] = [:]
        let tagMap: [(prefix: String, algorithm: ChecksumAlgorithm)] = [
            ("GOTOO_MD5:", .md5),
            ("GOTOO_SHA1:", .sha1),
            ("GOTOO_SHA256:", .sha256),
            ("GOTOO_SHA384:", .sha384),
            ("GOTOO_SHA512:", .sha512),
            ("GOTOO_CRC32:", .crc32),
        ]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            for entry in tagMap where line.hasPrefix(entry.prefix) {
                let candidate =
                    String(line.dropFirst(entry.prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: { $0.isWhitespace })
                    .first
                    .map(String.init) ?? ""
                if let valid = normalizedHexDigest(candidate, for: entry.algorithm) {
                    digests[entry.algorithm] = valid
                }
            }
        }
        return digests
    }

    public static func resolveSFTPChecksums(
        config: ServerConnectionConfig,
        remotePath: String,
        displayName: String,
        byteCount: Int64? = nil,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        algorithms: [ChecksumAlgorithm] = ChecksumAlgorithm.allCases,
        timeoutSeconds: TimeInterval = 30,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> RemoteChecksumResolution {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        let command: String
        switch buildSFTPChecksumCommand(remotePath: remotePath, algorithms: algorithms) {
        case .success(let cmd):
            command = cmd
        case .failure(let err):
            return .failed(err)
        }

        let res = await NetworkService.runSSHCommand(
            config: config,
            remoteCommand: command,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds
        )
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        switch res {
        case .success(let output):
            if output.contains("GOTOO_ERR:NOT_FOUND") {
                return .failed(
                    FileOpError(
                        message: GotooL10n.text(
                            "remoteChecksum.error.remoteFileNotFound",
                            defaultValue: "Remote file does not exist or is not a regular file."
                        )
                    )
                )
            }
            let digests = parseSFTPChecksumOutput(output)
            guard !digests.isEmpty else {
                return .serverUnsupported(
                    reason: GotooL10n.text(
                        "remoteChecksum.sftp.noHashTools",
                        defaultValue: "The remote SFTP server does not provide standard checksum tools (sha256sum, shasum, md5sum)."
                    )
                )
            }
            let missingAny = algorithms.contains { digests[$0] == nil }
            let note =
                missingAny
                ? GotooL10n.text(
                    "remoteChecksum.sftp.partialNote",
                    defaultValue: "Some algorithms were unavailable on the remote SFTP server."
                )
                : nil
            return .resolved(
                RemoteChecksumResult(
                    fileName: displayName,
                    byteCount: byteCount,
                    digests: digests,
                    source: .server(protocolLabel: "SFTP"),
                    unavailableReason: note
                )
            )

        case .failure(let err):
            if NetworkService.isSSHShellUnavailableError(stderr: err.message) {
                return .serverUnsupported(
                    reason: GotooL10n.text(
                        "remoteChecksum.sftp.shellUnavailable",
                        defaultValue: "SSH shell command execution is disabled on this SFTP server. You can stream the file locally to compute checksums."
                    )
                )
            }
            return .failed(err)
        }
    }

    // MARK: - FTP / FTPS (FEAT + HASH / XSHA256 / XSHA1 / XMD5 / XCRC)

    public static func parseFTPFeatCapabilities(_ transcript: String) -> Set<FTPChecksumCapability> {
        var caps = Set<FTPChecksumCapability>()
        for rawLine in transcript.components(separatedBy: .newlines) {
            let cleaned = stripCurlVerbosePrefix(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let upper = cleaned.uppercased()
            if upper == "XSHA256" || upper.hasPrefix("XSHA256 ") {
                caps.insert(.xsha256)
            } else if upper == "XSHA1" || upper.hasPrefix("XSHA1 ") {
                caps.insert(.xsha1)
            } else if upper == "XMD5" || upper.hasPrefix("XMD5 ") {
                caps.insert(.xmd5)
            } else if upper == "XCRC" || upper.hasPrefix("XCRC ") {
                caps.insert(.xcrc)
            } else if upper.hasPrefix("HASH ") || upper == "HASH" {
                let tokens =
                    upper
                    .dropFirst(4)
                    .replacingOccurrences(of: "*", with: "")
                    .split { $0 == ";" || $0 == " " || $0 == "," }
                    .map(String.init)
                if tokens.isEmpty {
                    caps.insert(.hashSHA256)
                } else {
                    for token in tokens {
                        switch token {
                        case "SHA-256", "SHA256":
                            caps.insert(.hashSHA256)
                        case "SHA-1", "SHA1":
                            caps.insert(.hashSHA1)
                        case "MD5":
                            caps.insert(.hashMD5)
                        case "CRC32":
                            caps.insert(.hashCRC32)
                        case "SHA-512", "SHA512":
                            caps.insert(.hashSHA512)
                        default:
                            break
                        }
                    }
                }
            }
        }
        return caps
    }

    public static func buildFTPChecksumQuoteCommands(
        remotePath: String,
        capabilities: Set<FTPChecksumCapability>,
        requestedAlgorithms: [ChecksumAlgorithm] = ChecksumAlgorithm.allCases
    ) -> Result<[String], FileOpError> {
        let validPath: String
        switch FTPService.validateFTPRemotePath(remotePath) {
        case .success(let path):
            validPath = path
        case .failure(let err):
            return .failure(err)
        }

        let requested = Set(requestedAlgorithms)
        var commands: [String] = []

        if requested.contains(.sha256) {
            if capabilities.contains(.hashSHA256) {
                commands.append("*OPTS HASH SHA-256")
                commands.append("*HASH \(validPath)")
            } else if capabilities.contains(.xsha256) {
                commands.append("*XSHA256 \(validPath)")
            }
        }
        if requested.contains(.sha1) {
            if capabilities.contains(.hashSHA1) {
                commands.append("*OPTS HASH SHA-1")
                commands.append("*HASH \(validPath)")
            } else if capabilities.contains(.xsha1) {
                commands.append("*XSHA1 \(validPath)")
            }
        }
        if requested.contains(.md5) {
            if capabilities.contains(.hashMD5) {
                commands.append("*OPTS HASH MD5")
                commands.append("*HASH \(validPath)")
            } else if capabilities.contains(.xmd5) {
                commands.append("*XMD5 \(validPath)")
            }
        }
        if requested.contains(.sha512), capabilities.contains(.hashSHA512) {
            commands.append("*OPTS HASH SHA-512")
            commands.append("*HASH \(validPath)")
        }
        if requested.contains(.crc32) {
            if capabilities.contains(.hashCRC32) {
                commands.append("*OPTS HASH CRC32")
                commands.append("*HASH \(validPath)")
            } else if capabilities.contains(.xcrc) {
                commands.append("*XCRC \(validPath)")
            }
        }

        return .success(commands)
    }

    public static func parseFTPChecksumResponses(_ transcript: String) -> [ChecksumAlgorithm: String] {
        var digests: [ChecksumAlgorithm: String] = [:]
        var activeHashAlgo: ChecksumAlgorithm?
        var lastSentCommandAlgo: ChecksumAlgorithm?

        for rawLine in transcript.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("> ") {
                let sent = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                let upperSent = sent.uppercased()
                if upperSent.hasPrefix("OPTS HASH ") {
                    let arg = String(upperSent.dropFirst("OPTS HASH ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    activeHashAlgo = mapFTPAlgorithmToken(arg)
                } else if upperSent.hasPrefix("XSHA256 ") {
                    lastSentCommandAlgo = .sha256
                } else if upperSent.hasPrefix("XSHA1 ") {
                    lastSentCommandAlgo = .sha1
                } else if upperSent.hasPrefix("XMD5 ") {
                    lastSentCommandAlgo = .md5
                } else if upperSent.hasPrefix("XCRC ") {
                    lastSentCommandAlgo = .crc32
                } else if upperSent.hasPrefix("HASH ") {
                    lastSentCommandAlgo = activeHashAlgo
                }
                continue
            }

            let reply = stripCurlVerbosePrefix(trimmed)
            guard reply.hasPrefix("213 ") || reply.hasPrefix("250 ") else { continue }
            let body = String(reply.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }

            // RFC draft-bryan-ftpext-hash: "213 SHA-256 0-123 <hex> /path"
            let parts = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts.count >= 3, let namedAlgo = mapFTPAlgorithmToken(parts[0]) {
                for token in parts.dropFirst() {
                    if let valid = normalizedHexDigest(token, for: namedAlgo) {
                        digests[namedAlgo] = valid
                        break
                    }
                }
                continue
            }

            // Classic XSHA256 / XSHA1 / XMD5 / XCRC: "250 <hex>" or "213 <hex>"
            for token in parts {
                if let expectedAlgo = lastSentCommandAlgo,
                    let valid = normalizedHexDigest(token, for: expectedAlgo)
                {
                    digests[expectedAlgo] = valid
                    break
                }
                if let inferred = ChecksumAlgorithm.inferred(fromDigestLength: token.count),
                    let valid = normalizedHexDigest(token, for: inferred)
                {
                    digests[inferred] = valid
                    break
                }
            }
        }
        return digests
    }

    public static func resolveFTPChecksums(
        config: ServerConnectionConfig,
        remotePath: String,
        displayName: String,
        byteCount: Int64? = nil,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        algorithms: [ChecksumAlgorithm] = ChecksumAlgorithm.allCases,
        timeoutSeconds: TimeInterval = 25,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> RemoteChecksumResolution {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        if case .failure(let err) = FTPService.validateFTPRemotePath(remotePath) {
            return .failed(err)
        }

        let featResult = await FTPService.runFTPQuoteTranscriptAsync(
            config: config,
            quoteCommands: ["*FEAT"],
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: min(15, timeoutSeconds)
        )
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        let featTranscript: String
        switch featResult {
        case .success(let res):
            if res.cancelled { return .cancelled }
            if res.timedOut {
                return .failed(
                    FileOpError(message: GotooL10n.text("remoteChecksum.error.timeout", defaultValue: "Remote checksum request timed out."))
                )
            }
            featTranscript = res.stderr + "\n" + res.stdout
        case .failure(let err):
            return .failed(err)
        }

        let capabilities = parseFTPFeatCapabilities(featTranscript)
        guard !capabilities.isEmpty else {
            return .serverUnsupported(
                reason: GotooL10n.text(
                    "remoteChecksum.ftp.unsupported",
                    defaultValue: "This FTP server does not advertise checksum extensions (HASH / XSHA256 / XSHA1 / XMD5 / XCRC)."
                )
            )
        }

        let quoteCommands: [String]
        switch buildFTPChecksumQuoteCommands(
            remotePath: remotePath,
            capabilities: capabilities,
            requestedAlgorithms: algorithms
        ) {
        case .success(let cmds):
            quoteCommands = cmds
        case .failure(let err):
            return .failed(err)
        }

        guard !quoteCommands.isEmpty else {
            return .serverUnsupported(
                reason: GotooL10n.text(
                    "remoteChecksum.ftp.unsupported",
                    defaultValue: "This FTP server does not advertise checksum extensions (HASH / XSHA256 / XSHA1 / XMD5 / XCRC)."
                )
            )
        }

        let hashResult = await FTPService.runFTPQuoteTranscriptAsync(
            config: config,
            quoteCommands: quoteCommands,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds
        )
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }

        switch hashResult {
        case .success(let res):
            if res.cancelled { return .cancelled }
            if res.timedOut {
                return .failed(
                    FileOpError(message: GotooL10n.text("remoteChecksum.error.timeout", defaultValue: "Remote checksum request timed out."))
                )
            }
            let digests = parseFTPChecksumResponses(res.stderr + "\n" + res.stdout)
            guard !digests.isEmpty else {
                return .serverUnsupported(
                    reason: GotooL10n.text(
                        "remoteChecksum.ftp.noDigestReturned",
                        defaultValue: "The FTP server did not return a checksum for this file. You can stream the file locally to compute hashes."
                    )
                )
            }
            let protoLabel = config.useTLS ? "FTPS" : "FTP"
            let missingAny = algorithms.contains { digests[$0] == nil }
            let note =
                missingAny
                ? GotooL10n.text(
                    "remoteChecksum.ftp.partialNote",
                    defaultValue: "Only server-supported FTP checksum algorithms are shown. Stream locally for all algorithms."
                )
                : nil
            return .resolved(
                RemoteChecksumResult(
                    fileName: displayName,
                    byteCount: byteCount,
                    digests: digests,
                    source: .server(protocolLabel: protoLabel),
                    unavailableReason: note
                )
            )
        case .failure(let err):
            return .failed(err)
        }
    }

    // MARK: - WebDAV (OC-Checksum / Digest / Repr-Digest / Strong Hex ETag)

    public static func parseWebDAVChecksumHeaders(_ headers: [AnyHashable: Any]) -> [ChecksumAlgorithm: String] {
        var digests: [ChecksumAlgorithm: String] = [:]
        var normalizedHeaders: [String: String] = [:]
        for (rawKey, rawValue) in headers {
            let key = String(describing: rawKey).lowercased()
            let val = String(describing: rawValue)
            normalizedHeaders[key] = val
        }

        // 1. OC-Checksum (OwnCloud / Nextcloud): e.g. "SHA256:abcd... MD5:1234..."
        if let ocChecksum = normalizedHeaders["oc-checksum"] {
            for token in ocChecksum.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
                let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                if let algo = mapWebDAVAlgorithmName(parts[0]),
                    let valid = normalizedHexDigest(parts[1], for: algo)
                {
                    digests[algo] = valid
                }
            }
        }

        // 2. Digest (RFC 3230) and Repr-Digest (RFC 9530): e.g. "sha-256=<base64>" or "sha-256=:<base64>:"
        for headerName in ["digest", "repr-digest"] {
            guard let rawDigest = normalizedHeaders[headerName] else { continue }
            for entry in rawDigest.split(separator: ",") {
                let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
                let algoName = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                var valuePart = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if valuePart.hasPrefix(":") && valuePart.hasSuffix(":") && valuePart.count >= 2 {
                    valuePart = String(valuePart.dropFirst().dropLast())
                }
                guard let algo = mapWebDAVAlgorithmName(algoName) else { continue }
                if let directHex = normalizedHexDigest(valuePart, for: algo) {
                    digests[algo] = directHex
                } else if let decoded = Data(base64Encoded: valuePart) {
                    let hex = decoded.map { String(format: "%02x", $0) }.joined()
                    if let valid = normalizedHexDigest(hex, for: algo) {
                        digests[algo] = valid
                    }
                }
            }
        }

        // 3. Strong 32-char hex ETag (only when not weak W/ and not multipart/composite)
        if digests[.md5] == nil, let rawETag = normalizedHeaders["etag"] {
            let trimmed = rawETag.trimmingCharacters(in: .whitespacesAndNewlines)
            let isWeak = trimmed.hasPrefix("W/") || trimmed.hasPrefix("w/")
            if !isWeak {
                let unquoted = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if let validMD5 = normalizedHexDigest(unquoted, for: .md5) {
                    digests[.md5] = validMD5
                }
            }
        }

        return digests
    }

    public static func resolveWebDAVChecksums(
        config: ServerConnectionConfig,
        remotePath: String,
        displayName: String,
        byteCount: Int64? = nil,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 20,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> RemoteChecksumResolution {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        guard
            let request = NetworkService.makeWebDAVRequest(
                method: "HEAD",
                config: config,
                remotePath: remotePath,
                password: password,
                headers: ["Want-Digest": "sha-256;q=1, sha-512;q=0.8, sha;q=0.6, md5;q=0.5"],
                timeoutInterval: max(5, timeoutSeconds)
            )
        else {
            return .failed(
                FileOpError(message: GotooL10n.text("remoteChecksum.error.invalidWebDAVURL", defaultValue: "Invalid WebDAV URL"))
            )
        }

        do {
            let (_, response) = try await NetworkService.performWebDAVDataRequest(
                request,
                config: config,
                tailscaleRoute: tailscaleRoute
            )
            if isCancelled() || Task.isCancelled {
                return .cancelled
            }
            guard let http = response as? HTTPURLResponse else {
                return .serverUnsupported(
                    reason: GotooL10n.text(
                        "remoteChecksum.webdav.unsupported",
                        defaultValue: "This WebDAV server does not expose checksum headers (OC-Checksum, Digest, or MD5 ETag)."
                    )
                )
            }
            guard (200...299).contains(http.statusCode) else {
                return .failed(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("remoteChecksum.webdav.httpErrorFormat", defaultValue: "WebDAV HEAD returned HTTP %lld"),
                            Int64(http.statusCode)
                        )
                    )
                )
            }
            let digests = parseWebDAVChecksumHeaders(http.allHeaderFields)
            guard !digests.isEmpty else {
                return .serverUnsupported(
                    reason: GotooL10n.text(
                        "remoteChecksum.webdav.unsupported",
                        defaultValue: "This WebDAV server does not expose checksum headers (OC-Checksum, Digest, or MD5 ETag)."
                    )
                )
            }
            let headerByteCount: Int64? =
                http.expectedContentLength > 0 ? http.expectedContentLength : byteCount
            let note =
                digests.count < ChecksumAlgorithm.allCases.count
                ? GotooL10n.text(
                    "remoteChecksum.webdav.partialNote",
                    defaultValue: "Only checksum headers reported by the WebDAV server are shown. Stream locally for all algorithms."
                )
                : nil
            return .resolved(
                RemoteChecksumResult(
                    fileName: displayName,
                    byteCount: headerByteCount,
                    digests: digests,
                    source: .server(protocolLabel: "WebDAV"),
                    unavailableReason: note
                )
            )
        } catch is CancellationError {
            return .cancelled
        } catch {
            if isCancelled() || Task.isCancelled {
                return .cancelled
            }
            return .failed(FileOpError.from(error))
        }
    }

    // MARK: - Explicit Streaming Fallback

    public static func computeViaStreamingFallback(
        for target: HashTarget,
        cloudDriveService: CloudDriveService? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (_ completedBytes: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) async -> RemoteChecksumResolution {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }

        if case .local(let url, _) = target.location {
            let res = await BlockingIOExecutor.run(qos: .userInitiated) {
                FileService.computeHashes(for: url, isCancelled: isCancelled, onProgress: onProgress)
            }
            if isCancelled() || Task.isCancelled { return .cancelled }
            switch res {
            case .success(let h):
                return .resolved(
                    RemoteChecksumResult(
                        fileName: h.fileName,
                        byteCount: h.byteCount,
                        digests: [
                            .md5: h.md5,
                            .sha1: h.sha1,
                            .sha256: h.sha256,
                            .sha384: h.sha384,
                            .sha512: h.sha512,
                            .crc32: h.crc32,
                        ],
                        source: .local
                    )
                )
            case .failure(let err):
                return .failed(err)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-hash-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return .failed(FileOpError.from(error))
        }
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let rawSafeName = target.displayName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = (rawSafeName.isEmpty || rawSafeName == "." || rawSafeName == "..") ? "payload.bin" : rawSafeName
        let localTempFile = tempDir.appendingPathComponent(safeName)
        let activeProcess = OSAllocatedUnfairLock<Process?>(uncheckedState: nil)
        let activeURLTask = OSAllocatedUnfairLock<URLSessionTask?>(uncheckedState: nil)
        let expectedSize = target.byteCount ?? 0

        let downloadResult: OpResult = await withTaskCancellationHandler {
            switch target.location {
            case .local:
                return .success(())

            case .sftp(let config, let remotePath, let password, let tailscaleRoute):
                return await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.downloadSFTP(
                        config: config,
                        remotePath: remotePath,
                        to: localTempFile,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        isCancelled: isCancelled,
                        onProgress: { _, completed, total in
                            onProgress?(completed, max(expectedSize, total))
                        },
                        onProcessCreated: { proc in
                            activeProcess.withLockUnchecked { $0 = proc }
                        }
                    )
                }

            case .ftp(let config, let remotePath, let password, let tailscaleRoute):
                return await BlockingIOExecutor.run(qos: .userInitiated) {
                    FTPService.downloadFTP(
                        config: config,
                        remotePath: remotePath,
                        to: localTempFile,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        isCancelled: isCancelled,
                        onProgress: { _, completed, total in
                            onProgress?(completed, max(expectedSize, total))
                        },
                        onProcessCreated: { proc in
                            activeProcess.withLockUnchecked { $0 = proc }
                        }
                    )
                }

            case .webdav(let config, let remotePath, let password, let tailscaleRoute):
                return await NetworkService.downloadWebDAVStreamingAsync(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: localTempFile,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: { _, completed, total in
                        onProgress?(completed, max(expectedSize, total))
                    },
                    onTaskCreated: { task in
                        activeURLTask.withLockUnchecked { $0 = task }
                        if isCancelled() || Task.isCancelled {
                            task.cancel()
                        }
                    }
                )

            case .cloud(let account, let remoteID, let mimeType, _, _):
                let service: CloudDriveService
                if let provided = cloudDriveService {
                    service = provided
                } else {
                    service = await MainActor.run { AppState.shared.cloudDriveService }
                }
                return await service.downloadFile(
                    account: account,
                    fileID: remoteID,
                    filename: target.displayName,
                    mimeType: mimeType,
                    to: localTempFile,
                    onProgress: { _, completed, total in
                        onProgress?(completed, max(expectedSize, total))
                    },
                    onTaskCreated: { task in
                        activeURLTask.withLockUnchecked { $0 = task }
                        if isCancelled() || Task.isCancelled {
                            task.cancel()
                        }
                    }
                )
            }
        } onCancel: {
            activeProcess.withLockUnchecked { proc in
                if let proc, proc.isRunning {
                    proc.terminate()
                }
            }
            activeURLTask.withLockUnchecked { urlTask in
                urlTask?.cancel()
            }
        }

        if isCancelled() || Task.isCancelled {
            return .cancelled
        }

        if case .failure(let err) = downloadResult {
            return .failed(err)
        }

        let hashRes = await BlockingIOExecutor.run(qos: .userInitiated) {
            FileService.computeHashes(for: localTempFile, isCancelled: isCancelled, onProgress: onProgress)
        }
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }

        switch hashRes {
        case .success(let h):
            return .resolved(
                RemoteChecksumResult(
                    fileName: target.displayName,
                    byteCount: h.byteCount,
                    digests: [
                        .md5: h.md5,
                        .sha1: h.sha1,
                        .sha256: h.sha256,
                        .sha384: h.sha384,
                        .sha512: h.sha512,
                        .crc32: h.crc32,
                    ],
                    source: .streamedFallback
                )
            )
        case .failure(let err):
            return .failed(err)
        }
    }

    // MARK: - Helpers

    private static func stripCurlVerbosePrefix(_ line: String) -> String {
        if line.hasPrefix("< ") || line.hasPrefix("> ") {
            return String(line.dropFirst(2))
        }
        return line
    }

    private static func mapFTPAlgorithmToken(_ token: String) -> ChecksumAlgorithm? {
        switch token.uppercased() {
        case "SHA-256", "SHA256":
            return .sha256
        case "SHA-1", "SHA1":
            return .sha1
        case "SHA-384", "SHA384":
            return .sha384
        case "SHA-512", "SHA512":
            return .sha512
        case "MD5":
            return .md5
        case "CRC32":
            return .crc32
        default:
            return nil
        }
    }

    private static func mapWebDAVAlgorithmName(_ name: String) -> ChecksumAlgorithm? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sha-256", "sha256":
            return .sha256
        case "sha-384", "sha384":
            return .sha384
        case "sha-512", "sha512":
            return .sha512
        case "sha-1", "sha1", "sha":
            return .sha1
        case "md5":
            return .md5
        case "crc32":
            return .crc32
        default:
            return nil
        }
    }
}
