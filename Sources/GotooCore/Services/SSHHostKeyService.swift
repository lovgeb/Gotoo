import Darwin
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
        targetKnownHostsPath(allowedBaseDirectory: nil)
    }

    internal func targetKnownHostsPath(allowedBaseDirectory: URL?) -> String? {
        guard let trimmed = offendingKnownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else {
            return nil
        }
        switch SSHHostKeyService.validateKnownHostsPath(trimmed, allowedBaseDirectory: allowedBaseDirectory) {
        case .success(let canonicalPath):
            return canonicalPath
        case .failure:
            return SSHHostKeyService.defaultKnownHostsPath
        }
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

    public static let defaultSSHDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ssh", isDirectory: true)

    public static let defaultKnownHostsPath: String =
        defaultSSHDirectoryURL
        .appendingPathComponent("known_hosts", isDirectory: false).path

    /// Validates and canonicalizes a `known_hosts` path, allowing a symlinked `~/.ssh`
    /// directory while rejecting symlinks/non-regular files for the target file itself,
    /// traversal components, non-`known_hosts` filenames, and any file outside canonical
    /// `~/.ssh/` (or `allowedBaseDirectory` in tests).
    internal static func validateKnownHostsPath(
        _ rawPath: String,
        allowedBaseDirectory: URL? = nil
    ) -> Result<String, FileOpError> {
        let invalidPathError = FileOpError(
            message: GotooL10n.text(
                "sshHostKey.error.invalidKnownHostsPath",
                defaultValue: "Invalid known_hosts file path."
            )
        )
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.hasPrefix("-"),
            !trimmed.contains(where: { $0.isNewline || $0 == "\0" })
        else {
            return .failure(invalidPathError)
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            return .failure(invalidPathError)
        }

        let rawURL = URL(fileURLWithPath: expanded)
        if rawURL.pathComponents.contains("..") {
            return .failure(invalidPathError)
        }

        let baseDirURL = allowedBaseDirectory ?? defaultSSHDirectoryURL
        let canonicalBaseURL = baseDirURL.resolvingSymlinksInPath().standardizedFileURL

        let standardizedTarget = rawURL.standardizedFileURL
        let fileName = standardizedTarget.lastPathComponent
        guard isAllowedKnownHostsFileName(fileName, allowCustomTestName: allowedBaseDirectory != nil) else {
            return .failure(invalidPathError)
        }

        let parentURL = standardizedTarget.deletingLastPathComponent()
        let canonicalParentURL = parentURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalParentURL.path == canonicalBaseURL.path else {
            return .failure(invalidPathError)
        }

        let canonicalTargetURL = canonicalParentURL.appendingPathComponent(fileName, isDirectory: false)
        guard !isExistingNonRegularFile(atPath: standardizedTarget.path),
            !isExistingNonRegularFile(atPath: canonicalTargetURL.path)
        else {
            return .failure(invalidPathError)
        }

        return .success(canonicalTargetURL.path)
    }

    private static func isAllowedKnownHostsFileName(_ fileName: String, allowCustomTestName: Bool) -> Bool {
        if fileName == "known_hosts" || fileName == "known_hosts2" {
            return true
        }
        if allowCustomTestName && fileName == "custom_known_hosts" {
            return true
        }
        return false
    }

    private static func isExistingNonRegularFile(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) != S_IFREG
    }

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
        buildRemoveKeyArguments(
            host: host,
            port: port,
            knownHostsPath: knownHostsPath,
            allowedBaseDirectory: nil
        )
    }

    internal static func buildRemoveKeyArguments(
        host: String,
        port: Int,
        knownHostsPath: String? = nil,
        allowedBaseDirectory: URL?
    ) -> Result<[String], FileOpError> {
        let target: String
        switch knownHostsTarget(host: host, port: port) {
        case .success(let t): target = t
        case .failure(let err): return .failure(err)
        }
        var args: [String] = []
        if let path = knownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            let validatedPath: String
            switch validateKnownHostsPath(path, allowedBaseDirectory: allowedBaseDirectory) {
            case .success(let canonical): validatedPath = canonical
            case .failure(let err): return .failure(err)
            }
            args.append(contentsOf: ["-f", validatedPath])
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
        let trimmedFallbackHost = fallbackHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedHost = trimmedFallbackHost
        var parsedPort = fallbackPort
        var offendingPath: String?
        var offendingLine: Int?

        for line in lines {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if offendingPath == nil, let offending = extractOffendingLocation(from: clean) {
                if case .success(let canonicalPath) = validateKnownHostsPath(offending.path, allowedBaseDirectory: nil) {
                    offendingPath = canonicalPath
                    offendingLine = offending.lineNumber
                }
            }
            if trimmedFallbackHost.isEmpty, parsedHost.isEmpty, let extracted = extractHostAndPort(from: clean) {
                parsedHost = extracted.host
                if let extractedPort = extracted.port {
                    parsedPort = extractedPort
                }
            }
        }

        let validatedHost: String
        switch validateHost(parsedHost) {
        case .success(let valid): validatedHost = valid
        case .failure: return nil
        }
        let validatedPort: Int
        switch validatePort(parsedPort) {
        case .success(let valid): validatedPort = valid
        case .failure: return nil
        }

        let summaryLine =
            lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { line in
                let l = line.lowercased()
                return l.contains("host key") || l.contains("identification has changed") || l.contains("offending")
            }) ?? trimmed

        return SSHHostKeyMismatchInfo(
            host: validatedHost,
            port: validatedPort,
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
            knownHostsPath: knownHostsPath,
            allowedBaseDirectory: nil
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
            allowedBaseDirectory: nil,
            writeVerifiedKeyLines: Self.writeVerifiedKeyLines(to:keyLines:)
        )
    }

    internal static func replaceKnownHostKey(
        host: String,
        port: Int,
        fingerprints: [SSHHostKeyFingerprint],
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared,
        allowedBaseDirectory: URL?,
        writeVerifiedKeyLines: @Sendable (URL, [String]) throws -> Void = Self.writeVerifiedKeyLines(to:keyLines:)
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

        let targetPath: String
        switch resolvedKnownHostsPath(knownHostsPath, allowedBaseDirectory: allowedBaseDirectory) {
        case .success(let path): targetPath = path
        case .failure(let err): return .failure(err)
        }
        if case .failure(let err) = buildRemoveKeyArguments(
            host: validHost,
            port: port,
            knownHostsPath: targetPath,
            allowedBaseDirectory: allowedBaseDirectory
        ) {
            return .failure(err)
        }

        let targetURL = URL(fileURLWithPath: targetPath)
        let fileManager = FileManager.default
        let existingSnapshot: (data: Data, permissions: Int)?
        do {
            existingSnapshot = try readRegularFileNoFollow(at: targetURL)
        } catch {
            if let fileOpError = error as? FileOpError {
                return .failure(fileOpError)
            }
            return .failure(FileOpError.from(error, action: "known_hosts"))
        }
        let hadExistingFile = existingSnapshot != nil
        let snapshotData = existingSnapshot?.data
        let snapshotPermissions = existingSnapshot?.permissions ?? 0o600

        if hadExistingFile {
            let removeResult = await runRemoveKnownHostKeyCommand(
                host: validHost,
                port: port,
                knownHostsPath: targetPath,
                allowedBaseDirectory: allowedBaseDirectory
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
        trustUnknownHostKey(
            host: host,
            port: port,
            fingerprints: fingerprints,
            knownHostsPath: knownHostsPath,
            controlMasterPool: controlMasterPool,
            allowedBaseDirectory: nil
        )
    }

    internal static func trustUnknownHostKey(
        host: String,
        port: Int,
        fingerprints: [SSHHostKeyFingerprint],
        knownHostsPath: String? = nil,
        controlMasterPool: SSHControlMasterPool = .shared,
        allowedBaseDirectory: URL?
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

        let targetPath: String
        switch resolvedKnownHostsPath(knownHostsPath, allowedBaseDirectory: allowedBaseDirectory) {
        case .success(let path): targetPath = path
        case .failure(let err): return .failure(err)
        }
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
            if let fileOpError = error as? FileOpError {
                return .failure(fileOpError)
            }
            return .failure(FileOpError.from(error, action: "known_hosts"))
        }
    }

    // MARK: - Private known_hosts Helpers

    private static func resolvedKnownHostsPath(
        _ knownHostsPath: String?,
        allowedBaseDirectory: URL? = nil
    ) -> Result<String, FileOpError> {
        if let trimmed = knownHostsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return validateKnownHostsPath(trimmed, allowedBaseDirectory: allowedBaseDirectory)
        }
        return validateKnownHostsPath(defaultKnownHostsPath, allowedBaseDirectory: nil)
    }

    private static func validatedKeyLines(from fingerprints: [SSHHostKeyFingerprint]) -> [String] {
        fingerprints
            .map { $0.rawKeyLine.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static func invalidKnownHostsPathError() -> FileOpError {
        FileOpError(
            message: GotooL10n.text(
                "sshHostKey.error.invalidKnownHostsPath",
                defaultValue: "Invalid known_hosts file path."
            )
        )
    }

    private static func readRegularFileNoFollow(at targetURL: URL) throws -> (data: Data, permissions: Int)? {
        let fd = Darwin.open(targetURL.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw invalidKnownHostsPathError()
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw invalidKnownHostsPathError()
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.read(fd, base, rawBuffer.count)
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if bytesRead == 0 {
                break
            }
            data.append(contentsOf: buffer.prefix(bytesRead))
        }
        return (data, Int(st.st_mode & 0o777))
    }

    private static func atomicWriteRegularFile(
        data: Data,
        to targetURL: URL,
        permissions: mode_t
    ) throws {
        let fileManager = FileManager.default
        let dirURL = targetURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        guard !isExistingNonRegularFile(atPath: targetURL.path) else {
            throw invalidKnownHostsPathError()
        }

        let tempURL = dirURL.appendingPathComponent(".known_hosts.tmp.\(UUID().uuidString)", isDirectory: false)
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var didClose = false
        var didRename = false
        defer {
            if !didClose {
                _ = Darwin.close(fd)
            }
            if !didRename {
                _ = Darwin.unlink(tempURL.path)
            }
        }

        guard Darwin.fchmod(fd, permissions) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                totalWritten += written
            }
        }

        _ = Darwin.fsync(fd)
        guard Darwin.close(fd) == 0 else {
            didClose = true
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        didClose = true

        guard !isExistingNonRegularFile(atPath: targetURL.path) else {
            throw invalidKnownHostsPathError()
        }

        guard Darwin.rename(tempURL.path, targetURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        didRename = true
    }

    private static func writeVerifiedKeyLines(to targetURL: URL, keyLines: [String]) throws {
        var existing = ""
        if let existingFile = try readRegularFileNoFollow(at: targetURL) {
            guard let decoded = String(data: existingFile.data, encoding: .utf8) else {
                throw FileOpError(
                    message: GotooL10n.text(
                        "sshHostKey.error.invalidKnownHostsEncoding",
                        defaultValue: "Cannot update known_hosts because the existing file is not valid UTF-8 text."
                    )
                )
            }
            existing = decoded
        }
        if !existing.isEmpty && !existing.hasSuffix("\n") {
            existing.append("\n")
        }
        existing.append(keyLines.joined(separator: "\n"))
        existing.append("\n")
        try atomicWriteRegularFile(
            data: Data(existing.utf8),
            to: targetURL,
            permissions: mode_t(0o600)
        )
    }

    private static func restoreKnownHostsSnapshot(
        _ data: Data,
        permissions: Int,
        to targetURL: URL
    ) {
        guard !isExistingNonRegularFile(atPath: targetURL.path) else { return }
        let mode = mode_t(permissions & 0o777)
        try? atomicWriteRegularFile(data: data, to: targetURL, permissions: mode)
    }

    private static func runRemoveKnownHostKeyCommand(
        host: String,
        port: Int,
        knownHostsPath: String?,
        allowedBaseDirectory: URL? = nil
    ) async -> Result<Void, FileOpError> {
        let args: [String]
        switch buildRemoveKeyArguments(
            host: host,
            port: port,
            knownHostsPath: knownHostsPath,
            allowedBaseDirectory: allowedBaseDirectory
        ) {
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
