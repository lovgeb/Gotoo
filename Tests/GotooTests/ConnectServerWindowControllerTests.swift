import AppKit
import Foundation
import Testing
@testable import GotooCore

private actor ConnectionTestGate {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var resultContinuation: CheckedContinuation<Result<String, FileOpError>, Never>?
    private var pendingResult: Result<String, FileOpError>?

    func awaitResult() async -> Result<String, FileOpError> {
        hasStarted = true
        startedContinuation?.resume()
        startedContinuation = nil
        if let pendingResult {
            self.pendingResult = nil
            return pendingResult
        }
        return await withCheckedContinuation { continuation in
            resultContinuation = continuation
        }
    }

    func waitUntilStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func finish(with result: Result<String, FileOpError>) {
        if let continuation = resultContinuation {
            resultContinuation = nil
            continuation.resume(returning: result)
        } else {
            pendingResult = result
        }
    }
}

private actor SessionTokenRecorder {
    private var tokens: [String?] = []

    func record(_ token: String?) {
        tokens.append(token)
    }

    func snapshot() -> [String?] {
        tokens
    }
}

@Suite("ConnectServerWindowController Hardening Tests", .serialized)
@MainActor
struct ConnectServerWindowControllerTests {

    @MainActor
    private final class RecordingAnnouncementPoster: AccessibilityAnnouncementPosting {
        struct Entry {
            let message: String
            let priority: NSAccessibilityPriorityLevel
        }

        private(set) var posted: [Entry] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(Entry(message: message, priority: priority))
        }
    }

    @MainActor
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }
    }

    @MainActor
    private final class ManualTestScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
        }
    }

    private func makeAnnouncementHarness() -> (
        service: AccessibilityAnnouncementService,
        poster: RecordingAnnouncementPoster,
        scheduler: ManualTestScheduler
    ) {
        let clock = VirtualClock()
        let poster = RecordingAnnouncementPoster()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )
        return (service, poster, scheduler)
    }

    private func makeSampleServer(
        id: UUID = UUID(),
        name: String = "Staging SFTP",
        kind: ServerProtocolKind = .sftp,
        host: String = "staging.example.com",
        port: Int = 2222,
        username: String = "deploy",
        basePath: String = "/srv/app",
        proxyJump: String? = "bastion.example.com",
        groupPath: [String] = ["Infra", "EU"]
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            id: id,
            name: name,
            kind: kind,
            host: host,
            port: port,
            username: username,
            basePath: basePath,
            useTLS: false,
            allowInsecureTLS: false,
            sshIdentityFile: nil,
            proxyJump: proxyJump,
            useTailscaleSSH: false,
            groupPath: groupPath,
            skipRuleOverrideMode: .customOnly,
            disabledSkipPresetKeys: ["ds_store"],
            customSkipRules: [
                TransferSkipRule(
                    name: "Server Custom Skip",
                    isEnabled: true,
                    target: .any,
                    matchField: .name,
                    matchMode: .glob,
                    patterns: ["*.log", ".env"]
                )
            ]
        )
    }

    private func indexOfServer(named name: String, in controller: ConnectServerWindowController) -> Int? {
        controller.savedPopUpItemsForTesting.firstIndex { $0.contains(name) }
    }

    // MARK: - 1. Destructive Delete Confirmation

    @Test("Deleting a saved bookmark requires destructive confirmation and cancelling keeps it intact")
    func deleteSavedConfirmationCancelLeavesServerIntact() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let prevConfirmHandler = WindowSheetCoordinator.confirmHandlerForTesting
        let server = makeSampleServer(name: "Production Vault")
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirmHandler
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            KeychainHelper.deletePassword(account: server.id.uuidString)
        }

        AppState.shared.updateSettings { $0.savedServers = [server] }

        var capturedTitle: String?
        var capturedMessage: String?
        var capturedStyle: NSAlert.Style?
        var capturedDestructive: Bool?
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, style, isDestructive in
            capturedTitle = title
            capturedMessage = message
            capturedStyle = style
            capturedDestructive = isDestructive
            return false
        }

        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        let idx = try #require(indexOfServer(named: server.name, in: ctrl))
        ctrl.selectSavedIndexForTesting(idx)
        #expect(ctrl.isDeleteServerEnabledForTesting)

        await ctrl.triggerDeleteSavedForTesting()

        #expect(capturedStyle == .warning)
        #expect(capturedDestructive == true)
        #expect(capturedTitle?.contains(server.name) == true)
        #expect(capturedMessage?.contains(server.name) == true)
        #expect(capturedMessage?.localizedCaseInsensitiveContains("Keychain") == true)
        #expect(AppState.shared.settings.savedServers.contains(where: { $0.id == server.id }))
        #expect(ctrl.currentHostInputForTesting == server.host)
    }

    @Test("Confirming delete removes the bookmark, announces deletion, restores focus, and resets form controls")
    func deleteSavedConfirmationConfirmDeletesAndResetsForm() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let prevConfirmHandler = WindowSheetCoordinator.confirmHandlerForTesting
        let prevFullKeyboardAccess = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        let server = makeSampleServer(name: "Ephemeral Cluster")
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFullKeyboardAccess
            WindowSheetCoordinator.confirmHandlerForTesting = prevConfirmHandler
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            KeychainHelper.deletePassword(account: server.id.uuidString)
        }

        AppState.shared.updateSettings { $0.savedServers = [server] }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        let harness = makeAnnouncementHarness()
        let ctrl = ConnectServerWindowController()
        ctrl.announcementService = harness.service
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }
        let win = try #require(ctrl.window)

        let idx = try #require(indexOfServer(named: server.name, in: ctrl))
        ctrl.selectSavedIndexForTesting(idx)
        ctrl.setPasswordInputForTesting("top-secret-pw")
        ctrl.showStatusForTesting("Prior failure", isError: true)

        let focusedDelete = win.makeFirstResponder(ctrl.deleteServerBtnForTesting)
        #expect(focusedDelete)
        #expect(win.firstResponder === ctrl.deleteServerBtnForTesting)

        await ctrl.triggerDeleteSavedForTesting()
        harness.scheduler.advance(by: 0.3)

        #expect(!AppState.shared.settings.savedServers.contains(where: { $0.id == server.id }))
        #expect(ctrl.selectedSavedIndexForTesting == 0)
        #expect(!ctrl.isDeleteServerEnabledForTesting)
        #expect(ctrl.currentNameInputForTesting.isEmpty)
        #expect(ctrl.currentGroupInputForTesting.isEmpty)
        #expect(ctrl.currentProtocolForTesting == .webdav)
        #expect(ctrl.currentHostInputForTesting.isEmpty)
        #expect(ctrl.currentPortInputForTesting == "\(ServerProtocolKind.webdav.defaultPort)")
        #expect(ctrl.currentUsernameInputForTesting.isEmpty)
        #expect(ctrl.currentPasswordInputForTesting.isEmpty)
        #expect(ctrl.currentPathInputForTesting == "/")
        #expect(ctrl.currentProxyJumpInputForTesting.isEmpty)
        #expect(ctrl.currentSSHKeyPathForTesting == nil)
        #expect(ctrl.currentSSHKeySelectedIndexForTesting == 0)
        #expect(ctrl.tlsCheck.isChecked == true)
        #expect(ctrl.allowInsecureTLSCheck.isChecked == false)
        #expect(ctrl.tsSSHCheck.isChecked == false)
        #expect(ctrl.currentSkipModeForTesting == .inherit)
        #expect(ctrl.currentSkipCustomInputForTesting.isEmpty)
        #expect(ctrl.lastValidationError == nil)
        #expect(ctrl.statusLabel.isHidden == false)
        #expect(ctrl.statusTextForTesting.contains(server.name))
        #expect(ctrl.statusTextForTesting.contains("Deleted"))
        #expect(ctrl.viewTranscriptBtn.isHidden == true)

        let announced = try #require(harness.poster.posted.last)
        #expect(announced.message == ctrl.statusTextForTesting)
        #expect(announced.priority == .medium)
        #expect(win.firstResponder === ctrl.savedPopUpForTesting)
    }

    // MARK: - 2. Full New Server Form Reset

    @Test("Selecting New Server after viewing a saved bookmark clears every form field and status")
    func selectingNewServerResetsAllFields() throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let server = makeSampleServer(name: "SSH Bastion", kind: .ssh, host: "ssh.example.com", port: 2200)
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            KeychainHelper.deletePassword(account: server.id.uuidString)
        }

        AppState.shared.updateSettings { $0.savedServers = [server] }

        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        let idx = try #require(indexOfServer(named: server.name, in: ctrl))
        ctrl.selectSavedIndexForTesting(idx)
        ctrl.setPasswordInputForTesting("secret-password")
        ctrl.setSSHKeyPathForTesting("/tmp/nonexistent_id_ed25519")
        ctrl.allowInsecureTLSCheck.isChecked = true
        ctrl.tsSSHCheck.isChecked = true
        ctrl.setSkipRulesForTesting(mode: .customOnly, custom: "*.tmp, .git")
        ctrl.showStatusForTesting("Authentication failed", isError: true)

        #expect(ctrl.currentHostInputForTesting == "ssh.example.com")
        #expect(ctrl.currentPasswordInputForTesting == "secret-password")
        #expect(!ctrl.viewTranscriptBtn.isHidden)

        ctrl.selectSavedIndexForTesting(0)

        #expect(ctrl.selectedSavedIndexForTesting == 0)
        #expect(!ctrl.isDeleteServerEnabledForTesting)
        #expect(ctrl.currentNameInputForTesting.isEmpty)
        #expect(ctrl.currentGroupInputForTesting.isEmpty)
        #expect(ctrl.currentProtocolForTesting == .webdav)
        #expect(ctrl.currentHostInputForTesting.isEmpty)
        #expect(ctrl.currentPortInputForTesting == "443")
        #expect(ctrl.currentUsernameInputForTesting.isEmpty)
        #expect(ctrl.currentPasswordInputForTesting.isEmpty)
        #expect(ctrl.currentPathInputForTesting == "/")
        #expect(ctrl.currentProxyJumpInputForTesting.isEmpty)
        #expect(ctrl.currentSSHKeyPathForTesting == nil)
        #expect(ctrl.currentSSHKeySelectedIndexForTesting == 0)
        #expect(ctrl.tlsCheck.isChecked == true)
        #expect(ctrl.allowInsecureTLSCheck.isChecked == false)
        #expect(ctrl.tsSSHCheck.isChecked == false)
        #expect(ctrl.currentSkipModeForTesting == .inherit)
        #expect(ctrl.currentSkipCustomInputForTesting.isEmpty)
        #expect(ctrl.lastValidationError == nil)
        #expect(ctrl.statusLabel.stringValue.isEmpty)
        #expect(ctrl.statusLabel.isHidden == true)
        #expect(ctrl.viewTranscriptBtn.isHidden == true)
    }

    // MARK: - 3. Tracked Async Task Cancellation

    @Test("Switching bookmarks cancels an in-flight connection test and discards stale results and host-key prompts")
    func switchingBookmarkCancelsActiveConnectionTest() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let serverA = makeSampleServer(name: "Server A", host: "a.example.com")
        let serverB = makeSampleServer(name: "Server B", host: "b.example.com")
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            KeychainHelper.deletePassword(account: serverA.id.uuidString)
            KeychainHelper.deletePassword(account: serverB.id.uuidString)
        }

        AppState.shared.updateSettings { $0.savedServers = [serverA, serverB] }

        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        let gate = ConnectionTestGate()
        var recoveryInvocationCount = 0
        ctrl.connectionTesterForTesting = { _, _, _, _ in
            await gate.awaitResult()
        }
        ctrl.hostKeyRecoveryRunnerForTesting = { _, _, _ in
            recoveryInvocationCount += 1
            return .cancelled
        }

        let idxA = try #require(indexOfServer(named: "Server A", in: ctrl))
        let idxB = try #require(indexOfServer(named: "Server B", in: ctrl))
        ctrl.selectSavedIndexForTesting(idxA)

        ctrl.triggerTestConnectionForTesting()
        await gate.waitUntilStarted()

        #expect(ctrl.isTestingConnectionForTesting == true)
        #expect(ctrl.hasActiveTestTaskForTesting == true)
        #expect(ctrl.testConnectionBtn.isEnabled == false)
        #expect(ctrl.connectBtn.isEnabled == false)

        ctrl.selectSavedIndexForTesting(idxB)

        #expect(ctrl.isTestingConnectionForTesting == false)
        #expect(ctrl.hasActiveTestTaskForTesting == false)
        #expect(ctrl.testConnectionBtn.isEnabled == true)
        #expect(ctrl.connectBtn.isEnabled == true)

        let staleMismatch = SSHHostKeyMismatchInfo(host: "a.example.com", port: 2222, rawErrorSummary: "Host key changed")
        await gate.finish(with: .failure(FileOpError(message: "Stale host key mismatch", sshHostKeyMismatch: staleMismatch)))
        await Task.yield()

        #expect(recoveryInvocationCount == 0)
        #expect(ctrl.lastValidationError == nil)
        #expect(!ctrl.statusLabel.stringValue.contains("Stale host key mismatch"))
    }

    @Test("prefill(from:) and window close cancel an in-flight connection test and discard late completions")
    func prefillAndWindowCloseCancelActiveTest() async throws {
        _ = NSApplication.shared

        // 1. prefill(from: ParsedRemoteURI)
        let ctrl1 = ConnectServerWindowController()
        defer {
            ctrl1.close()
            ctrl1.window?.orderOut(nil)
        }
        let gate1 = ConnectionTestGate()
        ctrl1.connectionTesterForTesting = { _, _, _, _ in
            await gate1.awaitResult()
        }
        ctrl1.setHostInputForTesting("slow.example.com")
        ctrl1.triggerTestConnectionForTesting()
        await gate1.waitUntilStarted()
        #expect(ctrl1.isTestingConnectionForTesting == true)

        let parsed = try RemoteURIParser.parse("sftp://alice@fresh.example.com:2222/srv").get()
        ctrl1.prefill(from: parsed, saveToSavedServers: false, statusMessage: "Prefilled from URI")
        #expect(ctrl1.isTestingConnectionForTesting == false)
        #expect(ctrl1.hasActiveTestTaskForTesting == false)

        await gate1.finish(with: .failure(FileOpError(message: "Late timeout error")))
        await Task.yield()
        #expect(ctrl1.statusLabel.stringValue == "Prefilled from URI")
        #expect(ctrl1.lastValidationError == nil)

        // 2. prefill(from: TailscaleNode)
        let ctrl2 = ConnectServerWindowController()
        defer {
            ctrl2.close()
            ctrl2.window?.orderOut(nil)
        }
        let gate2 = ConnectionTestGate()
        ctrl2.connectionTesterForTesting = { _, _, _, _ in
            await gate2.awaitResult()
        }
        ctrl2.setHostInputForTesting("slow2.example.com")
        ctrl2.triggerTestConnectionForTesting()
        await gate2.waitUntilStarted()

        let tsNode = TailscaleNode(
            id: "node-1",
            hostName: "studio-box",
            dnsName: "studio-box.tail000000.ts.net",
            ipv4: "100.64.0.10",
            ipv6: nil,
            os: "linux",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil
        )
        ctrl2.prefill(from: tsNode)
        #expect(ctrl2.isTestingConnectionForTesting == false)
        #expect(ctrl2.hasActiveTestTaskForTesting == false)

        await gate2.finish(with: .failure(FileOpError(message: "Late tailscale test error")))
        await Task.yield()
        #expect(ctrl2.lastValidationError == nil)

        // 3. cancelOperation(_:) / windowWillClose(_:)
        let ctrl3 = ConnectServerWindowController()
        defer {
            ctrl3.close()
            ctrl3.window?.orderOut(nil)
        }
        let gate3 = ConnectionTestGate()
        ctrl3.connectionTesterForTesting = { _, _, _, _ in
            await gate3.awaitResult()
        }
        ctrl3.setHostInputForTesting("closing.example.com")
        ctrl3.triggerTestConnectionForTesting()
        await gate3.waitUntilStarted()

        ctrl3.cancelOperation(nil)
        #expect(ctrl3.isTestingConnectionForTesting == false)
        #expect(ctrl3.hasActiveTestTaskForTesting == false)

        await gate3.finish(with: .failure(FileOpError(message: "Late close error")))
        await Task.yield()
        #expect(ctrl3.lastValidationError == nil)
    }

    // MARK: - 4. Standalone Save Action

    @Test("Standalone Save button persists a valid bookmark, keeps it selected, and keeps the window open")
    func standaloneSavePersistsBookmarkWithoutClosing() throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        var savedID: UUID?
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            if let savedID {
                KeychainHelper.deletePassword(account: savedID.uuidString)
            }
        }

        AppState.shared.updateSettings { $0.savedServers = [] }

        let ctrl = ConnectServerWindowController()
        ctrl.showWindow(nil)
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        var didConnect = false
        ctrl.onConnect = { _, _ in didConnect = true }

        // Invalid input reports validation error
        ctrl.setHostInputForTesting("")
        ctrl.triggerSaveServerForTesting()
        #expect(ctrl.lastValidationError != nil)
        #expect(AppState.shared.settings.savedServers.isEmpty)

        // Valid input persists and keeps bookmark selected without closing
        ctrl.setNameInputForTesting("Docs WebDAV")
        ctrl.setHostInputForTesting("dav.example.com")
        ctrl.setPortInputForTesting("8443")
        ctrl.setUsernameInputForTesting("alice")
        ctrl.setPasswordInputForTesting("pw-save-test")
        ctrl.triggerSaveServerForTesting()

        let saved = try #require(AppState.shared.settings.savedServers.first(where: { $0.name == "Docs WebDAV" }))
        savedID = saved.id
        #expect(saved.host == "dav.example.com")
        #expect(saved.port == 8443)
        #expect(ctrl.selectedSavedIndexForTesting > 0)
        #expect(ctrl.isDeleteServerEnabledForTesting == true)
        #expect(ctrl.lastValidationError == nil)
        #expect(ctrl.statusLabel.isHidden == false)
        #expect(ctrl.statusLabel.stringValue.contains("Docs WebDAV"))
        #expect(ctrl.viewTranscriptBtn.isHidden == true)
        #expect(!didConnect)
        #expect(ctrl.window?.isVisible == true)
    }

    // MARK: - 5. Verified Connect Flow

    @Test("Connect failure keeps the window open, shows inline error with transcript button, and does not save")
    func connectFailureRetainsWindowAndDoesNotSave() async {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }

        AppState.shared.updateSettings { $0.savedServers = [] }

        let ctrl = ConnectServerWindowController()
        ctrl.showWindow(nil)
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        let gate = ConnectionTestGate()
        ctrl.connectionTesterForTesting = { _, _, _, _ in
            await gate.awaitResult()
        }

        var didConnect = false
        ctrl.onConnect = { _, _ in didConnect = true }

        ctrl.setNameInputForTesting("Broken Server")
        ctrl.setHostInputForTesting("unreachable.example.com")
        ctrl.setSaveToSavedServersForTesting(true)
        ctrl.triggerConnectForTesting()

        await gate.waitUntilStarted()
        #expect(ctrl.isTestingConnectionForTesting == true)
        #expect(ctrl.connectBtn.isEnabled == false)
        #expect(ctrl.testConnectionBtn.isEnabled == false)

        await gate.finish(with: .failure(FileOpError(message: "Connection refused")))
        await ctrl.waitForActiveTestTaskForTesting()

        #expect(ctrl.isTestingConnectionForTesting == false)
        #expect(ctrl.connectBtn.isEnabled == true)
        #expect(ctrl.testConnectionBtn.isEnabled == true)
        #expect(!didConnect)
        #expect(AppState.shared.settings.savedServers.isEmpty)
        #expect(ctrl.window?.isVisible == true)
        #expect(ctrl.lastValidationError?.contains("Connection refused") == true)
        #expect(ctrl.statusLabel.isHidden == false)
        #expect(ctrl.viewTranscriptBtn.isHidden == false)
    }

    @Test("Connect success persists the bookmark, invokes onConnect, and closes the window")
    func connectSuccessSavesInvokesCallbackAndClosesWindow() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        var connectedConfig: ServerConnectionConfig?
        var connectedPassword: String?
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            if let id = connectedConfig?.id {
                KeychainHelper.deletePassword(account: id.uuidString)
            }
        }

        AppState.shared.updateSettings { $0.savedServers = [] }

        let ctrl = ConnectServerWindowController()
        ctrl.showWindow(nil)
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        ctrl.connectionTesterForTesting = { _, _, _, _ in
            .success("Connected OK")
        }
        ctrl.onConnect = { cfg, pwd in
            connectedConfig = cfg
            connectedPassword = pwd
        }

        ctrl.setNameInputForTesting("Verified WebDAV")
        ctrl.setHostInputForTesting("verified.example.com")
        ctrl.setPortInputForTesting("443")
        ctrl.setUsernameInputForTesting("bob")
        ctrl.setPasswordInputForTesting("verified-pw")
        ctrl.setSaveToSavedServersForTesting(true)

        ctrl.triggerConnectForTesting()
        await ctrl.waitForActiveTestTaskForTesting()

        let cfg = try #require(connectedConfig)
        #expect(cfg.name == "Verified WebDAV")
        #expect(cfg.host == "verified.example.com")
        #expect(connectedPassword == "verified-pw")
        #expect(AppState.shared.settings.savedServers.contains(where: { $0.id == cfg.id }))
        #expect(ctrl.window?.isVisible == false)
    }

    // MARK: - 5. Per-Server FTP Transport, TLS, ASCII, and Charset Controls

    @Test("FTP controls appear only when FTP is selected and ASCII extensions appear only when Auto is active")
    func ftpControlsVisibilityByProtocolAndTransferType() {
        _ = NSApplication.shared
        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        // Default protocol is WebDAV: all FTP controls hidden
        #expect(ctrl.currentProtocolForTesting == .webdav)
        #expect(ctrl.isFTPTLSModeVisibleForTesting == false)
        #expect(ctrl.isFTPDataModeVisibleForTesting == false)
        #expect(ctrl.isFTPTransferTypeVisibleForTesting == false)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == false)
        #expect(ctrl.isFTPCharsetVisibleForTesting == false)

        // Switching to SFTP keeps FTP controls hidden
        ctrl.selectProtocol(.sftp)
        #expect(ctrl.isFTPTLSModeVisibleForTesting == false)
        #expect(ctrl.isFTPDataModeVisibleForTesting == false)
        #expect(ctrl.isFTPTransferTypeVisibleForTesting == false)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == false)
        #expect(ctrl.isFTPCharsetVisibleForTesting == false)

        // Switching to FTP shows TLS, Data Mode, Transfer Type, and Charset (ASCII Extensions hidden in Binary mode)
        ctrl.selectProtocol(.ftp)
        #expect(ctrl.isFTPTLSModeVisibleForTesting == true)
        #expect(ctrl.isFTPDataModeVisibleForTesting == true)
        #expect(ctrl.isFTPTransferTypeVisibleForTesting == true)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == false)
        #expect(ctrl.isFTPCharsetVisibleForTesting == true)
        #expect(ctrl.tlsCheck.isHidden == true)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == true)

        // Switching TLS mode to Explicit FTPS reveals allowInsecureTLSCheck
        ctrl.setFTPTLSModeForTesting(.explicit)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == false)

        // Switching Transfer Type to Auto reveals ASCII extensions field
        ctrl.setFTPTransferTypeForTesting(.auto)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == true)

        // Switching Transfer Type back to ASCII hides extensions field
        ctrl.setFTPTransferTypeForTesting(.ascii)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == false)

        // Switching to S3 hides all FTP controls again
        ctrl.selectProtocol(.s3)
        #expect(ctrl.isFTPTLSModeVisibleForTesting == false)
        #expect(ctrl.isFTPDataModeVisibleForTesting == false)
        #expect(ctrl.isFTPTransferTypeVisibleForTesting == false)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == false)
        #expect(ctrl.isFTPCharsetVisibleForTesting == false)
    }

    @Test("FTP controls persist into ServerConnectionConfig, reload from saved bookmarks, and reset cleanly")
    func ftpControlsPersistReloadAndReset() throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        var connectedConfig: ServerConnectionConfig?
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            if let id = connectedConfig?.id {
                KeychainHelper.deletePassword(account: id.uuidString)
            }
        }

        AppState.shared.updateSettings { $0.savedServers = [] }

        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }
        ctrl.onConnect = { cfg, _ in
            connectedConfig = cfg
        }

        ctrl.selectProtocol(.ftp)
        ctrl.setNameInputForTesting("Legacy Tokyo FTP")
        ctrl.setHostInputForTesting("ftp.tokyo.example.com")
        ctrl.setPortInputForTesting("990")
        ctrl.setUsernameInputForTesting("ops")
        ctrl.setFTPTLSModeForTesting(.explicit)
        ctrl.allowInsecureTLSCheck.isChecked = true
        ctrl.setFTPDataModeForTesting(.passiveIPv4)
        ctrl.setFTPTransferTypeForTesting(.auto)
        ctrl.setFTPASCIIExtensionsInputForTesting(".txt, .sh, SQL")
        ctrl.setFTPCharacterEncodingForTesting(.gb18030)
        ctrl.setSaveToSavedServersForTesting(true)

        ctrl.triggerConnectForTesting()

        let cfg = try #require(connectedConfig)
        #expect(cfg.kind == .ftp)
        #expect(cfg.port == 990)
        #expect(cfg.useTLS == true)
        #expect(cfg.allowInsecureTLS == true)
        #expect(cfg.ftpTLSMode == .explicit)
        #expect(cfg.ftpDataMode == .passiveIPv4)
        #expect(cfg.ftpTransferType == .auto)
        #expect(cfg.ftpASCIIExtensions == ["txt", "sh", "sql"])
        #expect(cfg.ftpCharacterEncoding == .gb18030)

        // Resetting form restores defaults
        ctrl.resetFormFields()
        #expect(ctrl.currentFTPTLSModeForTesting == .plain)
        #expect(ctrl.currentFTPDataModeForTesting == .passive)
        #expect(ctrl.currentFTPTransferTypeForTesting == .binary)
        #expect(ctrl.currentFTPCharacterEncodingForTesting == .utf8)

        // Reloading saved FTP bookmark restores all FTP fields
        ctrl.reloadSaved()
        let savedIdx = try #require(indexOfServer(named: "Legacy Tokyo FTP", in: ctrl))
        ctrl.selectSavedIndexForTesting(savedIdx)
        #expect(ctrl.currentProtocolForTesting == .ftp)
        #expect(ctrl.currentFTPTLSModeForTesting == .explicit)
        #expect(ctrl.currentFTPDataModeForTesting == .passiveIPv4)
        #expect(ctrl.currentFTPTransferTypeForTesting == .auto)
        #expect(ctrl.isFTPASCIIExtensionsVisibleForTesting == true)
        #expect(ctrl.currentFTPASCIIExtensionsInputForTesting == "txt, sh, sql")
        #expect(ctrl.currentFTPCharacterEncodingForTesting == .gb18030)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == false)
        #expect(ctrl.allowInsecureTLSCheck.isChecked == true)
    }

    // MARK: - 6. S3 STS Session Tokens, Presets, Validation, TLS, and Labels

    @Test("S3 Test Connection and unsaved Connect thread entered STS token without writing to Keychain")
    func s3TestAndUnsavedConnectPassSessionTokenWithoutKeychainWrite() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let tokenRecorder = SessionTokenRecorder()
        var connectedConfig: ServerConnectionConfig?
        var connectedPassword: String?
        var connectedToken: String?
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            if let cfg = connectedConfig {
                S3Client.deleteCredentials(for: cfg)
            }
        }

        AppState.shared.updateSettings { $0.savedServers = [] }

        let ctrl = ConnectServerWindowController()
        ctrl.showWindow(nil)
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        ctrl.connectionTesterWithSessionTokenForTesting = { _, _, token, _, _ in
            await tokenRecorder.record(token)
            return .success("Connected to S3")
        }
        ctrl.onConnectWithSessionToken = { cfg, pwd, token in
            connectedConfig = cfg
            connectedPassword = pwd
            connectedToken = token
        }

        ctrl.selectProtocol(.s3)
        ctrl.setNameInputForTesting("Temp STS S3")
        ctrl.setHostInputForTesting("s3.us-east-1.amazonaws.com")
        ctrl.setUsernameInputForTesting("ASIAEXAMPLE")
        ctrl.setPasswordInputForTesting("temp-secret-key")
        ctrl.setS3SessionTokenInputForTesting("FwoG-temp-sts-token")
        ctrl.setSaveToSavedServersForTesting(false)

        ctrl.triggerTestConnectionForTesting()
        await ctrl.waitForActiveTestTaskForTesting()
        #expect(await tokenRecorder.snapshot() == ["FwoG-temp-sts-token"])

        ctrl.triggerConnectForTesting()
        await ctrl.waitForActiveTestTaskForTesting()

        let cfg = try #require(connectedConfig)
        #expect(await tokenRecorder.snapshot() == ["FwoG-temp-sts-token", "FwoG-temp-sts-token"])
        #expect(connectedPassword == "temp-secret-key")
        #expect(connectedToken == "FwoG-temp-sts-token")
        #expect(AppState.shared.settings.savedServers.isEmpty)
        #expect(S3Client.loadSessionToken(for: cfg) == nil)
        #expect(KeychainHelper.loadPassword(account: cfg.id.uuidString) == nil)
    }

    @Test("Editing a saved S3 server tests with the updated STS token and restores the matching provider preset")
    func s3SavedBookmarkRestoresPresetAndTestsEditedSessionToken() async throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        let savedS3 = ServerConnectionConfig(
            name: "Prod R2",
            kind: .s3,
            host: "acct999.r2.cloudflarestorage.com",
            port: 443,
            username: "r2-access-key",
            basePath: "/",
            useTLS: true,
            allowInsecureTLS: false,
            s3Region: "auto",
            s3UsePathStyle: true
        )
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
            S3Client.deleteCredentials(for: savedS3)
        }

        _ = KeychainHelper.savePassword("r2-secret-key", account: savedS3.id.uuidString)
        _ = S3Client.saveSessionToken("expired-keychain-token", for: savedS3)
        AppState.shared.updateSettings { $0.savedServers = [savedS3] }

        let ctrl = ConnectServerWindowController()
        ctrl.showWindow(nil)
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        let idx = try #require(indexOfServer(named: "Prod R2", in: ctrl))
        ctrl.selectSavedIndexForTesting(idx)
        #expect(ctrl.currentS3PresetForTesting == .cloudflareR2)
        #expect(ctrl.currentS3SessionTokenInputForTesting == "expired-keychain-token")

        let tokenRecorder = SessionTokenRecorder()
        ctrl.connectionTesterWithSessionTokenForTesting = { _, _, token, _, _ in
            await tokenRecorder.record(token)
            return .success("Connected to S3")
        }

        ctrl.setS3SessionTokenInputForTesting("rotated-sts-token")
        ctrl.triggerTestConnectionForTesting()
        await ctrl.waitForActiveTestTaskForTesting()

        #expect(await tokenRecorder.snapshot() == ["rotated-sts-token"])
        // Test Connection must not overwrite Keychain before explicit Save/Connect
        #expect(S3Client.loadSessionToken(for: savedS3) == "expired-keychain-token")
    }

    @Test("Cloudflare R2 preset uses a host placeholder and S3 validation rejects placeholder hosts and blank keys")
    func s3CloudflareR2PlaceholderAndFormValidation() {
        _ = NSApplication.shared
        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        ctrl.selectProtocol(.s3)
        ctrl.setS3PresetForTesting(.cloudflareR2)
        #expect(ctrl.hostTextFieldForTesting.stringValue.isEmpty)
        #expect(ctrl.hostPlaceholderForTesting == "<account-id>.r2.cloudflarestorage.com")

        // Literal placeholder host fails immediately before network calls
        ctrl.setHostInputForTesting("<account-id>.r2.cloudflarestorage.com")
        ctrl.setUsernameInputForTesting("ak")
        ctrl.setPasswordInputForTesting("sk")
        ctrl.triggerTestConnectionForTesting()
        #expect(
            ctrl.lastValidationError
                == GotooL10n.text(
                    "connectServer.error.placeholderHost",
                    defaultValue: "Replace the placeholder in Host with your actual endpoint hostname."
                )
        )

        // Missing Access Key ID fails with specific localized error
        ctrl.setHostInputForTesting("acct123.r2.cloudflarestorage.com")
        ctrl.setUsernameInputForTesting("")
        ctrl.setPasswordInputForTesting("sk")
        ctrl.triggerTestConnectionForTesting()
        #expect(
            ctrl.lastValidationError
                == GotooL10n.text(
                    "connectServer.error.s3MissingAccessKey",
                    defaultValue: "Please enter an S3 Access Key ID."
                )
        )

        // Missing Secret Access Key fails with specific localized error
        ctrl.setUsernameInputForTesting("ak")
        ctrl.setPasswordInputForTesting("")
        ctrl.triggerTestConnectionForTesting()
        #expect(
            ctrl.lastValidationError
                == GotooL10n.text(
                    "connectServer.error.s3MissingSecretKey",
                    defaultValue: "Please enter an S3 Secret Access Key."
                )
        )
    }

    @Test("S3 enables Allow Self-Signed Certificate when TLS is checked and updates localized labels and accessibility links")
    func s3InsecureTLSAndLocalizedLabels() throws {
        _ = NSApplication.shared
        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        // Default WebDAV labels & placeholders
        #expect(ctrl.userLabelTextForTesting == GotooL10n.text("connectServer.usernameLabel", defaultValue: "Username"))
        #expect(ctrl.passLabelTextForTesting == GotooL10n.text("connectServer.passwordLabel", defaultValue: "Password"))
        #expect(ctrl.pathLabelTextForTesting == GotooL10n.text("connectServer.basePathLabel", defaultValue: "Base Path"))

        // Switching to S3 updates labels, placeholders, accessibility labels, and shows allowInsecureTLSCheck
        ctrl.selectProtocol(.s3)
        #expect(ctrl.tlsCheck.isHidden == false)
        #expect(ctrl.tlsCheck.isChecked == true)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == false)
        #expect(ctrl.userLabelTextForTesting == GotooL10n.text("connectServer.s3AccessKeyLabel", defaultValue: "Access Key ID"))
        #expect(ctrl.passLabelTextForTesting == GotooL10n.text("connectServer.s3SecretKeyLabel", defaultValue: "Secret Access Key"))
        #expect(ctrl.pathLabelTextForTesting == GotooL10n.text("connectServer.s3PrefixLabel", defaultValue: "Key Prefix"))
        #expect(
            ctrl.userFieldForTesting.accessibilityLabel()
                == GotooL10n.text("connectServer.s3AccessKeyLabel", defaultValue: "Access Key ID")
        )
        #expect(
            ctrl.passFieldForTesting.accessibilityLabel()
                == GotooL10n.text("connectServer.s3SecretKeyLabel", defaultValue: "Secret Access Key")
        )

        var connectedConfig: ServerConnectionConfig?
        ctrl.onConnect = { cfg, _ in connectedConfig = cfg }
        ctrl.setHostInputForTesting("minio.local")
        ctrl.setPortInputForTesting("9000")
        ctrl.setUsernameInputForTesting("minioadmin")
        ctrl.setPasswordInputForTesting("miniosecret")
        ctrl.allowInsecureTLSCheck.isChecked = true
        ctrl.setSaveToSavedServersForTesting(false)
        ctrl.triggerConnectForTesting()

        let cfg = try #require(connectedConfig)
        #expect(cfg.kind == .s3)
        #expect(cfg.useTLS == true)
        #expect(cfg.allowInsecureTLS == true)

        // Switching away from S3 restores localized generic labels and accessibility links
        ctrl.selectProtocol(.sftp)
        #expect(ctrl.userLabelTextForTesting == GotooL10n.text("connectServer.usernameLabel", defaultValue: "Username"))
        #expect(ctrl.passLabelTextForTesting == GotooL10n.text("connectServer.passwordLabel", defaultValue: "Password"))
        #expect(ctrl.pathLabelTextForTesting == GotooL10n.text("connectServer.basePathLabel", defaultValue: "Base Path"))
        #expect(
            ctrl.userPlaceholderForTesting
                == GotooL10n.text("connectServer.usernamePlaceholder", defaultValue: "e.g. root or ubuntu")
        )
        #expect(
            ctrl.userFieldForTesting.accessibilityLabel()
                == GotooL10n.text("connectServer.usernameLabel", defaultValue: "Username")
        )
    }

    @Test("MainWindowController stores and evicts transient S3 session tokens in memory without touching Keychain")
    func mainWindowControllerTransientS3SessionTokenLifecycle() {
        _ = NSApplication.shared
        let mwc = MainWindowController()
        let s3Cfg = ServerConnectionConfig(
            name: "Ephemeral S3",
            kind: .s3,
            host: "s3.us-east-1.amazonaws.com",
            port: 443,
            username: "ASIAEPHEMERAL",
            basePath: "/",
            useTLS: true,
            s3Region: "us-east-1"
        )
        defer {
            mwc.clearAllTransientRemoteSessions()
            S3Client.deleteCredentials(for: s3Cfg)
        }

        mwc.registerTransientRemoteServer(s3Cfg, password: "ephemeral-secret", s3SessionToken: "FwoG-ephemeral-token")
        #expect(mwc.transientRemotePasswordForTesting(serverID: s3Cfg.id) == "ephemeral-secret")
        #expect(mwc.transientRemoteS3SessionTokenForTesting(serverID: s3Cfg.id) == "FwoG-ephemeral-token")
        #expect(mwc.resolveServerS3SessionToken(for: s3Cfg.id) == "FwoG-ephemeral-token")
        #expect(S3Client.loadSessionToken(for: s3Cfg) == nil)

        mwc.pruneUnusedTransientRemoteCredentials()
        #expect(mwc.transientRemoteS3SessionTokenForTesting(serverID: s3Cfg.id) == nil)
        #expect(mwc.resolveServerS3SessionToken(for: s3Cfg.id) == nil)

        mwc.registerTransientRemoteServer(s3Cfg, password: "ephemeral-secret", s3SessionToken: "FwoG-second-token")
        mwc.clearTransientRemoteSession(for: s3Cfg.id)
        #expect(mwc.transientRemoteS3SessionTokenForTesting(serverID: s3Cfg.id) == nil)
    }
}
