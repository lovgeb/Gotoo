import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("SSH Host-Key Recovery & Protocol Transcript")
struct SSHHostKeyAndProtocolTranscriptTests {

    // MARK: - OpenSSH Host-Key Error Parsing

    @Test("Parses OpenSSH REMOTE HOST IDENTIFICATION HAS CHANGED stderr with custom port when fallbackHost is empty")
    func parsesChangedHostKeyWithCustomPort() {
        let stderr = """
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            IT IS POSSIBLE THAT SOMEONE IS DOING SOMETHING NASTY!
            Offending ED25519 key in /Users/alice/.ssh/known_hosts:42
            Host key for [prod.example.com]:2222 has changed and you have requested strict checking.
            Host key verification failed.
            """

        let parsed = SSHHostKeyService.parseHostKeyError(
            stderr: stderr,
            fallbackHost: "",
            fallbackPort: 22
        )

        #expect(parsed != nil)
        #expect(parsed?.host == "prod.example.com")
        #expect(parsed?.port == 2222)
        // Untrusted paths outside the current user's ~/.ssh/ are ignored and fall back safely.
        #expect(parsed?.offendingKnownHostsPath == nil)
        #expect(parsed?.offendingLineNumber == nil)
        #expect(parsed?.isUnknownHostKey == false)
    }

    @Test("Parses OpenSSH host-key mismatch using fallback host, default port 22, and canonical ~/.ssh/known_hosts")
    func parsesChangedHostKeyDefaultPort() {
        let defaultPath = SSHHostKeyService.defaultKnownHostsPath
        let stderr = """
            Offending RSA key in \(defaultPath):7
            Host key verification failed.
            """

        let parsed = SSHHostKeyService.parseHostKeyError(
            stderr: stderr,
            fallbackHost: "server.internal",
            fallbackPort: 22
        )

        #expect(parsed != nil)
        #expect(parsed?.host == "server.internal")
        #expect(parsed?.port == 22)
        #expect(parsed?.offendingLineNumber == 7)
        #expect(parsed?.isUnknownHostKey == false)
    }

    @Test("Pins fallbackHost and fallbackPort and ignores spoofed stderr host, port, and outside-~/.ssh path")
    func pinsFallbackHostPortAndRejectsSpoofedStderr() {
        let stderr = """
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            Offending ED25519 key in ~/probe.txt:1
            Host key for [127.0.0.1]:2222 has changed and you have requested strict checking.
            Host key verification failed.
            """

        let parsed = SSHHostKeyService.parseHostKeyError(
            stderr: stderr,
            fallbackHost: "real.example.com",
            fallbackPort: 2200
        )

        #expect(parsed != nil)
        #expect(parsed?.host == "real.example.com")
        #expect(parsed?.port == 2200)
        #expect(parsed?.offendingKnownHostsPath == nil)
        #expect(parsed?.offendingLineNumber == nil)

        // Direct construction with an out-of-~/.ssh path also falls back to defaultKnownHostsPath.
        let untrustedInfo = SSHHostKeyMismatchInfo(
            host: "real.example.com",
            port: 2200,
            offendingKnownHostsPath: "~/probe.txt",
            offendingLineNumber: 1
        )
        #expect(untrustedInfo.targetKnownHostsPath == SSHHostKeyService.defaultKnownHostsPath)
    }

    @Test("parseHostKeyError rejects invalid hostnames and out-of-range ports")
    func parseHostKeyErrorRejectsInvalidHostAndPort() {
        let spoofedFlagStderr = """
            Host key for [-oProxyCommand=evil]:2222 has changed and you have requested strict checking.
            Host key verification failed.
            """
        #expect(SSHHostKeyService.parseHostKeyError(stderr: spoofedFlagStderr, fallbackHost: "", fallbackPort: 22) == nil)

        let genericStderr = "Host key verification failed."
        #expect(SSHHostKeyService.parseHostKeyError(stderr: genericStderr, fallbackHost: "example.com", fallbackPort: 70000) == nil)
        #expect(SSHHostKeyService.parseHostKeyError(stderr: genericStderr, fallbackHost: "-badhost", fallbackPort: 22) == nil)
    }

    @Test("Parses unknown SSH host key failure when StrictHostKeyChecking=yes")
    func parsesUnknownHostKeyError() {
        let stderr = """
            No ED25519 host key is known for [new-box.example.com]:2200 and you have requested strict checking.
            Host key verification failed.
            """

        let parsed = SSHHostKeyService.parseHostKeyError(
            stderr: stderr,
            fallbackHost: "new-box.example.com",
            fallbackPort: 2200
        )

        #expect(parsed != nil)
        #expect(parsed?.host == "new-box.example.com")
        #expect(parsed?.port == 2200)
        #expect(parsed?.isUnknownHostKey == true)
    }

    @Test("Ignores non-host-key SSH errors such as Permission denied")
    func ignoresPermissionDeniedError() {
        let stderr = "Permission denied (publickey,password)."
        let parsed = SSHHostKeyService.parseHostKeyError(
            stderr: stderr,
            fallbackHost: "example.com",
            fallbackPort: 22
        )
        #expect(parsed == nil)
    }

    // MARK: - Validation & ssh-keygen / ssh-keyscan Target Formatting

    @Test("Formats ssh-keygen -R target for default port 22, custom port, and IPv6")
    func formatsKnownHostsTarget() {
        let defaultPort = SSHHostKeyService.knownHostsTarget(host: "Example.COM", port: 22)
        if case .success(let target) = defaultPort {
            #expect(target == "example.com")
        } else {
            Issue.record("Expected default port target to succeed")
        }

        let customPort = SSHHostKeyService.knownHostsTarget(host: "Example.COM", port: 2222)
        if case .success(let target) = customPort {
            #expect(target == "[example.com]:2222")
        } else {
            Issue.record("Expected custom port target to succeed")
        }

        let ipv6CustomPort = SSHHostKeyService.knownHostsTarget(host: "[2001:db8::1]", port: 2200)
        if case .success(let target) = ipv6CustomPort {
            #expect(target == "[2001:db8::1]:2200")
        } else {
            Issue.record("Expected IPv6 custom port target to succeed")
        }
    }

    @Test("Rejects flag injection and invalid ports before invoking ssh-keyscan or ssh-keygen -R")
    func rejectsFlagInjectionAndInvalidPorts() {
        let dashHost = SSHHostKeyService.buildKeyscanArguments(host: "-oProxyCommand=evil", port: 22)
        if case .success = dashHost {
            Issue.record("Expected leading-dash host to be rejected")
        }

        let spaceHost = SSHHostKeyService.buildRemoveKeyArguments(host: "host.com; rm -rf /", port: 22)
        if case .success = spaceHost {
            Issue.record("Expected shell metacharacter host to be rejected")
        }

        let invalidPort = SSHHostKeyService.buildRemoveKeyArguments(host: "example.com", port: 70000)
        if case .success = invalidPort {
            Issue.record("Expected out-of-range port to be rejected")
        }

        let validScan = SSHHostKeyService.buildKeyscanArguments(host: "example.com", port: 2222, timeoutSeconds: 5)
        if case .success(let args) = validScan {
            #expect(args == ["-p", "2222", "-T", "5", "--", "example.com"])
        } else {
            Issue.record("Expected valid keyscan arguments")
        }

        let validRemove = SSHHostKeyService.buildRemoveKeyArguments(host: "example.com", port: 2222)
        if case .success(let args) = validRemove {
            #expect(args == ["-R", "[example.com]:2222", "--"])
        } else {
            Issue.record("Expected valid ssh-keygen -R arguments")
        }
    }

    @Test("Parses ssh-keygen -lf SHA-256 fingerprint output")
    func parsesKeygenFingerprints() {
        let output = """
            256 SHA256:AbCdEf1234567890+/xyz example.com (ED25519)
            3072 SHA256:ZyXwVu0987654321+/abc example.com (RSA)
            """
        let rawLines = [
            "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey1",
            "example.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABTestKey2",
        ]
        let parsed = SSHHostKeyService.parseKeygenFingerprintOutput(output, rawKeyLines: rawLines)
        #expect(parsed.count == 2)
        #expect(parsed[0].keyType == "ED25519")
        #expect(parsed[0].bits == 256)
        #expect(parsed[0].sha256Fingerprint == "SHA256:AbCdEf1234567890+/xyz")
        #expect(parsed[0].rawKeyLine == rawLines[0])
        #expect(parsed[1].keyType == "RSA")
        #expect(parsed[1].bits == 3072)
    }

    @Test("SFTP and SSH argument builders respect promptOnUnknownHostKey option")
    func respectsPromptOnUnknownHostKeyOption() {
        let cfg = ServerConnectionConfig(
            name: "Prod",
            kind: .sftp,
            host: "prod.example.com",
            port: 2222,
            username: "deploy"
        )
        if case .success(let defaultArgs) = NetworkService.buildSFTPArguments(for: cfg) {
            #expect(defaultArgs.contains("StrictHostKeyChecking=accept-new"))
        } else {
            Issue.record("Expected default SFTP args")
        }
        if case .success(let strictArgs) = NetworkService.buildSFTPArguments(for: cfg, promptOnUnknownHostKey: true) {
            #expect(strictArgs.contains("StrictHostKeyChecking=yes"))
        } else {
            Issue.record("Expected strict SFTP args")
        }

        if case .success(let interactiveSpec) = SSHConnectionService.buildLaunchSpec(
            for: .savedServer(cfg),
            promptOnUnknownHostKey: true,
            nonInteractiveProbe: false
        ) {
            #expect(interactiveSpec.arguments.contains("StrictHostKeyChecking=ask"))
        } else {
            Issue.record("Expected interactive SSH spec")
        }
    }

    // MARK: - ProtocolTranscriptStore Ring Buffer & Secret Redaction

    @Test("ProtocolTranscriptStore caps entries at ring-buffer capacity and evicts oldest entries")
    func ringBufferEviction() {
        let store = ProtocolTranscriptStore(capacity: 2_000)
        for idx in 1...2_050 {
            store.record(
                protocolKind: .sftp,
                direction: .command,
                host: "files.example.com",
                message: "ls /dir/\(idx)"
            )
        }
        #expect(store.count == 2_000)
        let entries = store.allEntries()
        #expect(entries.count == 2_000)
        #expect(entries.first?.message == "ls /dir/51")
        #expect(entries.last?.message == "ls /dir/2050")
    }

    @Test("ProtocolTranscriptStore redacts passwords, bearer tokens, basic auth, cookies, API keys, and basic-auth URLs")
    func redactsSecretsInTranscriptAndDiagnostics() {
        let store = ProtocolTranscriptStore(capacity: 50)
        let raw =
            "Authorization: Bearer super_secret_token_123 Basic dXNlcjpwYXNz Cookie: session=xyz987 api_key=sk-secret-456 https://alice:hunter2@dav.example.com/files password=mysecret"
        let entry = store.record(
            protocolKind: .webdav,
            direction: .command,
            host: "https://alice:hunter2@dav.example.com",
            message: raw
        )

        #expect(!entry.message.contains("super_secret_token_123"))
        #expect(!entry.message.contains("dXNlcjpwYXNz"))
        #expect(!entry.message.contains("session=xyz987"))
        #expect(!entry.message.contains("sk-secret-456"))
        #expect(!entry.message.contains("hunter2"))
        #expect(!entry.message.contains("mysecret"))
        #expect(!entry.host.contains("hunter2"))

        let bundle = DiagnosticsService.buildDiagnosticsBundle(
            settings: UserSettings(),
            includeOSLogs: false,
            protocolTranscriptLines: store.recentFormattedLines(limit: 10)
        )
        #expect(bundle.recentProtocolTranscript.count == 1)
        #expect(!bundle.recentProtocolTranscript[0].contains("hunter2"))
        #expect(!bundle.recentProtocolTranscript[0].contains("super_secret_token_123"))
    }

    @Test("ProtocolTranscriptStore filters by protocol, host, and search query")
    func filtersTranscriptEntries() {
        let store = ProtocolTranscriptStore(capacity: 50)
        store.record(protocolKind: .sftp, direction: .command, host: "alpha.internal", message: "ls /srv")
        store.record(protocolKind: .ftp, direction: .error, host: "beta.internal", message: "530 Login incorrect")
        store.record(protocolKind: .cloud, direction: .response, host: "googleDrive", message: "HTTP 200 OK")

        let ftpOnly = store.entries(protocolFilter: .ftp)
        #expect(ftpOnly.count == 1)
        #expect(ftpOnly[0].host == "beta.internal")

        let hostOnly = store.entries(hostFilter: "alpha.internal")
        #expect(hostOnly.count == 1)
        #expect(hostOnly[0].protocolKind == .sftp)

        let queryOnly = store.entries(searchQuery: "530")
        #expect(queryOnly.count == 1)
        #expect(queryOnly[0].protocolKind == .ftp)
    }

    @Test("FileOpError and DirectoryLoadError preserve structured SSH host-key mismatch metadata")
    func carriesStructuredHostKeyMetadata() {
        let info = SSHHostKeyMismatchInfo(
            host: "edge.example.com",
            port: 2222,
            offendingKnownHostsPath: "/Users/test/.ssh/known_hosts",
            offendingLineNumber: 19,
            rawErrorSummary: "Host key verification failed."
        )
        let opErr = FileOpError(message: "Host key changed", sshHostKeyMismatch: info)
        #expect(opErr.isSSHHostKeyMismatch == true)
        #expect(opErr.sshHostKeyMismatch == info)

        let dirErr = DirectoryLoadError.sshHostKeyMismatch(path: "/srv/data", info: info)
        #expect(dirErr.isSSHHostKeyMismatch == true)
        #expect(dirErr.showsHostKeyRecoveryAction == true)
        #expect(dirErr.showsTranscriptAction == true)
        #expect(dirErr.sshHostKeyMismatchInfo == info)
    }

    // MARK: - Recovery Sheet Confirmation Gating & Retry

    private actor FingerprintLoaderGate {
        private var continuation: CheckedContinuation<Result<[SSHHostKeyFingerprint], FileOpError>, Never>?
        private var queuedResult: Result<[SSHHostKeyFingerprint], FileOpError>?

        func waitForResult() async -> Result<[SSHHostKeyFingerprint], FileOpError> {
            if let queued = queuedResult {
                queuedResult = nil
                return queued
            }
            return await withCheckedContinuation { cont in
                continuation = cont
            }
        }

        func resume(with result: Result<[SSHHostKeyFingerprint], FileOpError>) {
            if let cont = continuation {
                continuation = nil
                cont.resume(returning: result)
            } else {
                queuedResult = result
            }
        }
    }

    private actor ScriptedFingerprintLoader {
        private var responses: [Result<[SSHHostKeyFingerprint], FileOpError>]
        private(set) var invocationCount = 0

        init(responses: [Result<[SSHHostKeyFingerprint], FileOpError>]) {
            self.responses = responses
        }

        func next() -> Result<[SSHHostKeyFingerprint], FileOpError> {
            invocationCount += 1
            if !responses.isEmpty {
                return responses.removeFirst()
            }
            return .failure(FileOpError(message: "Unexpected extra scan"))
        }
    }

    private actor CancellationProbe {
        private(set) var invocationCount = 0
        private(set) var cancelledCount = 0

        func runAttempt(
            failUntilAttempt: Int,
            successFingerprints: [SSHHostKeyFingerprint]
        ) async -> Result<[SSHHostKeyFingerprint], FileOpError> {
            invocationCount += 1
            let attempt = invocationCount
            if attempt < failUntilAttempt {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    cancelledCount += 1
                    return .failure(FileOpError(message: "Cancelled"))
                }
                return .failure(FileOpError(message: "Timed out"))
            }
            return .success(successFingerprints)
        }
    }

    @MainActor
    @Test("Changed-key sheet disables confirm during load and on empty rawKeyLine, enabling only with valid key lines")
    func changedKeySheetEnforcesFingerprintGating() async {
        let info = SSHHostKeyMismatchInfo(
            host: "rebuilt.example.com",
            port: 2222,
            offendingKnownHostsPath: "/tmp/test_known_hosts",
            offendingLineNumber: 3,
            isUnknownHostKey: false
        )
        let gate = FingerprintLoaderGate()
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await gate.waitForResult()
            }
        )

        #expect(controller.confirmButton.isEnabled == false)
        #expect(controller.retryButton.isHidden == true)
        let rootsDuringLoad = controller.keyViewLoopRoots()
        let retryInLoopDuringLoad = rootsDuringLoad.contains(where: { $0 === controller.retryButton })
        #expect(retryInLoopDuringLoad == false)

        // Confirming before fingerprints arrive must be ignored.
        controller.triggerConfirmForTesting()
        #expect(controller.decision == .cancel)

        // Fingerprints without rawKeyLine must keep confirm disabled and surface Retry.
        let missingRawKey = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:MissingRawKeyLine",
            bits: 256,
            rawKeyLine: "   "
        )
        await gate.resume(with: .success([missingRawKey]))
        for _ in 0..<20 where controller.retryButton.isHidden {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(controller.confirmButton.isEnabled == false)
        #expect(controller.retryButton.isHidden == false)
        let rootsOnInvalidKey = controller.keyViewLoopRoots()
        let retryInLoopOnInvalidKey = rootsOnInvalidKey.contains(where: { $0 === controller.retryButton })
        #expect(retryInLoopOnInvalidKey == true)
    }

    @MainActor
    @Test("Recovery sheet shows Retry on scan failure, updates keyViewLoopRoots, and enables confirm after Retry succeeds")
    func recoverySheetRetryFlowAndKeyViewLoop() async {
        let validFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:VerifiedRetryKey123",
            bits: 256,
            rawKeyLine: "[retry.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIVerifiedRetryKey"
        )
        let loader = ScriptedFingerprintLoader(responses: [
            .failure(FileOpError(message: "Connection timed out")),
            .success([validFP]),
        ])
        let info = SSHHostKeyMismatchInfo(
            host: "retry.example.com",
            port: 2222,
            isUnknownHostKey: false
        )
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await loader.next()
            }
        )

        for _ in 0..<30 where controller.retryButton.isHidden {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(await loader.invocationCount == 1)
        #expect(controller.confirmButton.isEnabled == false)
        #expect(controller.retryButton.isHidden == false)
        let rootsAfterFailure = controller.keyViewLoopRoots()
        let retryVisibleInLoop = rootsAfterFailure.contains(where: { $0 === controller.retryButton })
        #expect(retryVisibleInLoop == true)

        controller.triggerRetryForTesting()
        for _ in 0..<30 where !controller.confirmButton.isEnabled {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(await loader.invocationCount == 2)
        #expect(controller.confirmButton.isEnabled == true)
        #expect(controller.retryButton.isHidden == true)
        let rootsAfterSuccess = controller.keyViewLoopRoots()
        let retryHiddenFromLoop = !rootsAfterSuccess.contains(where: { $0 === controller.retryButton })
        #expect(retryHiddenFromLoop == true)

        controller.triggerConfirmForTesting()
        #expect(controller.decision == .replaceKeyAndReconnect(fingerprints: [validFP]))
    }

    @MainActor
    @Test("Retry cancels previous in-flight fingerprint scan before starting a new attempt")
    func retryCancelsInFlightFingerprintScan() async {
        let validFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:FreshAfterCancel",
            bits: 256,
            rawKeyLine: "cancel.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFreshAfterCancel"
        )
        let probe = CancellationProbe()
        let info = SSHHostKeyMismatchInfo(
            host: "cancel.example.com",
            port: 22,
            isUnknownHostKey: true
        )
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await probe.runAttempt(failUntilAttempt: 2, successFingerprints: [validFP])
            }
        )

        for _ in 0..<20 where await probe.invocationCount == 0 {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(controller.confirmButton.isEnabled == false)
        controller.triggerRetryForTesting()

        for _ in 0..<30 where !controller.confirmButton.isEnabled {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(await probe.invocationCount == 2)
        #expect(await probe.cancelledCount == 1)
        #expect(controller.confirmButton.isEnabled == true)
    }

    // MARK: - Atomic known_hosts Replacement & Rollback

    @Test("replaceKnownHostKey atomically removes stale entry, pins verified fingerprint with 0600, and preserves other hosts")
    func atomicReplaceKnownHostKeySucceeds() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-replace-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let knownHostsURL = tempDir.appendingPathComponent("known_hosts")
        let staleLine = "[prod.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOldStaleKeyValue"
        let otherLine = "keep.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeepUnrelatedHostKey"
        try "\(staleLine)\n\(otherLine)\n".write(to: knownHostsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: knownHostsURL.path)

        let newLine = "[prod.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINewVerifiedHostKey"
        let newFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:NewVerifiedKey",
            bits: 256,
            rawKeyLine: newLine
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        let result = await SSHHostKeyService.replaceKnownHostKey(
            host: "prod.example.com",
            port: 2222,
            fingerprints: [newFP],
            knownHostsPath: knownHostsURL.path,
            controlMasterPool: pool,
            allowedBaseDirectory: tempDir
        )

        if case .failure(let err) = result {
            Issue.record("Expected atomic replacement to succeed, got: \(err.message)")
            return
        }

        let updated = try String(contentsOf: knownHostsURL, encoding: .utf8)
        #expect(!updated.contains(staleLine))
        #expect(updated.contains(otherLine))
        #expect(updated.contains(newLine))

        let attrs = try fm.attributesOfItem(atPath: knownHostsURL.path)
        let perms = (attrs[.posixPermissions] as? Int) ?? 0
        #expect(perms == 0o600)
    }

    @Test("replaceKnownHostKey restores previous known_hosts snapshot when writing verified keys fails after removal")
    func atomicReplaceKnownHostKeyRollsBackOnWriteFailure() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-rollback-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let knownHostsURL = tempDir.appendingPathComponent("known_hosts")
        let originalContent = """
            [prod.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOriginalKeyBeforeFailure
            other.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherHostKey
            """ + "\n"
        try originalContent.write(to: knownHostsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: knownHostsURL.path)

        let newFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:NewVerifiedKey",
            bits: 256,
            rawKeyLine: "[prod.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINewVerifiedHostKey"
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        let result = await SSHHostKeyService.replaceKnownHostKey(
            host: "prod.example.com",
            port: 2222,
            fingerprints: [newFP],
            knownHostsPath: knownHostsURL.path,
            controlMasterPool: pool,
            allowedBaseDirectory: tempDir,
            writeVerifiedKeyLines: { _, _ in
                throw FileOpError(message: "Simulated disk write failure")
            }
        )

        if case .success = result {
            Issue.record("Expected replaceKnownHostKey to fail when writing verified keys throws")
            return
        }

        let restored = try String(contentsOf: knownHostsURL, encoding: .utf8)
        #expect(restored == originalContent)
        let attrs = try fm.attributesOfItem(atPath: knownHostsURL.path)
        let perms = (attrs[.posixPermissions] as? Int) ?? 0
        #expect(perms == 0o600)
    }

    @Test("replaceKnownHostKey rejects empty verified fingerprints without modifying existing known_hosts")
    func atomicReplaceRejectsEmptyFingerprintsWithoutMutation() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-empty-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let knownHostsURL = tempDir.appendingPathComponent("known_hosts")
        let originalContent = "prod.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOriginalKey\n"
        try originalContent.write(to: knownHostsURL, atomically: true, encoding: .utf8)

        let result = await SSHHostKeyService.replaceKnownHostKey(
            host: "prod.example.com",
            port: 22,
            fingerprints: [],
            knownHostsPath: knownHostsURL.path,
            allowedBaseDirectory: tempDir
        )

        if case .success = result {
            Issue.record("Expected empty fingerprints to fail validation")
        }
        let after = try String(contentsOf: knownHostsURL, encoding: .utf8)
        #expect(after == originalContent)
    }

    @MainActor
    @Test("SSHHostKeyRecoveryCoordinator targets offendingKnownHostsPath when present")
    func coordinatorTargetsOffendingKnownHostsPath() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-coord-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let customKnownHostsURL = tempDir.appendingPathComponent("custom_known_hosts")
        let staleLine = "custom.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStaleCustomKey"
        try "\(staleLine)\n".write(to: customKnownHostsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: customKnownHostsURL.path)

        let info = SSHHostKeyMismatchInfo(
            host: "custom.example.com",
            port: 22,
            offendingKnownHostsPath: customKnownHostsURL.path,
            offendingLineNumber: 1,
            isUnknownHostKey: false
        )
        let newLine = "custom.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPinnedCustomKey"
        let newFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:PinnedCustom",
            bits: 256,
            rawKeyLine: newLine
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        let outcome = await SSHHostKeyRecoveryCoordinator.apply(
            decision: .replaceKeyAndReconnect(fingerprints: [newFP]),
            for: info,
            controlMasterPool: pool,
            allowedBaseDirectory: tempDir
        )

        if case .succeeded = outcome {
            let content = try String(contentsOf: customKnownHostsURL, encoding: .utf8)
            #expect(!content.contains(staleLine))
            #expect(content.contains(newLine))
        } else {
            Issue.record("Expected coordinator apply to succeed against offendingKnownHostsPath")
        }
    }

    // MARK: - known_hosts Path Containment, Symlink & Non-UTF-8 Protection

    @Test("Rejects known_hosts paths outside ~/.ssh, traversal paths, and symlinks")
    func rejectsOutsideSSHPathsAndSymlinks() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-sec-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let outsideFile = tempDir.appendingPathComponent("probe.txt")
        let fp = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:SecTestKey",
            bits: 256,
            rawKeyLine: "sec.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISecTestKey"
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        // Production paths must reject files outside ~/.ssh/.
        let outsideReplace = await SSHHostKeyService.replaceKnownHostKey(
            host: "sec.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: outsideFile.path,
            controlMasterPool: pool
        )
        if case .success = outsideReplace {
            Issue.record("Expected replaceKnownHostKey to reject path outside ~/.ssh/")
        }

        let outsideTrust = SSHHostKeyService.trustUnknownHostKey(
            host: "sec.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: outsideFile.path,
            controlMasterPool: pool
        )
        if case .success = outsideTrust {
            Issue.record("Expected trustUnknownHostKey to reject path outside ~/.ssh/")
        }

        let outsideArgs = SSHHostKeyService.buildRemoveKeyArguments(
            host: "sec.example.com",
            port: 22,
            knownHostsPath: outsideFile.path
        )
        if case .success = outsideArgs {
            Issue.record("Expected buildRemoveKeyArguments to reject path outside ~/.ssh/")
        }

        // Symlink inside an allowed base directory must still be rejected (use allowed filename so symlink check is exercised).
        let allowedDir = tempDir.appendingPathComponent("allowed_ssh", isDirectory: true)
        try fm.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try "original-outside".write(to: outsideFile, atomically: true, encoding: .utf8)
        let symlinkFile = allowedDir.appendingPathComponent("known_hosts")
        try fm.createSymbolicLink(at: symlinkFile, withDestinationURL: outsideFile)

        let symlinkReplace = await SSHHostKeyService.replaceKnownHostKey(
            host: "sec.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: symlinkFile.path,
            controlMasterPool: pool,
            allowedBaseDirectory: allowedDir
        )
        if case .success = symlinkReplace {
            Issue.record("Expected replaceKnownHostKey to reject symlink target")
        }

        let symlinkTrust = SSHHostKeyService.trustUnknownHostKey(
            host: "sec.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: symlinkFile.path,
            controlMasterPool: pool,
            allowedBaseDirectory: allowedDir
        )
        if case .success = symlinkTrust {
            Issue.record("Expected trustUnknownHostKey to reject symlink target")
        }
        #expect(try String(contentsOf: outsideFile, encoding: .utf8) == "original-outside")

        // Traversal via .. must be rejected.
        let traversalPath = allowedDir.appendingPathComponent("../probe.txt").path
        let traversalTrust = SSHHostKeyService.trustUnknownHostKey(
            host: "sec.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: traversalPath,
            controlMasterPool: pool,
            allowedBaseDirectory: allowedDir
        )
        if case .success = traversalTrust {
            Issue.record("Expected trustUnknownHostKey to reject .. traversal path")
        }
    }

    @Test("Rejects non-known_hosts filenames inside ~/.ssh such as authorized_keys, config, and private keys")
    func rejectsNonKnownHostsFilenamesInsideSSH() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-fname-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fp = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:FilenameGuardKey",
            bits: 256,
            rawKeyLine: "fname.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFilenameGuardKey"
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        for sensitiveName in ["authorized_keys", "config", "id_ed25519", "id_rsa"] {
            let stderr = """
                @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
                @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
                @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
                Offending ED25519 key in ~/.ssh/\(sensitiveName):1
                Host key verification failed.
                """
            let parsed = SSHHostKeyService.parseHostKeyError(
                stderr: stderr,
                fallbackHost: "fname.example.com",
                fallbackPort: 22
            )
            #expect(parsed != nil)
            #expect(parsed?.offendingKnownHostsPath == nil)
            #expect(parsed?.offendingLineNumber == nil)

            let directInfo = SSHHostKeyMismatchInfo(
                host: "fname.example.com",
                port: 22,
                offendingKnownHostsPath: "~/.ssh/\(sensitiveName)",
                offendingLineNumber: 1
            )
            #expect(directInfo.targetKnownHostsPath == SSHHostKeyService.defaultKnownHostsPath)

            let sensitiveURL = tempDir.appendingPathComponent(sensitiveName)
            try "original-\(sensitiveName)\n".write(to: sensitiveURL, atomically: true, encoding: .utf8)

            let trustResult = SSHHostKeyService.trustUnknownHostKey(
                host: "fname.example.com",
                port: 22,
                fingerprints: [fp],
                knownHostsPath: sensitiveURL.path,
                controlMasterPool: pool,
                allowedBaseDirectory: tempDir
            )
            if case .success = trustResult {
                Issue.record("Expected trustUnknownHostKey to reject \(sensitiveName)")
            }

            let replaceResult = await SSHHostKeyService.replaceKnownHostKey(
                host: "fname.example.com",
                port: 22,
                fingerprints: [fp],
                knownHostsPath: sensitiveURL.path,
                controlMasterPool: pool,
                allowedBaseDirectory: tempDir
            )
            if case .success = replaceResult {
                Issue.record("Expected replaceKnownHostKey to reject \(sensitiveName)")
            }

            let removeArgs = SSHHostKeyService.buildRemoveKeyArguments(
                host: "fname.example.com",
                port: 22,
                knownHostsPath: sensitiveURL.path,
                allowedBaseDirectory: tempDir
            )
            if case .success = removeArgs {
                Issue.record("Expected buildRemoveKeyArguments to reject \(sensitiveName)")
            }

            #expect(try String(contentsOf: sensitiveURL, encoding: .utf8) == "original-\(sensitiveName)\n")
        }
    }

    @Test("Allows a symlinked ~/.ssh base directory while still rejecting a symlinked known_hosts file")
    func allowsSymlinkedSSHBaseDirectory() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-symlink-dir-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let realSSHDir = tempDir.appendingPathComponent("dotfiles_ssh", isDirectory: true)
        try fm.createDirectory(at: realSSHDir, withIntermediateDirectories: true)
        let symlinkedSSHDir = tempDir.appendingPathComponent("home_ssh", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkedSSHDir, withDestinationURL: realSSHDir)

        let knownHostsViaSymlinkDir = symlinkedSSHDir.appendingPathComponent("known_hosts")
        let keyLine = "symlink-dir.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISymlinkDirKey"
        let fp = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:SymlinkDirKey",
            bits: 256,
            rawKeyLine: keyLine
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        let trustResult = SSHHostKeyService.trustUnknownHostKey(
            host: "symlink-dir.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: knownHostsViaSymlinkDir.path,
            controlMasterPool: pool,
            allowedBaseDirectory: symlinkedSSHDir
        )
        if case .failure(let err) = trustResult {
            Issue.record("Expected symlinked base directory to succeed, got: \(err.message)")
            return
        }

        let realKnownHosts = realSSHDir.appendingPathComponent("known_hosts")
        let content = try String(contentsOf: realKnownHosts, encoding: .utf8)
        #expect(content.contains(keyLine))
        let attrs = try fm.attributesOfItem(atPath: realKnownHosts.path)
        let perms = (attrs[.posixPermissions] as? Int) ?? 0
        #expect(perms == 0o600)

        // A symlinked known_hosts file inside the symlinked base directory must still be rejected.
        let outsideTarget = tempDir.appendingPathComponent("outside.txt")
        try "untouched".write(to: outsideTarget, atomically: true, encoding: .utf8)
        let symlinkedKnownHosts2 = realSSHDir.appendingPathComponent("known_hosts2")
        try fm.createSymbolicLink(at: symlinkedKnownHosts2, withDestinationURL: outsideTarget)

        let badTargetResult = SSHHostKeyService.trustUnknownHostKey(
            host: "symlink-dir.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: symlinkedSSHDir.appendingPathComponent("known_hosts2").path,
            controlMasterPool: pool,
            allowedBaseDirectory: symlinkedSSHDir
        )
        if case .success = badTargetResult {
            Issue.record("Expected symlinked known_hosts target inside symlinked base directory to be rejected")
        }
        #expect(try String(contentsOf: outsideTarget, encoding: .utf8) == "untouched")
    }

    @Test("Refuses to truncate non-UTF-8 existing known_hosts file")
    func refusesToTruncateNonUTF8KnownHostsFile() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-ssh-utf8-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let binaryKnownHostsURL = tempDir.appendingPathComponent("known_hosts")
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0x81, 0x00, 0xC0])
        try invalidUTF8.write(to: binaryKnownHostsURL)

        let fp = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:Utf8GuardKey",
            bits: 256,
            rawKeyLine: "utf8.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIUtf8GuardKey"
        )
        let pool = SSHControlMasterPool(baseDirectoryPath: tempDir.appendingPathComponent("ctl").path)

        let result = SSHHostKeyService.trustUnknownHostKey(
            host: "utf8.example.com",
            port: 22,
            fingerprints: [fp],
            knownHostsPath: binaryKnownHostsURL.path,
            controlMasterPool: pool,
            allowedBaseDirectory: tempDir
        )
        if case .success = result {
            Issue.record("Expected trustUnknownHostKey to fail on non-UTF-8 file")
        }

        let afterData = try Data(contentsOf: binaryKnownHostsURL)
        #expect(afterData == invalidUTF8)
    }

    // MARK: - Sheet Accessibility: Key-View Loop, Labels, Announcements & 200% Text Scale

    @MainActor
    private final class MockSSHAnnouncementPoster: AccessibilityAnnouncementPosting {
        struct Entry {
            let message: String
            let priority: NSAccessibilityPriorityLevel
            let element: Any?
        }

        var posted: [Entry] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(Entry(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class ImmediateAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class Work: AccessibilityScheduledWork {
            var isCancelled = false
            func cancel() { isCancelled = true }
        }

        private var pending: [(work: Work, action: @MainActor @Sendable () -> Void)] = []

        var activePendingCount: Int {
            pending.filter { !$0.work.isCancelled }.count
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let work = Work()
            pending.append((work: work, action: action))
            return work
        }

        func flushAll() {
            let snapshot = pending
            pending.removeAll()
            for item in snapshot where !item.work.isCancelled {
                item.action()
            }
        }
    }

    @MainActor
    @Test("confirmButton enters live nextKeyView chain after first-attempt async success and fingerprintTextView sits in visual tab order with labels")
    func firstAttemptSuccessRebuildsKeyViewLoopAndExposesLabels() async {
        let validFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:FirstAttemptVerified",
            bits: 256,
            rawKeyLine: "first.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFirstAttemptVerified"
        )
        let gate = FingerprintLoaderGate()
        let info = SSHHostKeyMismatchInfo(
            host: "first.example.com",
            port: 22,
            isUnknownHostKey: false
        )
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await gate.waitForResult()
            }
        )

        // Initial key-view loop excludes disabled confirmButton and hidden retryButton, includes fingerprintTextView.
        #expect(controller.preferredInitialFirstResponder() === controller.cancelButton)
        #expect(controller.cancelButton.keyEquivalent == "\u{1b}")
        #expect(controller.confirmButton.keyEquivalent.isEmpty)
        #expect(controller.fingerprintTextViewForTesting.nextKeyView === controller.viewTranscriptButton)
        #expect(controller.viewTranscriptButton.nextKeyView === controller.cancelButton)
        #expect(controller.cancelButton.nextKeyView === controller.fingerprintTextViewForTesting)

        // Accessible labels on fingerprintTextView and fingerprintSpinner.
        let titleElement = controller.fingerprintTextViewForTesting.accessibilityTitleUIElement() as AnyObject?
        #expect(titleElement === controller.fingerprintHeaderLabelForTesting)
        let fpLabel = controller.fingerprintTextViewForTesting.accessibilityLabel() ?? ""
        #expect(!fpLabel.isEmpty)
        let spinnerLabel = controller.fingerprintSpinnerForTesting.accessibilityLabel() ?? ""
        #expect(!spinnerLabel.isEmpty)

        // First-attempt success never shows retryButton, yet MUST rebuild the live key-view loop to include confirmButton.
        await gate.resume(with: .success([validFP]))
        for _ in 0..<30 where !controller.confirmButton.isEnabled {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(controller.confirmButton.isEnabled == true)
        #expect(controller.retryButton.isHidden == true)
        #expect(controller.fingerprintTextViewForTesting.nextKeyView === controller.viewTranscriptButton)
        #expect(controller.viewTranscriptButton.nextKeyView === controller.cancelButton)
        #expect(controller.cancelButton.nextKeyView === controller.confirmButton)
        #expect(controller.confirmButton.nextKeyView === controller.fingerprintTextViewForTesting)
    }

    @MainActor
    @Test("SSHHostKeyRecoverySheetController announces loading, loaded, invalid-key, and failure states on .sshHostKey channel")
    func recoverySheetAnnouncesAllFetchStates() async {
        #expect(AccessibilityAnnouncementChannel.sshHostKey.defaultDebounceInterval == 0.15)

        let poster = MockSSHAnnouncementPoster()
        let scheduler = ImmediateAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let validFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:AnnouncedVerifiedKey",
            bits: 256,
            rawKeyLine: "announce.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAnnouncedVerifiedKey"
        )
        let invalidFP = SSHHostKeyFingerprint(
            keyType: "ED25519",
            sha256Fingerprint: "SHA256:NoRawLine",
            bits: 256,
            rawKeyLine: ""
        )
        let loader = ScriptedFingerprintLoader(responses: [
            .failure(FileOpError(message: "Host unreachable")),
            .success([invalidFP]),
            .success([invalidFP, validFP]),
        ])
        let info = SSHHostKeyMismatchInfo(
            host: "announce.example.com",
            port: 2222,
            isUnknownHostKey: true
        )
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await loader.next()
            },
            announcementService: service
        )

        // Loading announcement (.low) is scheduled on .sshHostKey before fetch completes.
        scheduler.flushAll()
        let hasLowLoading = poster.posted.contains(where: { $0.priority == .low })
        #expect(hasLowLoading == true)

        // Wait for attempt 1 failure (.high immediate delivery).
        for _ in 0..<30 where controller.retryButton.isHidden {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        let hasHighFailure = poster.posted.contains(where: { entry in
            entry.priority == .high && entry.message.contains("Host unreachable")
        })
        #expect(hasHighFailure == true)

        // Attempt 2: missing rawKeyLine -> .high immediate delivery.
        controller.triggerRetryForTesting()
        for _ in 0..<30 where await loader.invocationCount < 2 || controller.retryButton.isHidden {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        let highCountAfterInvalid = poster.posted.filter { $0.priority == .high }.count
        #expect(highCountAfterInvalid >= 2)

        // Attempt 3: verified key loaded -> .medium announcement with key summary.
        controller.triggerRetryForTesting()
        for _ in 0..<30 where !controller.confirmButton.isEnabled {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        scheduler.flushAll()
        let hasMediumLoaded = poster.posted.contains(where: { entry in
            entry.priority == .medium && entry.message.contains("SHA256:AnnouncedVerifiedKey")
        })
        #expect(hasMediumLoaded == true)

        // Every posted announcement targets the sheet window.
        for entry in poster.posted {
            let elementObj = entry.element as AnyObject?
            #expect(elementObj === controller.window)
        }
    }

    @MainActor
    @Test("applyTextScale at 200% expands warning card, labels, and footer buttons without clipping")
    func textScale200ExpandsSheetWithoutClipping() {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        AppState.shared.applyTextScale(1.0)
        let info = SSHHostKeyMismatchInfo(
            host: "scale.example.com",
            port: 2222,
            offendingKnownHostsPath: SSHHostKeyService.defaultKnownHostsPath,
            offendingLineNumber: 12,
            isUnknownHostKey: false
        )
        let gate = FingerprintLoaderGate()
        let controller = SSHHostKeyRecoverySheetController(
            info: info,
            fingerprintLoader: { _, _ in
                await gate.waitForResult()
            }
        )

        let baseWarningCardHeight = controller.warningCardForTesting.frame.height
        let baseWarningLabelHeight = controller.warningLabelForTesting.frame.height
        let baseOffendingLabelHeight = controller.offendingLabelForTesting.frame.height
        let baseTranscriptWidth = controller.viewTranscriptButton.frame.width
        let baseConfirmWidth = controller.confirmButton.frame.width

        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()

        #expect(controller.warningCardForTesting.frame.height > baseWarningCardHeight)
        #expect(controller.warningLabelForTesting.frame.height > baseWarningLabelHeight)
        #expect(controller.offendingLabelForTesting.frame.height > baseOffendingLabelHeight)
        #expect(controller.viewTranscriptButton.frame.width > baseTranscriptWidth)
        #expect(controller.confirmButton.frame.width > baseConfirmWidth)

        // Footer buttons fit inside the content view without horizontal overlap.
        if let contentBounds = controller.window?.contentView?.bounds {
            #expect(controller.viewTranscriptButton.frame.maxX < controller.cancelButton.frame.minX)
            #expect(controller.cancelButton.frame.maxX < controller.confirmButton.frame.minX)
            #expect(controller.confirmButton.frame.maxX <= contentBounds.width)
            #expect(controller.fingerprintScrollViewForTesting.hasVerticalScroller == true)
        } else {
            Issue.record("Expected sheet window contentView to exist")
        }
    }

    // MARK: - DirectoryErrorOverlayView Error Surfacing

    @MainActor
    @Test("DirectoryErrorOverlayView surfaces known_hosts write failures instead of silently ignoring them")
    func directoryErrorOverlaySurfacesKnownHostsFailure() async {
        let previousHandler = SSHHostKeyRecoverySheetController.presentationHandlerForTesting
        defer { SSHHostKeyRecoverySheetController.presentationHandlerForTesting = previousHandler }

        SSHHostKeyRecoverySheetController.presentationHandlerForTesting = { _ in
            .replaceKeyAndReconnect(fingerprints: [])
        }

        let info = SSHHostKeyMismatchInfo(
            host: "overlay.example.com",
            port: 22,
            isUnknownHostKey: false
        )
        let overlay = DirectoryErrorOverlayView(frame: NSRect(x: 0, y: 0, width: 240, height: 220), compact: true)
        var retryCalled = false
        overlay.onRetry = { retryCalled = true }
        overlay.configure(error: .sshHostKeyMismatch(path: "/srv/data", info: info))

        await overlay.performHostKeyRecoveryForTesting(info: info)

        #expect(retryCalled == false)
        #expect(overlay.recoveryErrorMessage != nil)
        if let message = overlay.recoveryErrorMessage {
            #expect(!message.isEmpty)
            #expect(overlay.displayedDetailTextForTesting == message)
        }
    }

    // MARK: - ProtocolTranscriptWindowController Coalescing & Lifecycle

    @MainActor
    @Test("ProtocolTranscriptWindowController unsubscribes on windowWillClose, does zero refreshes while closed, and refreshes fresh state on reopen")
    func protocolTranscriptUnsubscribesOnWindowCloseAndRefreshesOnReopen() async {
        let store = ProtocolTranscriptStore(capacity: 2_000)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(50))
        defer { controller.window?.close() }

        #expect(controller.isSubscribedToStoreForTesting == false)

        controller.showWindow(nil)
        #expect(controller.window?.isVisible == true)
        #expect(controller.isSubscribedToStoreForTesting == true)

        store.record(
            protocolKind: .sftp,
            direction: .command,
            host: "initial.internal",
            message: "ls /initial"
        )
        for _ in 0..<50 where !controller.transcriptStringForTesting.contains("ls /initial") {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        #expect(controller.transcriptStringForTesting.contains("ls /initial"))
        #expect(controller.hostPopUp.items.contains("initial.internal"))

        // Close window: observer is removed and any pending coalesced refresh is cancelled.
        controller.window?.close()
        #expect(controller.window?.isVisible == false)
        #expect(controller.isSubscribedToStoreForTesting == false)

        let refreshCountAfterClose = controller.refreshCountForTesting
        for idx in 1...200 {
            store.record(
                protocolKind: .webdav,
                direction: .response,
                host: "closed-burst.internal",
                message: "closed-entry-\(idx)"
            )
        }
        try? await Task.sleep(for: .milliseconds(150))
        await Task.yield()
        #expect(controller.refreshCountForTesting == refreshCountAfterClose)

        // Reopen window: re-subscribes and renders all fresh entries and hosts recorded while closed.
        controller.showWindow(nil)
        #expect(controller.window?.isVisible == true)
        #expect(controller.isSubscribedToStoreForTesting == true)
        #expect(controller.refreshCountForTesting > refreshCountAfterClose)
        #expect(controller.transcriptStringForTesting.contains("closed-entry-200"))
        #expect(controller.hostPopUp.items.contains("closed-burst.internal"))
    }

    @MainActor
    @Test("ProtocolTranscriptWindowController coalesces a 2,000-entry burst into bounded refreshes with fast wall-clock time")
    func protocolTranscriptCoalesces2000EntryBurst() async {
        let store = ProtocolTranscriptStore(capacity: 2_000)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(50))
        defer { controller.window?.close() }

        controller.showWindow(nil)
        let baselineRefreshes = controller.refreshCountForTesting

        let start = ContinuousClock.now
        for idx in 1...2_000 {
            store.record(
                protocolKind: idx.isMultiple(of: 2) ? .sftp : .ssh,
                direction: idx.isMultiple(of: 2) ? .response : .command,
                host: idx.isMultiple(of: 2) ? "host-2.internal" : "host-1.internal",
                message: "burst-entry-\(idx)"
            )
        }

        for _ in 0..<200 where !controller.transcriptStringForTesting.contains("burst-entry-2000") {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        let elapsed = ContinuousClock.now - start

        // Allow another coalescing window to ensure no trailing uncoalesced refreshes fire.
        try? await Task.sleep(for: .milliseconds(100))
        await Task.yield()

        let burstRefreshes = controller.refreshCountForTesting - baselineRefreshes
        #expect(burstRefreshes >= 1)
        #expect(burstRefreshes <= 3)
        #expect(elapsed < .seconds(5))
        #expect(controller.transcriptStringForTesting.contains("burst-entry-2000"))
        #expect(controller.hostPopUp.items.contains("host-1.internal"))
        #expect(controller.hostPopUp.items.contains("host-2.internal"))
    }

    @MainActor
    @Test("Calling store.clear() during a pending coalesced refresh clears the transcript view and resets host options")
    func protocolTranscriptClearDuringPendingCoalescedRefreshClearsViewAndHosts() async {
        let store = ProtocolTranscriptStore(capacity: 200)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(60))
        defer { controller.window?.close() }

        controller.showWindow(nil)
        store.record(
            protocolKind: .ftp,
            direction: .command,
            host: "ephemeral.internal",
            message: "LIST /tmp"
        )
        for _ in 0..<50 where !controller.transcriptStringForTesting.contains("LIST /tmp") {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        #expect(controller.hostPopUp.items.contains("ephemeral.internal"))

        // Trigger a pending coalesced refresh and immediately clear the store before the window elapses.
        store.record(
            protocolKind: .ftp,
            direction: .response,
            host: "ephemeral.internal",
            message: "226 Transfer complete"
        )
        store.clear()

        for _ in 0..<50 where controller.transcriptStringForTesting.contains("LIST /tmp") || controller.hostPopUp.items.count > 1 {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        #expect(!controller.transcriptStringForTesting.contains("LIST /tmp"))
        #expect(!controller.transcriptStringForTesting.contains("226 Transfer complete"))
        #expect(controller.filteredEntries().isEmpty)
        #expect(controller.hostPopUp.items == [GotooL10n.text("transcript.filter.allHosts", defaultValue: "All Hosts")])
    }

    @MainActor
    @Test("Reopening a paused ProtocolTranscriptWindowController preserves frozenEntries until Resume")
    func protocolTranscriptReopeningPausedWindowPreservesFrozenEntriesUntilResume() async {
        let store = ProtocolTranscriptStore(capacity: 200)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(50))
        defer { controller.window?.close() }

        controller.showWindow(nil)
        store.record(
            protocolKind: .sftp,
            direction: .command,
            host: "host-a.internal",
            message: "before-pause"
        )
        for _ in 0..<50 where !controller.transcriptStringForTesting.contains("before-pause") {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }

        controller.togglePause()
        #expect(controller.isPaused == true)

        controller.window?.close()
        #expect(controller.isSubscribedToStoreForTesting == false)

        store.record(
            protocolKind: .sftp,
            direction: .response,
            host: "host-b.internal",
            message: "while-paused-and-closed"
        )

        controller.showWindow(nil)
        #expect(controller.isPaused == true)
        #expect(controller.isSubscribedToStoreForTesting == true)
        #expect(controller.filteredEntries().count == 1)
        #expect(controller.filteredEntries().first?.message == "before-pause")
        #expect(controller.transcriptStringForTesting.contains("before-pause"))
        #expect(!controller.transcriptStringForTesting.contains("while-paused-and-closed"))

        controller.togglePause()
        #expect(controller.isPaused == false)
        #expect(controller.filteredEntries().count == 2)
        #expect(controller.transcriptStringForTesting.contains("while-paused-and-closed"))
        #expect(controller.hostPopUp.items.contains("host-b.internal"))
    }

    // MARK: - ProtocolTranscriptWindowController Accessibility, Layout & Announcements

    @MainActor
    @Test("ProtocolTranscriptWindowController lays out toolbar with zero overlap at 640x340 and 200% text scale")
    func protocolTranscriptToolbarLayoutAtMinSizeAnd200PercentScale() {
        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            SettingsStore.save(originalSettings)
        }

        AppState.shared.applyTextScale(1.0)
        let store = ProtocolTranscriptStore(capacity: 200)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(50))
        defer { controller.window?.close() }

        controller.window?.setContentSize(NSSize(width: 640, height: 340))
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: controller.window))

        let controls: [NSView] = [
            controller.protocolPopUp,
            controller.hostPopUp,
            controller.searchField,
            controller.pauseButton,
            controller.clearButton,
            controller.copyButton,
            controller.exportButton,
        ]

        let baseToolbarBounds = controller.toolbarViewForTesting.bounds
        let baseToolbarHeight = controller.toolbarViewForTesting.frame.height
        let baseStatusHeight = controller.statusBarViewForTesting.frame.height
        let basePauseWidth = controller.pauseButton.frame.width

        for idx in controls.indices {
            let frame = controls[idx].frame
            #expect(frame.minX >= 0)
            #expect(frame.maxX <= baseToolbarBounds.width)
            #expect(frame.minY >= 0)
            #expect(frame.maxY <= baseToolbarBounds.height)
            #expect(frame.height >= controls[idx].intrinsicContentSize.height)
            for other in (idx + 1)..<controls.count {
                #expect(!frame.intersects(controls[other].frame))
            }
        }
        #expect(controller.transcriptScrollViewForTesting.frame.height >= 80)

        // Scale to 200% and verify relayout expands toolbar, status bar, and controls without overlap or clipping.
        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()

        let scaledToolbarBounds = controller.toolbarViewForTesting.bounds
        #expect(controller.toolbarViewForTesting.frame.height > baseToolbarHeight)
        #expect(controller.statusBarViewForTesting.frame.height > baseStatusHeight)
        #expect(controller.pauseButton.frame.width > basePauseWidth)
        #expect(controller.transcriptScrollViewForTesting.frame.height >= 80)

        for idx in controls.indices {
            let frame = controls[idx].frame
            #expect(frame.minX >= 0)
            #expect(frame.maxX <= scaledToolbarBounds.width)
            #expect(frame.minY >= 0)
            #expect(frame.maxY <= scaledToolbarBounds.height)
            #expect(frame.height >= controls[idx].intrinsicContentSize.height)
            for other in (idx + 1)..<controls.count {
                #expect(!frame.intersects(controls[other].frame))
            }
        }
    }

    @MainActor
    @Test("ProtocolTranscriptWindowController exposes accessibility labels, dynamic search clear-button key-view loop, and stable Pause toggle state")
    func protocolTranscriptLabelsKeyViewLoopAndPauseToggle() {
        let store = ProtocolTranscriptStore(capacity: 200)
        let controller = ProtocolTranscriptWindowController(store: store, coalescingInterval: .milliseconds(50))
        defer { controller.window?.close() }

        // Programmatic accessibility labels on protocol filter, host filter, search field, and transcript log.
        let protoLabel = controller.protocolPopUp.accessibilityLabel() ?? ""
        let hostLabel = controller.hostPopUp.accessibilityLabel() ?? ""
        let searchLabel = controller.searchField.textField.accessibilityLabel() ?? ""
        let transcriptLabel = controller.transcriptTextViewForTesting.accessibilityLabel() ?? ""
        #expect(!protoLabel.isEmpty)
        #expect(!hostLabel.isEmpty)
        #expect(!searchLabel.isEmpty)
        #expect(!transcriptLabel.isEmpty)

        // Initial key-view loop excludes hidden search clear button.
        let clearBtn = controller.searchField.clearButtonForTesting
        #expect(clearBtn.isHidden == true)
        #expect(controller.searchField.textField.nextKeyView === controller.pauseButton)

        // Entering search text reveals clear button and dynamically inserts it into the key-view loop.
        controller.searchField.stringValue = "sftp"
        controller.searchField.onTextChanged?("sftp")
        #expect(clearBtn.isHidden == false)
        #expect(controller.searchField.textField.nextKeyView === clearBtn)
        #expect(clearBtn.nextKeyView === controller.pauseButton)

        // Clearing search hides clear button and removes it from the key-view loop.
        clearBtn.performClick(nil)
        #expect(clearBtn.isHidden == true)
        #expect(controller.searchField.textField.nextKeyView === controller.pauseButton)

        // Pause button keeps a stable "Pause" title and toggles only .toggle accessibilityValue (0 -> 1 -> 0).
        let expectedPauseTitle = GotooL10n.text("transcript.button.pause", defaultValue: "Pause")
        #expect(controller.pauseButton.title == expectedPauseTitle)
        #expect(controller.pauseButton.isToggleable == true)
        #expect(controller.pauseButton.isToggledOn == false)
        #expect(controller.pauseButton.accessibilitySubrole() == .toggle)
        #expect((controller.pauseButton.accessibilityValue() as? Int) == 0)

        controller.togglePause()
        #expect(controller.isPaused == true)
        #expect(controller.pauseButton.title == expectedPauseTitle)
        #expect(controller.pauseButton.isToggledOn == true)
        #expect(controller.pauseButton.accessibilitySubrole() == .toggle)
        #expect((controller.pauseButton.accessibilityValue() as? Int) == 1)

        controller.togglePause()
        #expect(controller.isPaused == false)
        #expect(controller.pauseButton.title == expectedPauseTitle)
        #expect(controller.pauseButton.isToggledOn == false)
        #expect(controller.pauseButton.accessibilitySubrole() == .toggle)
        #expect((controller.pauseButton.accessibilityValue() as? Int) == 0)
    }

    @MainActor
    @Test("ProtocolTranscriptWindowController announces user actions and export errors on .protocolTranscript without flooding on reloadTranscript")
    func protocolTranscriptAnnouncements() throws {
        #expect(AccessibilityAnnouncementChannel.protocolTranscript.defaultDebounceInterval == 0.15)

        let poster = MockSSHAnnouncementPoster()
        let scheduler = ImmediateAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let store = ProtocolTranscriptStore(capacity: 200)
        store.record(protocolKind: .sftp, direction: .command, host: "announce.internal", message: "ls /srv")
        let controller = ProtocolTranscriptWindowController(
            store: store,
            coalescingInterval: .milliseconds(50),
            announcementService: service
        )
        defer { controller.window?.close() }

        // Initial load and reloadTranscript() must not post any announcements.
        controller.reloadTranscript(scrollToBottom: false)
        scheduler.flushAll()
        #expect(poster.posted.isEmpty)

        // Pause and Resume post .medium announcements.
        controller.togglePause()
        scheduler.flushAll()
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .medium)

        controller.togglePause()
        scheduler.flushAll()
        #expect(poster.posted.count == 2)
        #expect(poster.posted.last?.priority == .medium)

        // Copy posts .medium announcement.
        controller.triggerCopyForTesting()
        scheduler.flushAll()
        #expect(poster.posted.count == 3)
        #expect(poster.posted.last?.priority == .medium)

        // Clear posts .medium announcement.
        controller.triggerClearForTesting()
        scheduler.flushAll()
        #expect(poster.posted.count == 4)
        #expect(poster.posted.last?.priority == .medium)

        // Export success posts .medium announcement; export failure posts immediate .high announcement.
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-transcript-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let exportFile = tempDir.appendingPathComponent("transcript.log")
        controller.exportTranscriptForTesting(to: exportFile)
        scheduler.flushAll()
        #expect(poster.posted.count == 5)
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message.contains("transcript.log") == true)

        // Writing to a directory URL fails and delivers an immediate .high priority error announcement.
        controller.exportTranscriptForTesting(to: tempDir)
        #expect(poster.posted.count == 6)
        #expect(poster.posted.last?.priority == .high)

        // Every posted announcement targets the transcript window.
        for entry in poster.posted {
            let elementObj = entry.element as AnyObject?
            #expect(elementObj === controller.window)
        }
    }
}
