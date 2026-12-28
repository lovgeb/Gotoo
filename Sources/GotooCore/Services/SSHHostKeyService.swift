import Foundation

public struct SSHHostKeyMismatchInfo: Equatable, Hashable, Sendable {
    public let host: String
    public let port: Int
    public let offendingKnownHostsPath: String?
    public let offendingLineNumber: Int?
    public let rawErrorSummary: String
    public let isUnknownHostKey: Bool

    public init(
        host: String,
        port: Int = 22,
        offendingKnownHostsPath: String? = nil,
        offendingLineNumber: Int? = nil,
        rawErrorSummary: String = "",
        isUnknownHostKey: Bool = false
    ) {
        self.host = host
        self.port = port
        self.offendingKnownHostsPath = offendingKnownHostsPath
        self.offendingLineNumber = offendingLineNumber
        self.rawErrorSummary = rawErrorSummary
        self.isUnknownHostKey = isUnknownHostKey
    }

    public var displayTarget: String {
        port == 22 ? host : "\(host):\(port)"
    }

    public var offendingLocationDisplay: String? {
        guard let path = offendingKnownHostsPath, !path.isEmpty else { return nil }
        if let line = offendingLineNumber {
            return "\(path):\(line)"
        }
        return path
    }

    public var targetKnownHostsPath: String? {
        guard let trimmed = offendingKnownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else {
            return nil
        }
        return (trimmed as NSString).expandingTildeInPath
    }
}

public struct SSHHostKeyFingerprint: Equatable, Hashable, Sendable {
    public let keyType: String
    public let sha256Fingerprint: String
    public let bits: Int?
    public let rawKeyLine: String

    public init(
        keyType: String,
        sha256Fingerprint: String,
        bits: Int? = nil,
        rawKeyLine: String = ""
    ) {
        self.keyType = keyType
        self.sha256Fingerprint = sha256Fingerprint
        self.bits = bits
        self.rawKeyLine = rawKeyLine
    }
}

public enum SSHHostKeyService {

    private final class PreferenceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var promptOnUnknown: Bool = false

        var isPromptOnUnknownHostKeyEnabled: Bool {
            get { lock.withLock { promptOnUnknown } }
            set { lock.withLock { promptOnUnknown = newValue } }
        }
    }

    private static let preferenceBox = PreferenceBox()

    public static var isPromptOnUnknownHostKeyEnabled: Bool {
        get { preferenceBox.isPromptOnUnknownHostKeyEnabled }
        set { preferenceBox.isPromptOnUnknownHostKeyEnabled = newValue }
    }

    public static let defaultKnownHostsPath: String = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ssh/known_hosts").path

    /// Validates an SSH hostname or IP literal before passing it to OpenSSH CLI tools.
    public static func validateHost(_ rawHost: String) -> Result<String, FileOpError> {
        var cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") && cleaned.count >= 2 {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        guard !cleaned.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.emptyHost",
                        defaultValue: "SSH host address cannot be empty."
                    )
                )
            )
        }
        guard !cleaned.hasPrefix("-") else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.invalidHostPrefix",
                        defaultValue: "Invalid SSH host address: host cannot start with '-'."
                    )
                )
            )
        }
        let forbidden: Set<Character> = [" ", "\t", "\r", "\n", "\0", ";", "|", "&", "$", "`", "\"", "'", "/", "\\", "(", ")", "<", ">"]
        if cleaned.contains(where: { forbidden.contains($0) || $0.isWhitespace || $0.isNewline }) {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.invalidHostChars",
                        defaultValue: "Invalid SSH host address: contains disallowed characters."
                    )
                )
            )
        }
        return .success(cleaned)
    }

    /// Validates an SSH TCP port number (1...65535).
    public static func validatePort(_ port: Int) -> Result<Int, FileOpError> {
        guard (1...65535).contains(port) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "sshHostKey.error.invalidPort",
                            defaultValue: "Invalid SSH port: %lld (must be between 1 and 65535)."
                        ),
                        Int64(port)
                    )
                )
            )
        }
        return .success(port)
    }

    /// Formats the target passed to `ssh-keygen -R`: `host` for port 22, `[host]:port` for custom ports.
    public static func knownHostsTarget(host: String, port: Int) -> Result<String, FileOpError> {
        let validHost: String
        switch validateHost(host) {
        case .success(let h): validHost = h
        case .failure(let err): return .failure(err)
        }
        let validPort: Int
        switch validatePort(port) {
        case .success(let p): validPort = p
        case .failure(let err): return .failure(err)
        }
        let normalized = validHost.lowercased()
        if validPort == 22 {
            return .success(normalized)
        }
        return .success("[\(normalized)]:\(validPort)")
    }

    /// Builds validated arguments for `/usr/bin/ssh-keyscan`.
    public static func buildKeyscanArguments(host: String, port: Int, timeoutSeconds: Int = 6) -> Result<[String], FileOpError> {
        let validHost: String
        switch validateHost(host) {
        case .success(let h): validHost = h
        case .failure(let err): return .failure(err)
        }
        let validPort: Int
        switch validatePort(port) {
        case .success(let p): validPort = p
        case .failure(let err): return .failure(err)
        }
        let clampedTimeout = max(2, min(30, timeoutSeconds))
        return .success(["-p", "\(validPort)", "-T", "\(clampedTimeout)", "--", validHost])
    }

    /// Builds validated arguments for `/usr/bin/ssh-keygen -R`.
    public static func buildRemoveKeyArguments(
        host: String,
        port: Int,
        knownHostsPath: String? = nil
    ) -> Result<[String], FileOpError> {
        let target: String
        switch knownHostsTarget(host: host, port: port) {
        case .success(let t): target = t
        case .failure(let err): return .failure(err)
        }
        var args: [String] = []
        if let path = knownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            guard !path.hasPrefix("-"), !path.contains(where: { $0.isNewline || $0 == "\0" }) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "sshHostKey.error.invalidKnownHostsPath",
                            defaultValue: "Invalid known_hosts file path."
                        )
                    )
                )
            }
            args.append(contentsOf: ["-f", path])
        }
        args.append(contentsOf: ["-R", target, "--"])
        return .success(args)
    }

    /// Parses OpenSSH stderr output to detect host-key mismatch or unknown host-key failures.
    public static func parseHostKeyError(
        stderr: String,
        fallbackHost: String,
        fallbackPort: Int = 22
    ) -> SSHHostKeyMismatchInfo? {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        let isChangedKey =
            lower.contains("remote host identification has changed")
            || (lower.contains("host key for ") && lower.contains(" has changed"))
            || (lower.contains("offending ") && lower.contains(" key in "))

        let isUnknownKey =
            !isChangedKey
            && (lower.contains("no ") && lower.contains(" host key is known for ")
                || lower.contains("the authenticity of host ")
                || lower.contains("host key not found"))

        let hasGenericHostKeyFailure = lower.contains("host key verification failed")
        guard isChangedKey || isUnknownKey || hasGenericHostKeyFailure else {
            return nil
        }

        let lines = trimmed.components(separatedBy: .newlines)
        var parsedHost = fallbackHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPort = (1...65535).contains(fallbackPort) ? fallbackPort : 22
        var offendingPath: String?
        var offendingLine: Int?

        for line in lines {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if offendingPath == nil, let offending = extractOffendingLocation(from: clean) {
                offendingPath = offending.path
                offendingLine = offending.lineNumber
            }
            if let extracted = extractHostAndPort(from: clean) {
                parsedHost = extracted.host
                if let extractedPort = extracted.port {
                    parsedPort = extractedPort
                }
            }
        }

        if parsedHost.hasPrefix("[") && parsedHost.hasSuffix("]") && parsedHost.count >= 2 {
            parsedHost = String(parsedHost.dropFirst().dropLast())
        }
        guard !parsedHost.isEmpty else { return nil }

        let summaryLine =
            lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { line in
                let l = line.lowercased()
                return l.contains("host key") || l.contains("identification has changed") || l.contains("offending")
            }) ?? trimmed

        return SSHHostKeyMismatchInfo(
            host: parsedHost,
            port: parsedPort,
            offendingKnownHostsPath: offendingPath,
            offendingLineNumber: offendingLine,
            rawErrorSummary: DiagnosticsService.sanitizeLogMessage(summaryLine),
            isUnknownHostKey: isUnknownKey
        )
    }

    /// Parses `/usr/bin/ssh-keygen -lf` output into structured SHA-256 fingerprints.
    public static func parseKeygenFingerprintOutput(
        _ output: String,
        rawKeyLines: [String] = []
    ) -> [SSHHostKeyFingerprint] {
        let lines =
            output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var results: [SSHHostKeyFingerprint] = []
        for (index, line) in lines.enumerated() {
            let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard parts.count >= 2 else { continue }
            let bits = Int(parts[0])
            let fingerprint = parts[1]
            guard fingerprint.hasPrefix("SHA256:") || fingerprint.contains(":") else { continue }
            var keyType = "SSH"
            if let last = parts.last, last.hasPrefix("(") && last.hasSuffix(")") && last.count > 2 {
                keyType = String(last.dropFirst().dropLast())
            }
            let rawLine = rawKeyLines.indices.contains(index) ? rawKeyLines[index] : ""
            results.append(
                SSHHostKeyFingerprint(
                    keyType: keyType,
                    sha256Fingerprint: fingerprint,
                    bits: bits,
                    rawKeyLine: rawLine
                )
            )
        }
        return results
    }

    /// Fetches the current server SHA-256 fingerprint(s) on demand without modifying `known_hosts`.
    public static func fetchServerFingerprints(
        host: String,
        port: Int,
        timeoutSeconds: TimeInterval = 8.0
    ) async -> Result<[SSHHostKeyFingerprint], FileOpError> {
        let keyscanArgs: [String]
        switch buildKeyscanArguments(host: host, port: port, timeoutSeconds: Int(max(2, timeoutSeconds.rounded()))) {
        case .success(let args): keyscanArgs = args
        case .failure(let err): return .failure(err)
        }

        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .command,
            host: port == 22 ? host : "\(host):\(port)",
            message: "ssh-keyscan \(keyscanArgs.joined(separator: " "))"
        )

        let scanResult = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh-keyscan"),
            arguments: keyscanArgs,
            captureStdout: true,
            captureStderr: true,
            timeoutSeconds: max(5.0, timeoutSeconds + 2.0),
            terminationGraceSeconds: 0.5
        )
        if let err = scanResult.launchError {
            return .failure(FileOpError.from(err, action: "ssh-keyscan"))
        }
        if scanResult.timedOut {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.keyscanTimeout",
                        defaultValue: "Timed out while fetching the server SSH host key fingerprint."
                    )
                )
            )
        }

        let scanStdout = String(data: scanResult.stdout, encoding: .utf8) ?? ""
        let rawKeyLines =
            scanStdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        guard !rawKeyLines.isEmpty else {
            let errText = (String(data: scanResult.stderr, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .error,
                host: port == 22 ? host : "\(host):\(port)",
                message: errText.isEmpty ? "ssh-keyscan returned no host keys" : errText
            )
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.noKeysReturned",
                        defaultValue: "Could not retrieve the server's SSH host key fingerprint."
                    ),
                    technicalDetail: errText.isEmpty ? nil : errText
                )
            )
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-keyscan-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        let tempKeyFile = tempDir.appendingPathComponent("scanned_keys")
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try (rawKeyLines.joined(separator: "\n") + "\n").write(to: tempKeyFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempKeyFile.path)
        } catch {
            return .failure(FileOpError.from(error, action: "ssh-keygen"))
        }

        let keygenResult = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
            arguments: ["-lf", tempKeyFile.path],
            captureStdout: true,
            captureStderr: true,
            timeoutSeconds: 6.0,
            terminationGraceSeconds: 0.5
        )
        if let err = keygenResult.launchError {
            return .failure(FileOpError.from(err, action: "ssh-keygen"))
        }
        let keygenOut = String(data: keygenResult.stdout, encoding: .utf8) ?? ""
        let fingerprints = parseKeygenFingerprintOutput(keygenOut, rawKeyLines: rawKeyLines)
        guard !fingerprints.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.parseFingerprintFailed",
                        defaultValue: "Unable to parse the server's SHA-256 host key fingerprint."
                    )
                )
            )
        }

        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .response,
            host: port == 22 ? host : "\(host):\(port)",
            message: "Retrieved \(fingerprints.count) host key fingerprint(s): \(fingerprints[0].keyType) \(fingerprints[0].sha256Fingerprint)"
        )
        return .success(fingerprints)
    }

    /// Removes the stale host key entry via `/usr/bin/ssh-keygen -R` and evicts matching ControlMaster sockets.
    public static func removeKnownHostKey(
        host: String,
        port: Int,
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared
    ) async -> Result<Void, FileOpError> {
        let removeResult = await runRemoveKnownHostKeyCommand(
            host: host,
            port: port,
            knownHostsPath: knownHostsPath
        )
        if case .failure(let err) = removeResult {
            return .failure(err)
        }

        let evicted = controlMasterPool.evictSockets(forHost: host, port: port)
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .status,
            host: port == 22 ? host : "\(host):\(port)",
            message: "Removed stale known_hosts key and evicted \(evicted) pooled control socket(s)."
        )
        return .success(())
    }

    /// Atomically replaces a stale host key entry with user-verified fingerprints:
    /// validates fingerprints, snapshots existing `known_hosts` content, runs `ssh-keygen -R`,
    /// writes the verified key lines with `0o600` permissions, and evicts pooled sockets.
    /// Restores the previous `known_hosts` content if writing fails after removal.
    public static func replaceKnownHostKey(
        host: String,
        port: Int,
        fingerprints: [SSHHostKeyFingerprint],
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared
    ) async -> Result<Void, FileOpError> {
        await replaceKnownHostKey(
            host: host,
            port: port,
            fingerprints: fingerprints,
            knownHostsPath: knownHostsPath,
            controlMasterPool: controlMasterPool,
            writeVerifiedKeyLines: Self.writeVerifiedKeyLines(to:keyLines:)
        )
    }

    internal static func replaceKnownHostKey(
        host: String,
        port: Int,
        fingerprints: [SSHHostKeyFingerprint],
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared,
        writeVerifiedKeyLines: @Sendable (URL, [String]) throws -> Void
    ) async -> Result<Void, FileOpError> {
        let validHost: String
        switch validateHost(host) {
        case .success(let h): validHost = h
        case .failure(let err): return .failure(err)
        }
        if case .failure(let err) = validatePort(port) {
            return .failure(err)
        }

        let keyLines = validatedKeyLines(from: fingerprints)
        guard !keyLines.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.noKeyLinesToTrust",
                        defaultValue: "No verified host key data is available to save."
                    )
                )
            )
        }

        let targetPath = resolvedKnownHostsPath(knownHostsPath)
        if case .failure(let err) = buildRemoveKeyArguments(
            host: validHost,
            port: port,
            knownHostsPath: targetPath
        ) {
            return .failure(err)
        }

        let targetURL = URL(fileURLWithPath: targetPath)
        let fileManager = FileManager.default
        let hadExistingFile = fileManager.fileExists(atPath: targetPath)
        var snapshotData: Data?
        var snapshotPermissions = 0o600

        if hadExistingFile {
            do {
                snapshotData = try Data(contentsOf: targetURL)
                if let attrs = try? fileManager.attributesOfItem(atPath: targetPath),
                    let perms = attrs[.posixPermissions] as? Int
                {
                    snapshotPermissions = perms
                }
            } catch {
                return .failure(FileOpError.from(error, action: "known_hosts"))
            }

            let removeResult = await runRemoveKnownHostKeyCommand(
                host: validHost,
                port: port,
                knownHostsPath: targetPath
            )
            if case .failure(let err) = removeResult {
                if let snapshotData {
                    restoreKnownHostsSnapshot(
                        snapshotData,
                        permissions: snapshotPermissions,
                        to: targetURL
                    )
                }
                return .failure(err)
            }
        }

        do {
            try writeVerifiedKeyLines(targetURL, keyLines)
        } catch {
            if let snapshotData {
                restoreKnownHostsSnapshot(
                    snapshotData,
                    permissions: snapshotPermissions,
                    to: targetURL
                )
            } else if !hadExistingFile {
                try? fileManager.removeItem(at: targetURL)
            }
            if let fileOpError = error as? FileOpError {
                return .failure(fileOpError)
            }
            return .failure(FileOpError.from(error, action: "known_hosts"))
        }

        let evicted = controlMasterPool.evictSockets(forHost: validHost, port: port)
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .status,
            host: port == 22 ? validHost : "\(validHost):\(port)",
            message: "Replaced known_hosts key with \(keyLines.count) user-verified host key(s) and evicted \(evicted) pooled control socket(s)."
        )
        return .success(())
    }

    /// Appends user-verified host key lines to `known_hosts` (used when prompting on unknown first-connect keys).
    public static func trustUnknownHostKey(
        host: String,
        port: Int,
        fingerprints: [SSHHostKeyFingerprint],
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared
    ) -> Result<Void, FileOpError> {
        let validHost: String
        switch validateHost(host) {
        case .success(let h): validHost = h
        case .failure(let err): return .failure(err)
        }
        if case .failure(let err) = validatePort(port) {
            return .failure(err)
        }

        let keyLines = validatedKeyLines(from: fingerprints)
        guard !keyLines.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.noKeyLinesToTrust",
                        defaultValue: "No verified host key data is available to save."
                    )
                )
            )
        }

        let targetPath = resolvedKnownHostsPath(knownHostsPath)
        let targetURL = URL(fileURLWithPath: targetPath)
        do {
            try writeVerifiedKeyLines(to: targetURL, keyLines: keyLines)
            _ = controlMasterPool.evictSockets(forHost: validHost, port: port)
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .status,
                host: port == 22 ? validHost : "\(validHost):\(port)",
                message: "Saved \(keyLines.count) user-verified host key(s) to known_hosts."
            )
            return .success(())
        } catch {
            return .failure(FileOpError.from(error, action: "known_hosts"))
        }
    }

    // MARK: - Private known_hosts Helpers

    private static func resolvedKnownHostsPath(_ knownHostsPath: String?) -> String {
        if let trimmed = knownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return (trimmed as NSString).expandingTildeInPath
        }
        return defaultKnownHostsPath
    }

    private static func validatedKeyLines(from fingerprints: [SSHHostKeyFingerprint]) -> [String] {
        fingerprints
            .map { $0.rawKeyLine.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static func writeVerifiedKeyLines(to targetURL: URL, keyLines: [String]) throws {
        let fileManager = FileManager.default
        let dirURL = targetURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var existing = (try? String(contentsOf: targetURL, encoding: .utf8)) ?? ""
        if !existing.isEmpty && !existing.hasSuffix("\n") {
            existing.append("\n")
        }
        existing.append(keyLines.joined(separator: "\n"))
        existing.append("\n")
        try existing.write(to: targetURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
    }

    private static func restoreKnownHostsSnapshot(
        _ data: Data,
        permissions: Int,
        to targetURL: URL
    ) {
        try? data.write(to: targetURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: targetURL.path
        )
    }

    private static func runRemoveKnownHostKeyCommand(
        host: String,
        port: Int,
        knownHostsPath: String?
    ) async -> Result<Void, FileOpError> {
        let args: [String]
        switch buildRemoveKeyArguments(host: host, port: port, knownHostsPath: knownHostsPath) {
        case .success(let built): args = built
        case .failure(let err): return .failure(err)
        }

        ProtocolTranscriptStore.shared.record(
            protocolKind: .ssh,
            direction: .command,
            host: port == 22 ? host : "\(host):\(port)",
            message: "ssh-keygen \(args.joined(separator: " "))"
        )

        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
            arguments: args,
            captureStdout: true,
            captureStderr: true,
            timeoutSeconds: 8.0,
            terminationGraceSeconds: 0.5
        )
        if let err = result.launchError {
            return .failure(FileOpError.from(err, action: "ssh-keygen -R"))
        }
        if result.timedOut {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.removeTimeout",
                        defaultValue: "Timed out while removing the stale host key from known_hosts."
                    )
                )
            )
        }

        let stderrText = (String(data: result.stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if result.terminationStatus != 0 && !stderrText.lowercased().contains("not found") {
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ssh,
                direction: .error,
                host: port == 22 ? host : "\(host):\(port)",
                message: stderrText.isEmpty ? "ssh-keygen -R failed (exit \(result.terminationStatus))" : stderrText
            )
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.removeFailed",
                        defaultValue: "Failed to remove the old host key from ~/.ssh/known_hosts."
                    ),
                    technicalDetail: stderrText.isEmpty ? nil : stderrText
                )
            )
        }

        return .success(())
    }

    // MARK: - Private Parsing Helpers

    private static func extractOffendingLocation(from line: String) -> (path: String, lineNumber: Int?)? {
        guard let range = line.range(of: "key in ", options: [.caseInsensitive]) else {
            return nil
        }
        let tail = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return nil }
        if let lastColon = tail.lastIndex(of: ":") {
            let linePart = String(tail[tail.index(after: lastColon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let num = Int(linePart), num > 0 {
                let pathPart = String(tail[..<lastColon]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (pathPart, num)
            }
        }
        return (tail, nil)
    }

    private static func extractHostAndPort(from line: String) -> (host: String, port: Int?)? {
        let patterns = [
            (#"(?i)host key for\s+([^\s]+)\s+has changed"#, 1),
            (#"(?i)host key is known for\s+([^\s]+)"#, 1),
            (#"(?i)the authenticity of host\s+'([^'\s]+)"#, 1),
        ]
        for (pattern, groupIndex) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, range: nsRange),
                match.numberOfRanges > groupIndex,
                let tokenRange = Range(match.range(at: groupIndex), in: line)
            else {
                continue
            }
            let rawToken = String(line[tokenRange]).trimmingCharacters(in: CharacterSet(charactersIn: "'\".,;"))
            if let parsed = splitHostAndOptionalPort(rawToken) {
                return parsed
            }
        }
        return nil
    }

    private static func splitHostAndOptionalPort(_ token: String) -> (host: String, port: Int?)? {
        guard !token.isEmpty else { return nil }
        if token.hasPrefix("["), let closeBracket = token.firstIndex(of: "]") {
            let host = String(token[token.index(after: token.startIndex)..<closeBracket])
            let afterBracket = token[token.index(after: closeBracket)...]
            if afterBracket.hasPrefix(":"), let port = Int(afterBracket.dropFirst()), (1...65535).contains(port) {
                return (host, port)
            }
            return (host, nil)
        }
        if let firstColon = token.firstIndex(of: ":"),
            firstColon == token.lastIndex(of: ":"),
            let port = Int(token[token.index(after: firstColon)...]),
            (1...65535).contains(port)
        {
            let host = String(token[..<firstColon])
            return (host, port)
        }
        return (token, nil)
    }
}
