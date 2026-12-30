import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Unified Remote URI Parser & Ephemeral Session Tests", .serialized)
struct RemoteURIParserTests {

    // MARK: - 1. RemoteURIParser Protocol, Default Port, and TLS Inference

    @Test("RemoteURIParser parses all supported schemes with accurate default ports and TLS inference")
    func parsesAllSupportedSchemes() throws {
        let cases: [(uri: String, kind: ServerProtocolKind, port: Int, useTLS: Bool, path: String)] = [
            ("sftp://prod.example.com/var/www", .sftp, 22, true, "/var/www"),
            ("ssh://bastion.example.com", .ssh, 22, true, ""),
            ("ftp://files.example.com/pub", .ftp, 21, false, "/pub"),
            ("ftps://secure.example.com/pub", .ftp, 990, true, "/pub"),
            ("smb://nas.local/Media", .smb, 445, false, "/Media"),
            ("webdav://dav.example.com/docs", .webdav, 80, false, "/docs"),
            ("webdavs://dav.example.com/docs", .webdav, 443, true, "/docs"),
            ("http://dav.example.com/public", .webdav, 80, false, "/public"),
            ("https://dav.example.com/private", .webdav, 443, true, "/private"),
        ]

        for testCase in cases {
            let parsed = try RemoteURIParser.parse(testCase.uri).get()
            #expect(parsed.kind == testCase.kind)
            #expect(parsed.port == testCase.port)
            #expect(parsed.useTLS == testCase.useTLS)
            #expect(parsed.remotePath == testCase.path)
            #expect(!parsed.hasExplicitPort)
        }
    }

    @Test("RemoteURIParser supports IPv4, bracketed IPv6, custom ports, and percent-encoded paths and credentials")
    func parsesIPv6CustomPortsAndPercentEncoding() throws {
        let ipv6 = try RemoteURIParser.parse("sftp://deploy:s3cr%40t@[2001:db8::1]:2222/srv/my%20app/logs").get()
        #expect(ipv6.kind == .sftp)
        #expect(ipv6.host == "2001:db8::1")
        #expect(ipv6.formattedHost == "[2001:db8::1]")
        #expect(ipv6.port == 2222)
        #expect(ipv6.hasExplicitPort)
        #expect(ipv6.username == "deploy")
        #expect(ipv6.password == "s3cr@t")
        #expect(ipv6.remotePath == "/srv/my app/logs")
        #expect(ipv6.redactedDisplayURI == "sftp://deploy@[2001:db8::1]:2222/srv/my app/logs")
        #expect(!ipv6.redactedDisplayURI.contains("s3cr@t"))
        #expect(!ipv6.description.contains("s3cr@t"))

        let ipv4 = try RemoteURIParser.parse("webdavs://192.0.2.10:8443/team%20files").get()
        #expect(ipv4.kind == .webdav)
        #expect(ipv4.host == "192.0.2.10")
        #expect(ipv4.port == 8443)
        #expect(ipv4.useTLS)
        #expect(ipv4.remotePath == "/team files")

        let cfg = ipv6.makeTransientConfig()
        #expect(!cfg.displayURL.contains("s3cr@t"))
    }

    @Test("RemoteURIParser rejects missing schemes, unsupported schemes, missing hosts, and invalid ports")
    func rejectsInvalidRemoteURIs() {
        #expect(RemoteURIParser.parse("/Users/demo") == .failure(.missingScheme))
        #expect(RemoteURIParser.parse("gopher://example.com/1") == .failure(.unsupportedScheme("gopher")))
        #expect(RemoteURIParser.parse("file:///tmp/test") == .failure(.unsupportedScheme("file")))
        #expect(RemoteURIParser.parse("sftp:///var/www") == .failure(.missingHost))
        #expect(RemoteURIParser.parse("sftp://user@/var/www") == .failure(.missingHost))
        #expect(RemoteURIParser.parse("sftp://host:0/var/www") == .failure(.invalidPort("0")))
        #expect(RemoteURIParser.parse("sftp://host:70000/var/www") == .failure(.invalidPort("70000")))
        #expect(RemoteURIParser.parse("sftp://host:abc/var/www") == .failure(.invalidPort("abc")))
        #expect(RemoteURIParser.parse("sftp://[::1]:70000/var/www") == .failure(.invalidPort("70000")))
        #expect(RemoteURIParser.parse("sftp://::1/var/www") == .failure(.invalidURI))
        #expect(RemoteURIParser.parseIfRemoteURI("/usr/local/bin") == nil)
        #expect(RemoteURIParser.parseIfRemoteURI("gotoo-remote://id/?path=/") == nil)
    }

    // MARK: - 2. PathBarCommandRouter Remote URI Routing

    @Test("PathBarCommandRouter routes valid remote URIs, surfaces errors for invalid ones, and preserves gotoo-* schemes")
    func pathBarCommandRouterRemoteURIs() throws {
        let localDir = FileManager.default.temporaryDirectory

        let sftpRoute = PathBarCommandRouter.resolve(
            rawInput: "sftp://deploy@prod.example.com:2222/var/www",
            currentURL: localDir,
            isLocalLocation: true
        )
        let expectedSFTP = try RemoteURIParser.parse("sftp://deploy@prod.example.com:2222/var/www").get()
        #expect(sftpRoute == .connectRemoteURI(expectedSFTP))

        let smbRoute = PathBarCommandRouter.resolve(
            rawInput: "smb://nas.local/Media",
            currentURL: localDir,
            isLocalLocation: true
        )
        let expectedSMB = try RemoteURIParser.parse("smb://nas.local/Media").get()
        #expect(smbRoute == .connectRemoteURI(expectedSMB))

        let invalidRoute = PathBarCommandRouter.resolve(
            rawInput: "sftp://user:topsecret@prod.example.com:99999/var/www",
            currentURL: localDir,
            isLocalLocation: true
        )
        if case .error(let message) = invalidRoute {
            #expect(message.contains("99999"))
            #expect(!message.contains("topsecret"))
        } else {
            Issue.record("Expected .error route for invalid remote URI port")
        }

        let internalRemoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv/app")
        let internalRoute = PathBarCommandRouter.resolve(
            rawInput: internalRemoteURL.absoluteString,
            currentURL: localDir,
            isLocalLocation: true
        )
        #expect(internalRoute == .navigate(internalRemoteURL))
    }

    // MARK: - 3. GoToFolderPanel Remote URI Detection & Submission

    @Test("GoToFolderPanel shows a direct-connect candidate for remote URIs and invokes onConnectRemoteURI")
    @MainActor
    func goToFolderPanelRemoteURI() async throws {
        _ = NSApplication.shared
        let panel = GoToFolderPanel()
        panel.completionDebounceInterval = 0
        defer { panel.dismiss(restoreFocus: false) }

        var connectedURI: ParsedRemoteURI?
        var navigatedURL: URL?
        panel.onConnectRemoteURI = { parsed in
            connectedURI = parsed
        }
        panel.onNavigate = { url in
            navigatedURL = url
        }

        let input = "sftp://deploy:mysecret@prod.example.com:2222/var/www"
        panel.pathFieldForTesting.stringValue = input
        panel.updateCandidates(for: input, immediate: true)
        await panel.waitForPendingCompletionForTesting()

        #expect(panel.candidatesForTesting.count == 1)
        let candidate = try #require(panel.candidatesForTesting.first)
        #expect(!candidate.title.contains("mysecret"))
        #expect(candidate.title == "sftp://deploy@prod.example.com:2222/var/www")
        #expect(!panel.isStatusHintVisibleForTesting)

        await panel.submitForTesting(openInNewTab: false)
        #expect(navigatedURL == nil)
        #expect(connectedURI?.host == "prod.example.com")
        #expect(connectedURI?.port == 2222)
        #expect(connectedURI?.password == "mysecret")
        #expect(connectedURI?.remotePath == "/var/www")
    }

    @Test("GoToFolderPanel shows inline error for invalid remote URI without triggering local navigation")
    @MainActor
    func goToFolderPanelInvalidRemoteURI() async {
        _ = NSApplication.shared
        let panel = GoToFolderPanel()
        panel.completionDebounceInterval = 0
        defer { panel.dismiss(restoreFocus: false) }

        var connectedURI: ParsedRemoteURI?
        var navigatedURL: URL?
        panel.onConnectRemoteURI = { connectedURI = $0 }
        panel.onNavigate = { navigatedURL = $0 }

        let invalid = "ftps://files.example.com:70000/pub"
        panel.pathFieldForTesting.stringValue = invalid
        panel.updateCandidates(for: invalid, immediate: true)
        await panel.waitForPendingCompletionForTesting()

        #expect(panel.candidatesForTesting.isEmpty)
        #expect(panel.isStatusHintVisibleForTesting)

        await panel.submitForTesting(openInNewTab: false)
        #expect(connectedURI == nil)
        #expect(navigatedURL == nil)
        #expect(panel.isStatusHintVisibleForTesting)
    }

    // MARK: - 4. ConnectServerWindowController URI Auto-Fill & Ephemeral Toggle

    @Test("ConnectServerWindowController parses pasted remote URI and respects Save to Saved Servers checkbox")
    @MainActor
    func connectServerURIParsingAndSaveToggle() throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }

        let ctrl = ConnectServerWindowController()
        defer {
            ctrl.close()
            ctrl.window?.orderOut(nil)
        }

        ctrl.setHostInputForTesting("webdavs://alice:pw123@files.example.com:8443/docs")
        #expect(ctrl.currentProtocolForTesting == .webdav)
        #expect(ctrl.tlsCheck.isChecked == true)
        #expect(ctrl.currentHostInputForTesting == "files.example.com")
        #expect(ctrl.currentPortInputForTesting == "8443")
        #expect(ctrl.currentUsernameInputForTesting == "alice")
        #expect(ctrl.currentPasswordInputForTesting == "pw123")
        #expect(ctrl.currentPathInputForTesting == "/docs")

        var connectedConfig: ServerConnectionConfig?
        var connectedPassword: String?
        ctrl.onConnect = { cfg, pwd in
            connectedConfig = cfg
            connectedPassword = pwd
        }

        let countBefore = AppState.shared.settings.savedServers.count
        ctrl.setSaveToSavedServersForTesting(false)
        ctrl.triggerConnectForTesting()

        let ephemeralCfg = try #require(connectedConfig)
        #expect(ephemeralCfg.kind == .webdav)
        #expect(ephemeralCfg.host == "files.example.com")
        #expect(ephemeralCfg.port == 8443)
        #expect(ephemeralCfg.basePath == "/docs")
        #expect(connectedPassword == "pw123")
        #expect(AppState.shared.settings.savedServers.count == countBefore)
        #expect(!AppState.shared.settings.savedServers.contains(where: { $0.id == ephemeralCfg.id }))
    }

    // MARK: - 5. Saved Server Matching & In-Memory Transient Credentials

    @Test("ParsedRemoteURI matches saved servers by protocol, host, port, and username")
    func savedServerMatching() throws {
        let savedSFTP = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "prod.example.com",
            port: 2222,
            username: "deploy",
            basePath: "/srv"
        )
        let savedWebDAV = ServerConnectionConfig(
            name: "Docs WebDAV",
            kind: .webdav,
            host: "files.example.com",
            port: 443,
            username: "alice",
            basePath: "/",
            useTLS: true
        )

        let matchingSFTP = try RemoteURIParser.parse("sftp://deploy@PROD.EXAMPLE.COM:2222/var/www").get()
        #expect(matchingSFTP.matchingSavedServer(in: [savedSFTP, savedWebDAV])?.id == savedSFTP.id)

        let differentUser = try RemoteURIParser.parse("sftp://other@prod.example.com:2222/var/www").get()
        #expect(differentUser.matchingSavedServer(in: [savedSFTP, savedWebDAV]) == nil)

        let insecureWebDAV = try RemoteURIParser.parse("webdav://alice@files.example.com:443/docs").get()
        #expect(insecureWebDAV.matchingSavedServer(in: [savedSFTP, savedWebDAV]) == nil)
    }

    @Test("MainWindowController stores transient remote passwords in memory only and clears them on disconnect or window close")
    @MainActor
    func transientPasswordLifecycleInMainWindowController() throws {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-uri-mwc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var settings = UserSettings()
        settings.themePreset = .classic
        settings.appearanceMode = .light
        let state = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            initialSettings: settings,
            monitorVolumes: false
        )
        state.addTab(url: tempDir, activate: true)
        let mwc = MainWindowController(state: state)
        mwc.previewPanel.disableLiveQuickLookView = true
        defer {
            mwc.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: mwc.window))
            mwc.window?.orderOut(nil)
        }

        let parsed = try RemoteURIParser.parse("ftps://user:ephemeral-pass@files.example.com:990/pub").get()
        let transientCfg = parsed.makeTransientConfig()

        mwc.registerTransientRemoteServer(transientCfg, password: parsed.password)
        #expect(mwc.resolveServerConfig(id: transientCfg.id)?.host == "files.example.com")
        #expect(mwc.resolveServerPassword(for: transientCfg.id) == "ephemeral-pass")
        #expect(mwc.transientRemotePasswordForTesting(serverID: transientCfg.id) == "ephemeral-pass")
        #expect(!state.settings.savedServers.contains(where: { $0.id == transientCfg.id }))

        mwc.clearTransientRemoteSession(for: transientCfg.id)
        #expect(mwc.transientRemotePasswordForTesting(serverID: transientCfg.id) == nil)
        #expect(mwc.transientRemoteServerForTesting(serverID: transientCfg.id) == nil)

        mwc.registerTransientRemoteServer(transientCfg, password: "second-ephemeral-pass")
        #expect(mwc.transientRemotePasswordForTesting(serverID: transientCfg.id) == "second-ephemeral-pass")

        mwc.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: mwc.window))
        #expect(mwc.transientRemotePasswordForTesting(serverID: transientCfg.id) == nil)
        #expect(mwc.transientRemoteServerForTesting(serverID: transientCfg.id) == nil)
    }

    @Test("MainWindowController.requiresCredentialsPrompt opens prefilled Connect to Server when credentials are missing")
    func requiresCredentialsPromptPolicy() throws {
        let sftpWithUserNoKey = try RemoteURIParser.parse("sftp://deploy@prod.example.com/var/www").get()
        #expect(
            MainWindowController.requiresCredentialsPrompt(
                for: sftpWithUserNoKey,
                hasAvailableSSHIdentity: false,
                isLocalHost: false
            )
        )
        #expect(
            !MainWindowController.requiresCredentialsPrompt(
                for: sftpWithUserNoKey,
                hasAvailableSSHIdentity: true,
                isLocalHost: false
            )
        )

        let sftpWithPass = try RemoteURIParser.parse("sftp://deploy:secret@prod.example.com/var/www").get()
        #expect(
            !MainWindowController.requiresCredentialsPrompt(
                for: sftpWithPass,
                hasAvailableSSHIdentity: false,
                isLocalHost: false
            )
        )

        let smbURI = try RemoteURIParser.parse("smb://nas.local/Media").get()
        #expect(
            !MainWindowController.requiresCredentialsPrompt(
                for: smbURI,
                hasAvailableSSHIdentity: false,
                isLocalHost: false
            )
        )

        let webdavWithUserOnly = try RemoteURIParser.parse("webdavs://alice@files.example.com/docs").get()
        #expect(
            MainWindowController.requiresCredentialsPrompt(
                for: webdavWithUserOnly,
                hasAvailableSSHIdentity: false,
                isLocalHost: false
            )
        )
    }
}
