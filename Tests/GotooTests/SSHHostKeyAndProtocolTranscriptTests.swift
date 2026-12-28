import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("SSH Host-Key Recovery & Protocol Transcript")
struct SSHHostKeyAndProtocolTranscriptTests {

    // MARK: - OpenSSH Host-Key Error Parsing

    @Test("Parses OpenSSH REMOTE HOST IDENTIFICATION HAS CHANGED stderr with offending line and custom port")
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
            fallbackHost: "fallback.local",
            fallbackPort: 22
        )

        #expect(parsed != nil)
        #expect(parsed?.host == "prod.example.com")
        #expect(parsed?.port == 2222)
        #expect(parsed?.offendingKnownHostsPath == "/Users/alice/.ssh/known_hosts")
        #expect(parsed?.offendingLineNumber == 42)
        #expect(parsed?.isUnknownHostKey == false)
    }

    @Test("Parses OpenSSH host-key mismatch using fallback host and default port 22")
    func parsesChangedHostKeyDefaultPort() {
        let stderr = """
            Offending RSA key in /Users/bob/.ssh/known_hosts:7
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
            controlMasterPool: pool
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
            knownHostsPath: knownHostsURL.path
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
            controlMasterPool: pool
        )

        if case .succeeded = outcome {
            let content = try String(contentsOf: customKnownHostsURL, encoding: .utf8)
            #expect(!content.contains(staleLine))
            #expect(content.contains(newLine))
        } else {
            Issue.record("Expected coordinator apply to succeed against offendingKnownHostsPath")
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
}
