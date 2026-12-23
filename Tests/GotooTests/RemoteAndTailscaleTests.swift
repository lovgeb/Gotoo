import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Remote Servers, Local Identity & Embedded Tailscale")
struct RemoteAndTailscaleTests {

    @Test("LocalHostIdentity distinguishes loopback, local hostnames, local NIC IPs, Tailscale self, colocated companion services, and remote hosts")
    func localVsRemoteClassification() {
        let identity = LocalMachineIdentitySnapshot(
            hostNames: ["localhost", "devmbp", "devmbp.local", "testers-macbook"],
            localDNSLabel: "devmbp",
            interfaceIPs: ["127.0.0.1", "::1", "192.168.1.8", "100.64.0.10", "fd7a:115c:a1e0::1"],
            tailscaleSelfIDs: ["self-node-1"],
            tailscaleSelfHostNames: ["devmbp"],
            tailscaleSelfDNSNames: ["devmbp.tail000000.ts.net"],
            tailscaleSelfIPs: ["100.64.0.10", "fd7a:115c:a1e0::1"],
            magicDNSSuffix: "tail000000.ts.net"
        )

        // 1. Loopback & local hostnames & NIC IPs & Tailscale Self
        #expect(identity.classifyHost("localhost").isLocal)
        #expect(identity.classifyHost("127.0.0.1").isLocal)
        #expect(identity.classifyHost("[::1]").isLocal)
        #expect(identity.classifyHost("DevMBP.local").isLocal)
        #expect(identity.classifyHost("192.168.1.8").isLocal)
        #expect(identity.classifyHost("100.64.0.10") == .local(.tailscaleSelf))
        #expect(identity.classifyHost("devmbp.tail000000.ts.net.") == .local(.tailscaleSelf))

        // 2. Co-located companion Tailscale services on the same Mac (e.g. Rex / Gotoo embedded tsnet)
        #expect(identity.classifyHost("devmbp-rex.tail000000.ts.net").isLocal)
        #expect(identity.classifyHost("devmbp-gotoo.tail000000.ts.net").isLocal)

        // 3. SSH port-forwarding tunnel on non-standard port & ProxyJump stay remote
        #expect(identity.classifyHost("localhost", port: 2222, defaultStandardPort: 22) == .remote)
        #expect(identity.classifyHost("100.64.0.10", port: 22, defaultStandardPort: 22, proxyJump: "bastion") == .remote)

        // 4. TailscaleNode classification
        let selfPeer = TailscaleNode(
            id: "self-node-1",
            hostName: "DevMBP",
            dnsName: "devmbp.tail000000.ts.net",
            ipv4: "100.64.0.10",
            ipv6: "fd7a:115c:a1e0::1",
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil
        )
        #expect(identity.classify(tailscaleNode: selfPeer) == .local(.tailscaleSelf))

        let colocatedRex = TailscaleNode(
            id: "nPVDCJh3SP11CNTRL",
            hostName: "devmbp-rex",
            dnsName: "devmbp-rex.tail000000.ts.net",
            ipv4: "100.64.0.11",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: false,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil,
            curAddr: nil
        )
        #expect(identity.classify(tailscaleNode: colocatedRex).isLocal)

        let remoteStudio = TailscaleNode(
            id: "nFW9WJZxU521CNTRL",
            hostName: "Tester's Studio",
            dnsName: "testers-studio.tail000000.ts.net",
            ipv4: "100.64.0.12",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil,
            curAddr: "198.51.100.42:28856"
        )
        #expect(identity.classify(tailscaleNode: remoteStudio) == .remote)

        let remoteStudioRex = TailscaleNode(
            id: "nYzz3q1zQk11CNTRL",
            hostName: "testers-studio-rex",
            dnsName: "testers-studio-rex.tail000000.ts.net",
            ipv4: "100.122.231.2",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: false,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil,
            curAddr: nil
        )
        #expect(identity.classify(tailscaleNode: remoteStudioRex) == .remote)
    }

    @Test("TailscaleService parses embedded daemon status JSON, validates DNS labels, and resolves dial routes")
    func embeddedTailscaleParsingAndRouting() {
        let runningJSON = """
            {
              "enabled": true,
              "backendState": "Running",
              "hostname": "devmbp-gotoo",
              "controlURL": "https://headscale.example.com",
              "outboundEnabled": true,
              "socksAddr": "127.0.0.1:51234",
              "httpProxyAddr": "127.0.0.1:51235",
              "proxyUsername": "session-user-01",
              "proxyPassword": "session-token-secret",
              "tailnetName": "my-tailnet",
              "magicDNSSuffix": "tail000000.ts.net",
              "self": {
                "ID": "self-1",
                "HostName": "devmbp-gotoo",
                "DNSName": "devmbp-gotoo.tail000000.ts.net.",
                "TailscaleIPs": ["100.100.10.1"],
                "OS": "macOS",
                "Online": true,
                "Active": true
              },
              "peers": [
                {
                  "ID": "p1",
                  "HostName": "prod-box",
                  "DNSName": "prod-box.tail000000.ts.net.",
                  "TailscaleIPs": ["100.64.0.12"],
                  "OS": "linux",
                  "Online": true,
                  "Active": true,
                  "CurAddr": "198.51.100.10:41641"
                }
              ]
            }
            """

        let snap = TailscaleService.parseEmbeddedStatusJSON(
            Data(runningJSON.utf8),
            helperPath: "/Applications/Gotoo.app/Contents/Helpers/gotoo-tsnet",
            socketPath: "/tmp/gotoo-ts.sock"
        )
        #expect(snap.source == .embedded)
        #expect(snap.state == .running)
        #expect(snap.controlURL == "https://headscale.example.com")
        #expect(snap.peers.count == 1)
        #expect(snap.peers[0].curAddr == "198.51.100.10:41641")

        let route = TailscaleService.resolveDialRoute(forHost: "100.64.0.12", snapshot: snap)
        #expect(route != nil)
        #expect(route?.httpProxyHost == "127.0.0.1")
        #expect(route?.httpProxyPort == 51235)
        #expect(route?.socksProxyPort == 51234)
        #expect(route?.proxyUsername == "session-user-01")
        #expect(route?.proxyPassword == "session-token-secret")
        #expect(route?.openSSHProxyCommand.contains("dial --socket") == true)

        #expect(TailscaleService.resolveDialRoute(forHost: "prod-box.tail000000.ts.net", snapshot: snap) != nil)
        #expect(TailscaleService.resolveDialRoute(forHost: "192.168.1.50", snapshot: snap) == nil)
        #expect(TailscaleService.resolveDialRoute(forHost: "100.130.0.1", snapshot: snap) == nil)  // outside 100.64.0.0/10

        let loginJSON = """
            {"enabled":true,"backendState":"NeedsLogin","authURL":"https://login.tailscale.com/a/abc123","peers":[]}
            """
        let loginSnap = TailscaleService.parseEmbeddedStatusJSON(Data(loginJSON.utf8), helperPath: "/tmp/h", socketPath: "/tmp/s")
        #expect(loginSnap.state == .needsLogin)
        #expect(loginSnap.authURL == "https://login.tailscale.com/a/abc123")

        let approvalJSON = """
            {"enabled":true,"backendState":"NeedsMachineAuth","peers":[]}
            """
        let approvalSnap = TailscaleService.parseEmbeddedStatusJSON(Data(approvalJSON.utf8), helperPath: "/tmp/h", socketPath: "/tmp/s")
        #expect(approvalSnap.state == .needsApproval)

        let stoppedJSON = """
            {"enabled":false,"backendState":"Running","peers":[]}
            """
        #expect(TailscaleService.parseEmbeddedStatusJSON(Data(stoppedJSON.utf8), helperPath: "/tmp/h", socketPath: "/tmp/s").state == .stopped)

        if case .success = TailscaleService.validateDNSLabel("my-mac-01") {} else { Issue.record("Valid DNS label rejected") }
        if case .failure = TailscaleService.validateDNSLabel("-bad") {} else { Issue.record("Leading hyphen should fail") }
        if case .failure = TailscaleService.validateDNSLabel("bad_name") {} else { Issue.record("Underscore should fail") }
    }

    @Test("SSHConnectionService handles saved useTailscaleSSH, embedded ProxyCommand, and tilde remote paths")
    func sshLaunchSpecEnhancements() {
        let tsSaved = ServerConnectionConfig(
            name: "Studio TS",
            kind: .ssh,
            host: "testers-studio.tail000000.ts.net",
            port: 22,
            username: "tester",
            basePath: "~",
            useTailscaleSSH: true
        )
        let tsSpecRes = SSHConnectionService.buildLaunchSpec(
            for: .savedServer(tsSaved),
            initialRemotePath: "~",
            tailscaleCLIPath: "/usr/local/bin/tailscale"
        )
        guard case .success(let tsSpec) = tsSpecRes else {
            Issue.record("Expected Tailscale SSH spec for saved server")
            return
        }
        #expect(tsSpec.executable == "/usr/local/bin/tailscale")
        #expect(tsSpec.badgeText == "TS-SSH")
        #expect(tsSpec.arguments == ["ssh", "tester@testers-studio.tail000000.ts.net"])  // "~" must not produce broken `cd '~'`

        let route = TailscaleDialRoute(
            helperPath: "/Applications/Gotoo.app/Contents/Helpers/gotoo-tsnet",
            socketPath: "/tmp/gotoo-ts.sock",
            httpProxyHost: "127.0.0.1",
            httpProxyPort: 50001,
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 50000
        )
        let embeddedSpecRes = SSHConnectionService.buildLaunchSpec(
            for: .savedServer(tsSaved),
            initialRemotePath: "~/projects/my app",
            tailscaleCLIPath: nil,
            tailscaleDialRoute: route
        )
        guard case .success(let embSpec) = embeddedSpecRes else {
            Issue.record("Expected embedded ProxyCommand SSH spec")
            return
        }
        #expect(embSpec.executable == "/usr/bin/ssh")
        #expect(embSpec.badgeText == "TS")
        #expect(embSpec.arguments.contains("ProxyCommand=\(route.openSSHProxyCommand)"))
        #expect(embSpec.arguments.last?.hasPrefix("cd ~/") == true)
    }

    @Test("NetworkService WebDAV default ports, SFTP password/ProxyCommand args, and long listing parsing")
    func networkServiceFixes() {
        let davTLS = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", port: 443, username: "u", basePath: "/files", useTLS: true)
        let davURL = NetworkService.buildWebDAVURL(config: davTLS, remotePath: "/files", ensureTrailingSlash: true)
        #expect(davURL?.absoluteString == "https://dav.example.com/files/")

        let route = TailscaleDialRoute(helperPath: "/tmp/gotoo-tsnet", socketPath: "/tmp/ts.sock")
        let sftpCfg = ServerConnectionConfig(name: "Box", kind: .sftp, host: "100.64.0.12", port: 22, username: "alice", basePath: "~")
        let pwdArgsRes = NetworkService.buildSFTPArguments(for: sftpCfg, usePasswordAuth: true, tailscaleRoute: route)
        guard case .success(let pwdArgs) = pwdArgsRes else {
            Issue.record("Expected SFTP args")
            return
        }
        #expect(!pwdArgs.contains("BatchMode=yes"))
        #expect(pwdArgs.contains("PreferredAuthentications=publickey,keyboard-interactive,password"))
        #expect(pwdArgs.contains("ProxyCommand=\(route.openSSHProxyCommand)"))

        let listing = """
            Remote working directory: /home/alice
            drwxr-xr-x    2 alice    alice        4096 Dec 10 10:15 docs
            -rw-r--r--    1 alice    alice        2048 Dec  1  2025 report.pdf
            """
        let entries = NetworkService.parseSFTPLongListing(listing, config: sftpCfg, parentPath: "home/alice/")
        #expect(entries.count == 2)
        #expect(entries[0].name == "docs")
        #expect(entries[0].url.path == "/home/alice/docs")
        #expect(entries[0].modificationDate != nil)
        #expect(entries[1].name == "report.pdf")
        #expect(entries[1].fileSize == 2048)
    }

    @Test("RemoteLocationURL and UserSettings/ServerConnectionConfig backward compatibility")
    func remoteLocationURLAndSettingsDecoding() throws {
        let id = UUID()
        let url = RemoteLocationURL.make(serverID: id, remotePath: "/srv/my docs/中文目录")
        let parsed = RemoteLocationURL.parse(url)
        #expect(parsed?.serverID == id)
        #expect(parsed?.remotePath == "/srv/my docs/中文目录")

        let legacyServerJSON = """
            {"name":"Legacy DAV","kind":"WebDAV","host":"dav.local","port":443,"username":"u","basePath":"/","useTLS":true}
            """
        let srv = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyServerJSON.utf8))
        #expect(srv.allowInsecureTLS == false)

        let legacySettingsJSON = #"{"themePreset":"北境蓝灰"}"#
        let settings = try JSONDecoder().decode(UserSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(settings.tailscaleConnectionMode == .auto)
        #expect(settings.tailscaleEmbeddedEnabled == false)
        #expect(settings.tailscaleEmbeddedOutbound == true)
    }

    @Test("PreferencesWindowController remoteHosts page renders Tailscale settings without legacy controls and preserves all pages")
    @MainActor
    func preferencesTailscaleCategory() {
        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
                !(btn is GotooPillButton),
                btn.bezelStyle == .push || btn.bezelStyle == .accessoryBar
            {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        for page in PreferencesPageID.allCases {
            prefs.showPage(page)
            #expect(!containsLegacyControl(in: prefs.window?.contentView))
        }
        prefs.showPage(.remoteHosts)
        let texts = prefs.renderedTextsInBodyForTesting
        #expect(texts.contains(GotooL10n.text("prefs.remoteHosts.serviceStatusTitle", defaultValue: "Current Service Status")))
        #expect(texts.contains(GotooL10n.text("prefs.remoteHosts.enableEmbeddedTitle", defaultValue: "Enable Built-in Tailscale Service")))
        #expect(texts.contains(GotooL10n.text("prefs.remoteHosts.controlUrlTitle", defaultValue: "Control Server URL")))
        #expect(texts.contains(GotooL10n.text("prefs.remoteHosts.authKeyLabel", defaultValue: "Auth Key Enrollment")))
    }

    @Test("ConnectServerWindowController validates host/port and toggles allowInsecureTLS for WebDAV HTTPS")
    @MainActor
    func connectServerValidationAndTLS() {
        let ctrl = ConnectServerWindowController()
        ctrl.selectProtocol(.webdav)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == false)

        ctrl.selectProtocol(.sftp)
        #expect(ctrl.allowInsecureTLSCheck.isHidden == true)

        ctrl.setHostInputForTesting("")
        ctrl.triggerConnectForTesting()
        #expect(ctrl.lastValidationError != nil)
        #expect(ctrl.statusLabel.isHidden == false)

        ctrl.setHostInputForTesting("example.com")
        ctrl.setPortInputForTesting("70000")
        ctrl.triggerConnectForTesting()
        #expect(ctrl.lastValidationError != nil)

        ctrl.setHostInputForTesting("127.0.0.1")
        ctrl.setPortInputForTesting("22")
        #expect(ctrl.lastValidationError == nil)
        #expect(ctrl.statusLabel.stringValue.contains("本机"))
    }

    @Test("SSHConfigParser tracks sourceFilePath and excludes Colima/Lima local VM loopback hosts while keeping SSH tunnels")
    func sshConfigLocalManagedVMExclusion() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sshcfg-vm-\(UUID().uuidString)", isDirectory: true)
        let colimaDir = dir.appendingPathComponent(".colima", isDirectory: true)
        let sshDir = dir.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: colimaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let colimaCfg = colimaDir.appendingPathComponent("ssh_config")
        try """
        Host colima
          Hostname 127.0.0.1
          Port 49342
          User tester
          IdentityFile /Users/tester/.colima/_lima/_config/user
        """.write(to: colimaCfg, atomically: true, encoding: .utf8)

        let mainCfg = sshDir.appendingPathComponent("config")
        try """
        Include \(colimaCfg.path)

        Host studio
          HostName testers-studio.tail000000.ts.net
          User tester

        Host dev-tunnel
          HostName 127.0.0.1
          Port 2222
          User dev

        Host local-self
          HostName 127.0.0.1
          Port 22
          User tester
        """.write(to: mainCfg, atomically: true, encoding: .utf8)

        let parsed = SSHConfigParser.loadUserSSHConfig(sshDirectory: sshDir)
        let byAlias = Dictionary(uniqueKeysWithValues: parsed.map { ($0.alias, $0) })

        let colima = try #require(byAlias["colima"])
        #expect(colima.sourceFilePath == colimaCfg.standardizedFileURL.path)
        #expect(colima.isLocalManagedVM == true)

        let tunnel = try #require(byAlias["dev-tunnel"])
        #expect(tunnel.sourceFilePath == mainCfg.standardizedFileURL.path)
        #expect(tunnel.isLocalManagedVM == false)

        let studio = try #require(byAlias["studio"])
        #expect(studio.isLocalManagedVM == false)

        let identity = LocalMachineIdentitySnapshot(
            hostNames: ["localhost", "devmbp", "devmbp.local"],
            localDNSLabel: "devmbp",
            interfaceIPs: ["127.0.0.1", "::1", "192.168.1.8"]
        )
        #expect(identity.shouldExcludeFromRemoteDiscovery(sshConfigHost: colima) == true)
        #expect(identity.shouldExcludeFromRemoteDiscovery(sshConfigHost: byAlias["local-self"]!) == true)
        #expect(identity.shouldExcludeFromRemoteDiscovery(sshConfigHost: tunnel) == false)
        #expect(identity.shouldExcludeFromRemoteDiscovery(sshConfigHost: studio) == false)
    }

    @MainActor
    @Test("AppState.rebuildSidebarNodes hides local SSH/Tailscale entries and toggles sec-srv & sec-tailscale visibility")
    func sidebarExcludesLocalAndTogglesVisibility() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sidebar-remote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var initial = UserSettings()
        initial.showTailscaleInSidebar = true
        initial.showSSHConfigHosts = true
        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let localLabel = LocalHostIdentity.current().localDNSLabel
        let effectiveLabel = localLabel.isEmpty ? "macbook" : localLabel

        let selfNode = TailscaleNode(
            id: "self-1",
            hostName: effectiveLabel,
            dnsName: "\(effectiveLabel).tail000000.ts.net",
            ipv4: "100.64.0.10",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil
        )
        let colocatedPeer = TailscaleNode(
            id: "peer-colocated",
            hostName: "\(effectiveLabel)-rex",
            dnsName: "\(effectiveLabel)-rex.tail000000.ts.net",
            ipv4: "100.64.0.11",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: false,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil,
            curAddr: nil
        )
        let remotePeer = TailscaleNode(
            id: "peer-remote",
            hostName: "Tester's Studio",
            dnsName: "testers-studio.tail000000.ts.net",
            ipv4: "100.64.0.12",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil,
            curAddr: "198.51.100.42:28856"
        )

        let sshHosts: [SSHConfigHostEntry] = [
            SSHConfigHostEntry(
                alias: "colima",
                hostName: "127.0.0.1",
                user: "tester",
                port: 49342,
                identityFile: "/Users/tester/.colima/_lima/_config/user",
                sourceFilePath: "/Users/tester/.colima/ssh_config"
            ),
            SSHConfigHostEntry(
                alias: "local-box",
                hostName: "127.0.0.1",
                user: "tester",
                port: 22
            ),
            SSHConfigHostEntry(
                alias: "dev-tunnel",
                hostName: "127.0.0.1",
                user: "dev",
                port: 2222
            ),
            SSHConfigHostEntry(
                alias: "studio",
                hostName: "testers-studio.tail000000.ts.net",
                user: "tester",
                port: 22
            ),
        ]

        let snapshotWithRemote = TailscaleStatusSnapshot(
            state: .running,
            source: .systemCLI,
            cliPath: "/usr/local/bin/tailscale",
            tailnetName: "tail000000.ts.net",
            magicDNSSuffix: "tail000000.ts.net",
            selfNode: selfNode,
            peers: [selfNode, colocatedPeer, remotePeer]
        )
        state.setRemoteDiscoveryForTesting(tailscale: snapshotWithRemote, sshConfigHosts: sshHosts)

        let srvSection = try #require(state.sidebarNodes.first(where: { $0.id == "sec-srv" }))
        let srvTitles = Set(srvSection.children.map(\.title))
        #expect(!srvTitles.contains("colima"))
        #expect(!srvTitles.contains("local-box"))
        #expect(srvTitles.contains("dev-tunnel"))
        #expect(srvTitles.contains("studio"))

        let tsSection = try #require(state.sidebarNodes.first(where: { $0.id == "sec-tailscale" }))
        #expect(tsSection.children.map(\.title) == ["Tester's Studio"])

        // When only local/colocated Tailscale nodes exist, show placeholder instead of local entries
        let snapshotLocalOnly = TailscaleStatusSnapshot(
            state: .running,
            source: .systemCLI,
            cliPath: "/usr/local/bin/tailscale",
            tailnetName: "tail000000.ts.net",
            magicDNSSuffix: "tail000000.ts.net",
            selfNode: selfNode,
            peers: [selfNode, colocatedPeer]
        )
        state.setRemoteDiscoveryForTesting(tailscale: snapshotLocalOnly, sshConfigHosts: sshHosts)
        let tsEmptySection = try #require(state.sidebarNodes.first(where: { $0.id == "sec-tailscale" }))
        #expect(tsEmptySection.children.count == 1)
        #expect(tsEmptySection.children.first?.kind == .tailscaleStatus)
        #expect(tsEmptySection.children.first?.title == "暂无其他 Tailscale 设备")

        // Hide and restore sec-srv and sec-tailscale via API
        #expect(state.toggleSidebarSection(.remoteServers) == false)
        #expect(!state.sidebarNodes.contains(where: { $0.id == "sec-srv" }))
        state.setSidebarSectionVisible(.tailscale, visible: false)
        #expect(!state.sidebarNodes.contains(where: { $0.id == "sec-tailscale" }))

        state.setSidebarSectionVisible(.remoteServers, visible: true)
        state.setSidebarSectionVisible(.tailscale, visible: true)
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-srv" }))
        #expect(state.sidebarNodes.contains(where: { $0.id == "sec-tailscale" }))
    }

    @MainActor
    @Test("SidebarView right-click on headers, child items, and blank space offers hide/toggle actions and Preferences places switches above the fold")
    func sidebarContextMenusAndPreferencesToggles() throws {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 900))
        let menu = NSMenu()

        let connectSrvTitle = GotooL10n.text("sidebar.menu.connectServerEllipsis", defaultValue: "Connect Server…")
        let sectionsMenuTitle = GotooL10n.text("sidebar.menu.sections", defaultValue: "Sidebar Sections")
        let showHiddenTitle = GotooL10n.text("sidebar.menu.showHiddenItems", defaultValue: "Show Hidden Items")
        let tailscaleSettingsTitle = GotooL10n.text("sidebar.menu.tailscaleSettings", defaultValue: "Tailscale Settings…")
        let hideRemoteSectionTitle = String(
            format: GotooL10n.text("sidebar.menu.hideSection", defaultValue: "Hide \"%@\" Section"),
            SidebarToggleableSection.remoteServers.displayTitle
        )
        let hideTailscaleSectionTitle = String(
            format: GotooL10n.text("sidebar.menu.hideSection", defaultValue: "Hide \"%@\" Section"),
            SidebarToggleableSection.tailscale.displayTitle
        )

        // 1. Remote Servers section header & child item menus
        let srvSection = SidebarNode(id: "sec-srv", kind: .section, title: "远程服务器")
        sidebar.populateContextMenu(menu, for: srvSection)
        let srvTitles = menu.items.map(\.title)
        #expect(srvTitles.contains(connectSrvTitle))
        #expect(srvTitles.contains(hideRemoteSectionTitle))
        let connectSrvItem = menu.items.first(where: { $0.title == connectSrvTitle })
        #expect(connectSrvItem?.keyEquivalent.isEmpty == false)
        let sectionsSub = menu.items.first(where: { $0.title == sectionsMenuTitle })?.submenu
        #expect(
            sectionsSub?.items.filter { !$0.isSeparatorItem }.map(\.title)
                == SidebarToggleableSection.allCases.map(\.displayTitle) + [showHiddenTitle]
        )

        let sshChild = SidebarNode(id: "sshcfg-studio", kind: .sshConfigHost, title: "studio", sshConfigAlias: "studio")
        sidebar.populateContextMenu(menu, for: sshChild)
        #expect(menu.items.map(\.title).contains(hideRemoteSectionTitle))
        #expect(menu.items.map(\.title).contains(sectionsMenuTitle))

        let serverChild = SidebarNode(id: "srv-demo", kind: .server, title: "Demo", serverID: UUID())
        sidebar.populateContextMenu(menu, for: serverChild)
        #expect(menu.items.map(\.title).contains(hideRemoteSectionTitle))
        #expect(menu.items.map(\.title).contains(sectionsMenuTitle))

        // 2. Tailscale section header, child node, and status placeholder menus
        let tsSection = SidebarNode(id: "sec-tailscale", kind: .section, title: "Tailscale")
        sidebar.populateContextMenu(menu, for: tsSection)
        let tsTitles = menu.items.map(\.title)
        #expect(tsTitles.contains(tailscaleSettingsTitle))
        #expect(tsTitles.contains(hideTailscaleSectionTitle))
        #expect(tsTitles.contains(sectionsMenuTitle))

        let tsChild = SidebarNode(id: "ts-peer-1", kind: .tailscaleNode, title: "Studio", tailscaleNodeID: "peer-1", isOnline: true)
        sidebar.populateContextMenu(menu, for: tsChild)
        #expect(menu.items.map(\.title).contains(hideTailscaleSectionTitle))
        #expect(menu.items.map(\.title).contains(sectionsMenuTitle))

        let tsStatusNode = SidebarNode(id: "ts-status", kind: .tailscaleStatus, title: "未登录")
        sidebar.populateContextMenu(menu, for: tsStatusNode)
        #expect(menu.items.map(\.title).contains(hideTailscaleSectionTitle))
        #expect(menu.items.map(\.title).contains(sectionsMenuTitle))

        // 3. Blank-area menu allows restoring hidden sections
        sidebar.populateContextMenu(menu, for: nil)
        #expect(menu.items.map(\.title).contains(sectionsMenuTitle))

        // 4. Real NSWindow + NSEvent menu(for:) hit-test path on section headers & child rows
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.contentView?.addSubview(sidebar)
        let remotePeer = TailscaleNode(
            id: "peer-win-test",
            hostName: "Studio",
            dnsName: "studio.tail000000.ts.net",
            ipv4: "100.64.0.12",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil
        )
        let nodes: [SidebarNode] = [
            SidebarNode(
                id: "sec-srv", kind: .section, title: "远程服务器",
                children: [
                    SidebarNode(
                        id: "sshcfg-studio", kind: .sshConfigHost, title: "studio", subtitle: "tester@studio.tail000000.ts.net", sshConfigAlias: "studio")
                ]),
            SidebarNode(
                id: "sec-tailscale", kind: .section, title: "Tailscale",
                children: [
                    SidebarNode(
                        id: "ts-peer-win-test", kind: .tailscaleNode, title: remotePeer.hostName, tailscaleNodeID: remotePeer.id, isOnline: true,
                        supportsTailscaleSSH: true)
                ]),
        ]
        sidebar.setNodes(nodes)
        sidebar.layoutSubtreeIfNeeded()
        win.layoutIfNeeded()

        func rightClickMenu(atRow row: Int) throws -> NSMenu {
            let rowRect = sidebar.outlineView.rect(ofRow: row)
            let ptInOutline = NSPoint(x: rowRect.midX, y: rowRect.midY)
            let ptInWin = sidebar.outlineView.convert(ptInOutline, to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown,
                    location: ptInWin,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                ))
            let responderView = try #require(win.contentView?.hitTest(ptInWin))
            return try #require(responderView.menu(for: event))
        }

        let srvSecRow = (0..<sidebar.outlineView.numberOfRows).first {
            (sidebar.outlineView.item(atRow: $0) as? SidebarNode)?.id == "sec-srv"
        }
        let srvMenu = try rightClickMenu(atRow: try #require(srvSecRow))
        #expect(srvMenu.items.map(\.title).contains(hideRemoteSectionTitle))

        let sshChildRow = (0..<sidebar.outlineView.numberOfRows).first {
            (sidebar.outlineView.item(atRow: $0) as? SidebarNode)?.id == "sshcfg-studio"
        }
        let sshMenu = try rightClickMenu(atRow: try #require(sshChildRow))
        #expect(sshMenu.items.map(\.title).contains(String(format: GotooL10n.text("sidebar.menu.hideItem", defaultValue: "Hide \"%@\""), "studio")))
        #expect(sshMenu.items.map(\.title).contains(hideRemoteSectionTitle))

        let tsSecRow = (0..<sidebar.outlineView.numberOfRows).first {
            (sidebar.outlineView.item(atRow: $0) as? SidebarNode)?.id == "sec-tailscale"
        }
        let tsMenu = try rightClickMenu(atRow: try #require(tsSecRow))
        #expect(tsMenu.items.map(\.title).contains(hideTailscaleSectionTitle))
        #expect(tsMenu.items.map(\.title).contains(where: { $0.hasPrefix(showHiddenTitle) }))

        let tsChildRow = (0..<sidebar.outlineView.numberOfRows).first {
            (sidebar.outlineView.item(atRow: $0) as? SidebarNode)?.id == "ts-peer-win-test"
        }
        let tsChildMenu = try rightClickMenu(atRow: try #require(tsChildRow))
        #expect(tsChildMenu.items.map(\.title).contains(String(format: GotooL10n.text("sidebar.menu.hideItem", defaultValue: "Hide \"%@\""), "Studio")))
        #expect(tsChildMenu.items.map(\.title).contains(hideTailscaleSectionTitle))

        let hiddenSSHNode = SidebarNode(id: "sshcfg-hidden", kind: .sshConfigHost, title: "legacy-box", sshConfigAlias: "legacy-box", isHiddenItem: true)
        sidebar.populateContextMenu(menu, for: hiddenSSHNode)
        #expect(menu.items.map(\.title).contains(String(format: GotooL10n.text("sidebar.menu.unhideItem", defaultValue: "Unhide \"%@\""), "legacy-box")))

        // 5. Preferences consolidates all sidebar visibility toggles above the fold on .locations only
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        let sidebarVisSection = GotooL10n.text("prefs.section.locations.sidebarVisibility", defaultValue: "Sidebar Section Visibility")
        let showRemoteTitle = GotooL10n.text("prefs.locations.showRemoteTitle", defaultValue: "Show \"Remote Servers\" Section in Sidebar")
        let showTailscaleTitle = GotooL10n.text("prefs.locations.showTailscaleTitle", defaultValue: "Show \"Tailscale\" Section in Sidebar")
        let showCloudTitle = GotooL10n.text("prefs.locations.showCloudTitle", defaultValue: "Show \"Cloud Storage\" Section in Sidebar")
        let showVolumesTitle = GotooL10n.text("prefs.locations.showVolumesTitle", defaultValue: "Show \"Volumes\" Section in Sidebar")
        let showHiddenItemsTitle = GotooL10n.text("prefs.locations.showHiddenItemsTitle", defaultValue: "Show Individually Hidden Sidebar Items")

        prefs.showPage(.locations)
        let locTexts = prefs.renderedTextsInBodyForTesting
        #expect(locTexts.contains(sidebarVisSection))
        #expect(locTexts.contains(showRemoteTitle))
        #expect(locTexts.contains(showTailscaleTitle))
        #expect(locTexts.contains(showCloudTitle))
        #expect(locTexts.contains(showVolumesTitle))
        #expect(locTexts.contains(showHiddenItemsTitle))
        let locRemoteY = try #require(prefs.toggleMaxYInBodyForTesting(accessibilityLabel: showRemoteTitle))
        let locTailscaleY = try #require(prefs.toggleMaxYInBodyForTesting(accessibilityLabel: showTailscaleTitle))
        let locShowHiddenY = try #require(prefs.toggleMaxYInBodyForTesting(accessibilityLabel: showHiddenItemsTitle))
        #expect(locRemoteY <= 440)
        #expect(locTailscaleY <= 440)
        #expect(locShowHiddenY <= 440)

        prefs.showPage(.remoteHosts)
        let remoteTexts = prefs.renderedTextsInBodyForTesting
        #expect(!remoteTexts.contains(showRemoteTitle))
        #expect(!remoteTexts.contains(showTailscaleTitle))
        #expect(!remoteTexts.contains(showHiddenItemsTitle))

        prefs.showPage(.interface)
        let interfaceTexts = prefs.renderedTextsInBodyForTesting
        #expect(!interfaceTexts.contains(showRemoteTitle))
        #expect(!interfaceTexts.contains(showTailscaleTitle))
        #expect(!interfaceTexts.contains(showCloudTitle))
        #expect(!interfaceTexts.contains(showVolumesTitle))

        let searchHits = PreferenceSearchIndex.search("Tailscale")
        #expect(searchHits.contains(where: { $0.pageID == .locations && $0.sectionTitle == sidebarVisSection }))
    }

    @MainActor
    @Test("AppState per-item sidebar hiding hides, reveals, and restores individual SSH, server, and Tailscale items")
    func perItemSidebarHideShowAndSettingsRoundTrip() throws {
        // 1. UserSettings backward-compatible decoding + round-trip
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.hiddenSidebarItemIDs.isEmpty)
        #expect(legacyDecoded.showHiddenSidebarItems == false)

        var custom = UserSettings()
        custom.hiddenSidebarItemIDs = ["sshcfg:ms"]
        custom.showHiddenSidebarItems = true
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(custom))
        #expect(roundTripped.hiddenSidebarItemIDs == ["sshcfg:ms"])
        #expect(roundTripped.showHiddenSidebarItems == true)

        // 2. AppState per-item hide/reveal/restore behavior
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-peritem-hide-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedSrv = ServerConnectionConfig(name: "Office SFTP", kind: .sftp, host: "files.example.com", port: 22)
        var initial = UserSettings()
        initial.savedServers = [savedSrv]
        initial.showTailscaleInSidebar = true
        initial.showSSHConfigHosts = true
        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: initial,
            cacheManager: CloudCacheManager(rootDirectory: dir.appendingPathComponent("cache")),
            monitorVolumes: false
        )

        let sshKeep = SSHConfigHostEntry(alias: "studio", hostName: "testers-studio.tail000000.ts.net", user: "tester", port: 22)
        let sshHide = SSHConfigHostEntry(alias: "legacy-ms", hostName: "100.64.0.25", user: "tester", port: 22)
        let remotePeer = TailscaleNode(
            id: "peer-studio",
            hostName: "Tester's Studio",
            dnsName: "testers-studio.tail000000.ts.net",
            ipv4: "100.64.0.12",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil
        )
        let snapshot = TailscaleStatusSnapshot(
            state: .running,
            source: .systemCLI,
            cliPath: "/usr/local/bin/tailscale",
            tailnetName: "tail000000.ts.net",
            magicDNSSuffix: "tail000000.ts.net",
            selfNode: nil,
            peers: [remotePeer]
        )
        state.setRemoteDiscoveryForTesting(tailscale: snapshot, sshConfigHosts: [sshKeep, sshHide])

        // Hide individual SSH host, saved server, and Tailscale peer
        state.hideSidebarItem(key: SidebarNode.sshConfigHideKey(alias: "legacy-ms"), title: "legacy-ms")
        state.hideSidebarItem(key: SidebarNode.serverHideKey(id: savedSrv.id), title: savedSrv.name)
        state.hideSidebarItem(key: SidebarNode.tailscaleHideKey(nodeID: remotePeer.id), title: remotePeer.hostName)

        #expect(state.hiddenSidebarItemCount(in: .remoteServers) == 2)
        #expect(state.hiddenSidebarItemCount(in: .tailscale) == 1)

        let srvChildrenHidden = try #require(state.sidebarNodes.first(where: { $0.id == "sec-srv" })).children
        #expect(srvChildrenHidden.map(\.title) == ["studio"])

        let tsChildrenHidden = try #require(state.sidebarNodes.first(where: { $0.id == "sec-tailscale" })).children
        #expect(tsChildrenHidden.count == 1)
        #expect(tsChildrenHidden.first?.kind == .tailscaleStatus)
        #expect(tsChildrenHidden.first?.subtitle == "已隐藏 1 项")

        // Show hidden items -> revealed with isHiddenItem == true & "已隐藏" prefix
        #expect(state.toggleShowHiddenSidebarItems() == true)
        let srvChildrenShown = try #require(state.sidebarNodes.first(where: { $0.id == "sec-srv" })).children
        #expect(Set(srvChildrenShown.map(\.title)) == ["Office SFTP", "studio", "legacy-ms"])
        let revealedSSH = try #require(srvChildrenShown.first(where: { $0.title == "legacy-ms" }))
        #expect(revealedSSH.isHiddenItem == true)
        #expect(revealedSSH.subtitle?.hasPrefix("已隐藏 · ") == true)
        let revealedSrv = try #require(srvChildrenShown.first(where: { $0.title == "Office SFTP" }))
        #expect(revealedSrv.isHiddenItem == true)
        #expect(revealedSrv.hideableItemKey == SidebarNode.serverHideKey(id: savedSrv.id))

        let tsChildrenShown = try #require(state.sidebarNodes.first(where: { $0.id == "sec-tailscale" })).children
        let revealedPeer = try #require(tsChildrenShown.first(where: { $0.title == "Tester's Studio" }))
        #expect(revealedPeer.isHiddenItem == true)
        #expect(revealedPeer.subtitle?.hasPrefix("已隐藏 · ") == true)

        // Unhide single item
        state.unhideSidebarItem(key: SidebarNode.sshConfigHideKey(alias: "legacy-ms"), title: "legacy-ms")
        #expect(state.isSidebarItemHidden(key: SidebarNode.sshConfigHideKey(alias: "legacy-ms")) == false)
        let afterSingleUnhide = try #require(state.sidebarNodes.first(where: { $0.id == "sec-srv" })).children
            .first(where: { $0.title == "legacy-ms" })
        #expect(afterSingleUnhide?.isHiddenItem == false)

        // Unhide all items
        state.unhideAllSidebarItems()
        #expect(state.settings.hiddenSidebarItemIDs.isEmpty)
        #expect(state.settings.showHiddenSidebarItems == false)
        let afterRestoreAll = try #require(state.sidebarNodes.first(where: { $0.id == "sec-tailscale" })).children
        #expect(afterRestoreAll.first?.title == "Tester's Studio")
        #expect(afterRestoreAll.first?.isHiddenItem == false)

        let restoredSrv = try #require(state.sidebarNodes.first(where: { $0.id == "sec-srv" }))
            .children.first(where: { $0.title == "Office SFTP" })
        #expect(restoredSrv?.subtitle == "SFTP · files.example.com")
    }

    @MainActor
    @Test("Remote server and Tailscale sidebar rows stack IP/address underneath title to save horizontal space")
    func remoteAndTailscaleStackedTwoLineLayout() throws {
        let sshNode = SidebarNode(
            id: "sshcfg-studio",
            kind: .sshConfigHost,
            title: "studio",
            iconName: "terminal.fill",
            subtitle: "tester@testers-studio.tail000000.ts.net",
            sshConfigAlias: "studio"
        )
        let tsNode = SidebarNode(
            id: "ts-peer-studio",
            kind: .tailscaleNode,
            title: "Tester's Studio",
            iconName: "desktopcomputer",
            subtitle: "100.64.0.12",
            tailscaleNodeID: "peer-studio",
            isOnline: true
        )
        let srvNode = SidebarNode(
            id: "srv-1",
            kind: .server,
            title: "Office NAS",
            iconName: "server.rack",
            subtitle: "WebDAV · nas.example.com",
            serverID: UUID()
        )
        let wsNode = SidebarNode(
            id: "ws-1",
            kind: .workspace,
            title: "工作区",
            iconName: "square.stack.3d.up",
            subtitle: "2 标签",
            workspaceID: UUID()
        )

        #expect(sshNode.usesStackedSubtitleLayout == true)
        #expect(tsNode.usesStackedSubtitleLayout == true)
        #expect(srvNode.usesStackedSubtitleLayout == true)
        #expect(wsNode.usesStackedSubtitleLayout == false)

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
        let sections = [
            SidebarNode(id: "sec-srv", kind: .section, title: "远程服务器", children: [srvNode, sshNode]),
            SidebarNode(id: "sec-tailscale", kind: .section, title: "Tailscale", children: [tsNode]),
            SidebarNode(id: "sec-ws", kind: .section, title: "工作区", children: [wsNode]),
        ]
        sidebar.setNodes(sections)
        sidebar.layoutSubtreeIfNeeded()

        // Verify expanded vs compact rail row heights
        let expandedSSHHeight = sidebar.outlineView(sidebar.outlineView, heightOfRowByItem: sshNode)
        let expandedTSHeight = sidebar.outlineView(sidebar.outlineView, heightOfRowByItem: tsNode)
        #expect(expandedSSHHeight >= 38)
        #expect(expandedTSHeight >= 38)

        sidebar.setCompactRail(true)
        #expect(sidebar.outlineView(sidebar.outlineView, heightOfRowByItem: sshNode) == 28)
        sidebar.setCompactRail(false)

        // Verify stacked cell geometry for SSH & Tailscale rows
        let cell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 220, height: expandedSSHHeight))
        cell.configure(node: sshNode, selected: false)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.usesStackedSubtitleLayoutForTesting == true)
        #expect(cell.subtitleAlignmentForTesting == .left)
        #expect(cell.titleFrameForTesting.minY >= cell.subtitleFrameForTesting.maxY)
        #expect(cell.titleFrameForTesting.minX == cell.subtitleFrameForTesting.minX)
        #expect(cell.titleFrameForTesting.width == cell.subtitleFrameForTesting.width)
        #expect(cell.toolTip == "studio\ntester@testers-studio.tail000000.ts.net")

        cell.frame = NSRect(x: 0, y: 0, width: 220, height: expandedTSHeight)
        cell.configure(node: tsNode, selected: false)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.usesStackedSubtitleLayoutForTesting == true)
        #expect(cell.titleFrameForTesting.minY >= cell.subtitleFrameForTesting.maxY)
        #expect(cell.subtitleAlignmentForTesting == .left)
        #expect(cell.toolTip == "Tester's Studio\n100.64.0.12")

        // Verify cell reuse resets stacked layout and tooltip for regular single-line nodes
        let wsHeight = sidebar.outlineView(sidebar.outlineView, heightOfRowByItem: wsNode)
        cell.frame = NSRect(x: 0, y: 0, width: 220, height: wsHeight)
        cell.configure(node: wsNode, selected: false)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.usesStackedSubtitleLayoutForTesting == false)
        #expect(cell.subtitleAlignmentForTesting == .right)
        #expect(cell.toolTip == nil)

        // Verify preferredFullWidth saves horizontal space (less than side-by-side title + subtitle)
        let preferredW = sidebar.preferredFullWidth()
        let sideBySideMinW: CGFloat = 180 + 80
        #expect(preferredW <= 230)
        #expect(preferredW < sideBySideMinW)
    }

    @Test("TailscaleService.parseEmbeddedStatusJSON parses fractional and basic LastSeen timestamps safely under concurrency")
    func embeddedTailscaleISO8601ParsingAndConcurrency() async throws {
        let fractionalStr = "2026-12-10T10:30:00.500Z"
        let basicStr = "2026-12-10T10:30:00Z"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFrac = try #require(freshFrac.date(from: fractionalStr))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasic = try #require(freshBasic.date(from: basicStr))

        var peersJSON: [String] = []
        peersJSON.reserveCapacity(120)
        for i in 0..<120 {
            let lastSeenField: String
            switch i % 3 {
            case 0: lastSeenField = "\"LastSeen\": \"\(fractionalStr)\""
            case 1: lastSeenField = "\"LastSeen\": \"\(basicStr)\""
            default: lastSeenField = "\"LastSeen\": \"invalid\""
            }
            peersJSON.append(
                """
                {
                  "ID": "emb-\(i)",
                  "HostName": "node-\(String(format: "%03d", i))",
                  "DNSName": "node-\(String(format: "%03d", i)).tail2f2fd0.ts.net.",
                  "TailscaleIPs": ["100.114.0.\(i + 1)"],
                  "OS": "linux",
                  "Online": true,
                  "Active": false,
                  \(lastSeenField)
                }
                """)
        }

        let embeddedJSON = """
            {
              "enabled": true,
              "backendState": "Running",
              "tailnetName": "my-tailnet",
              "magicDNSSuffix": "tail2f2fd0.ts.net",
              "peers": [\(peersJSON.joined(separator: ","))]
            }
            """
        let embeddedData = Data(embeddedJSON.utf8)

        let clock = ContinuousClock()
        var firstSnap: TailscaleStatusSnapshot?
        let elapsed = clock.measure {
            firstSnap = TailscaleService.parseEmbeddedStatusJSON(
                embeddedData,
                helperPath: "/tmp/gotoo-tsnet",
                socketPath: "/tmp/gotoo-ts.sock"
            )
        }
        let snap = try #require(firstSnap)
        #expect(snap.peers.count == 120)
        #expect(snap.peers[0].lastSeen == expectedFrac)
        #expect(snap.peers[1].lastSeen == expectedBasic)
        #expect(snap.peers[2].lastSeen == nil)
        #expect(snap.peers.compactMap(\.lastSeen).count == 80)
        #expect(elapsed < .seconds(2), "120-peer embedded status parse took \(elapsed)")

        let concurrentOK = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    let parsed = TailscaleService.parseEmbeddedStatusJSON(
                        embeddedData,
                        helperPath: "/tmp/gotoo-tsnet",
                        socketPath: "/tmp/gotoo-ts.sock"
                    )
                    return parsed.peers.count == 120
                        && parsed.peers[0].lastSeen == expectedFrac
                        && parsed.peers[1].lastSeen == expectedBasic
                        && parsed.peers[2].lastSeen == nil
                        && parsed.peers.compactMap(\.lastSeen).count == 80
                }
            }
            var ok = true
            for await result in group {
                ok = ok && result
            }
            return ok
        }
        #expect(concurrentOK)
    }

    @Test("TailscaleService validates authURL schemes across validator, CLI status, embedded status, and SettingsStore import warnings")
    func tailscaleAuthURLSchemeValidationAndControlURLImportWarning() {
        // 1. Direct validator checks
        #expect(TailscaleService.validatedAuthURL("https://login.tailscale.com/a/abc123")?.absoluteString == "https://login.tailscale.com/a/abc123")
        #expect(TailscaleService.validatedAuthURL("  HTTPS://login.tailscale.com/a/abc123  ")?.absoluteString == "HTTPS://login.tailscale.com/a/abc123")

        // Plaintext http:// is only allowed when allowedControlURL explicitly uses http:// with a host
        #expect(TailscaleService.validatedAuthURL("http://headscale.local:8080/register/abc") == nil)
        #expect(TailscaleService.validatedAuthURL("http://headscale.local:8080/register/abc", allowedControlURL: "https://headscale.example.com") == nil)
        #expect(TailscaleService.validatedAuthURL("http://headscale.local:8080/register/abc", allowedControlURL: "http://") == nil)
        #expect(
            TailscaleService.validatedAuthURL(
                "http://headscale.local:8080/register/abc",
                allowedControlURL: "http://headscale.local:8080"
            )?.absoluteString == "http://headscale.local:8080/register/abc"
        )
        #expect(
            TailscaleService.validatedAuthURL(
                "HTTP://headscale.local:8080/register/abc",
                allowedControlURL: "HTTP://headscale.local:8080"
            )?.absoluteString == "HTTP://headscale.local:8080/register/abc"
        )

        // Dangerous schemes and missing hosts are always rejected
        let rejectedURLs = [
            "file:///Applications/Calculator.app",
            "smb://evil.example/share",
            "javascript:alert(1)",
            "gotoo://open?path=/etc/passwd",
            "https:///path/without/host",
            "https://",
            "http:///path/without/host",
            "   ",
        ]
        for raw in rejectedURLs {
            #expect(TailscaleService.validatedAuthURL(raw) == nil)
            #expect(TailscaleService.validatedAuthURL(raw, allowedControlURL: "http://headscale.local:8080") == nil)
        }

        // 2. parseStatusJSON strips unsafe AuthURL values and preserves valid https:// URLs
        let cliValidJSON = #"{"BackendState":"NeedsLogin","AuthURL":"https://login.tailscale.com/a/cli123","Peer":null}"#
        #expect(TailscaleService.parseStatusJSON(Data(cliValidJSON.utf8)).authURL == "https://login.tailscale.com/a/cli123")

        for unsafeRaw in ["file:///etc/passwd", "smb://evil.example/share", "javascript:alert(1)", "http://headscale.local:8080/login"] {
            let cliUnsafeJSON = #"{"BackendState":"NeedsLogin","AuthURL":"\#(unsafeRaw)","Peer":null}"#
            #expect(TailscaleService.parseStatusJSON(Data(cliUnsafeJSON.utf8)).authURL == nil)
        }

        // 3. parseEmbeddedStatusJSON respects controlURL when validating authURL
        let embeddedUnsafeJSON = """
            {
              "enabled": true,
              "backendState": "NeedsLogin",
              "authURL": "file:///Applications/Calculator.app",
              "controlURL": "http://headscale.local:8080",
              "peers": []
            }
            """
        #expect(
            TailscaleService.parseEmbeddedStatusJSON(
                Data(embeddedUnsafeJSON.utf8),
                helperPath: "/tmp/h",
                socketPath: "/tmp/s"
            ).authURL == nil
        )

        let embeddedHTTPDisallowedJSON = """
            {
              "enabled": true,
              "backendState": "NeedsLogin",
              "authURL": "http://headscale.local:8080/register/1",
              "controlURL": "https://headscale.example.com",
              "peers": []
            }
            """
        #expect(
            TailscaleService.parseEmbeddedStatusJSON(
                Data(embeddedHTTPDisallowedJSON.utf8),
                helperPath: "/tmp/h",
                socketPath: "/tmp/s"
            ).authURL == nil
        )

        let embeddedHTTPAllowedJSON = """
            {
              "enabled": true,
              "backendState": "NeedsLogin",
              "authURL": "http://headscale.local:8080/register/1",
              "controlURL": "http://headscale.local:8080",
              "peers": []
            }
            """
        #expect(
            TailscaleService.parseEmbeddedStatusJSON(
                Data(embeddedHTTPAllowedJSON.utf8),
                helperPath: "/tmp/h",
                socketPath: "/tmp/s"
            ).authURL == "http://headscale.local:8080/register/1"
        )

        // 4. SettingsStore trims and surfaces imported tailscaleEmbeddedControlURL
        var imported = UserSettings()
        imported.tailscaleEmbeddedControlURL = "  http://headscale.local:8080  "
        let sanitized = SettingsStore.sanitizeImportedSettings(imported)
        #expect(sanitized.tailscaleEmbeddedControlURL == "http://headscale.local:8080")

        let warnings = SettingsStore.sensitiveImportDescriptions(for: sanitized)
        #expect(warnings.contains(where: { $0.contains("http://headscale.local:8080") }))
    }

    @Test("NetworkService configures WebDAV proxy credentials and scopes 407 challenges to the local proxy")
    func webDAVProxyAuthenticationConfigAndPolicy() throws {
        let route = TailscaleDialRoute(
            helperPath: "/tmp/gotoo-tsnet",
            socketPath: "/tmp/gotoo-ts.sock",
            httpProxyHost: "127.0.0.1",
            httpProxyPort: 51235,
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 51234,
            proxyUsername: "session-user-01",
            proxyPassword: "session-token-secret"
        )
        let cfg = NetworkService.makeWebDAVConfiguration(tailscaleRoute: route, timeoutInterval: 30)
        let proxyDict = try #require(cfg.connectionProxyDictionary)
        #expect(proxyDict[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1")
        #expect(proxyDict[kCFNetworkProxiesHTTPPort as String] as? Int == 51235)
        #expect(proxyDict[kCFProxyUsernameKey as String] as? String == "session-user-01")
        #expect(proxyDict[kCFProxyPasswordKey as String] as? String == "session-token-secret")

        let noCredRoute = TailscaleDialRoute(
            helperPath: "/tmp/gotoo-tsnet",
            socketPath: "/tmp/gotoo-ts.sock",
            httpProxyHost: "127.0.0.1",
            httpProxyPort: 51235
        )
        let noCredCfg = NetworkService.makeWebDAVConfiguration(tailscaleRoute: noCredRoute, timeoutInterval: 30)
        let noCredDict = try #require(noCredCfg.connectionProxyDictionary)
        #expect(noCredDict[kCFProxyUsernameKey as String] == nil)
        #expect(noCredDict[kCFProxyPasswordKey as String] == nil)

        let policy = WebDAVSessionPolicy(host: "100.64.0.12", allowInsecureTLS: false, tailscaleRoute: route)

        let proxyMatch = policy.proxyAuthenticationResponse(
            isProxy: true,
            host: "127.0.0.1",
            port: 51235,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            previousFailureCount: 0
        )
        #expect(proxyMatch?.0 == .useCredential)
        #expect(proxyMatch?.1?.user == "session-user-01")
        #expect(proxyMatch?.1?.password == "session-token-secret")
        #expect(proxyMatch?.1?.persistence == URLCredential.Persistence.none)

        // Never send proxy credentials to a target WebDAV origin server.
        let originChallenge = policy.proxyAuthenticationResponse(
            isProxy: false,
            host: "127.0.0.1",
            port: 51235,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            previousFailureCount: 0
        )
        #expect(originChallenge == nil)

        // Never send proxy credentials to a different proxy host or port.
        let wrongProxyPort = policy.proxyAuthenticationResponse(
            isProxy: true,
            host: "127.0.0.1",
            port: 59999,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            previousFailureCount: 0
        )
        #expect(wrongProxyPort == nil)

        // Cancel after a rejected attempt to avoid infinite 407 retry loops.
        let retryChallenge = policy.proxyAuthenticationResponse(
            isProxy: true,
            host: "127.0.0.1",
            port: 51235,
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            previousFailureCount: 1
        )
        #expect(retryChallenge?.0 == .cancelAuthenticationChallenge)
        #expect(retryChallenge?.1 == nil)
    }

    @Test("TailscaleEmbeddedManager restricts helper discovery to trusted bundle paths and validates executable regular files")
    func embeddedTailscaleHelperPathDiscoveryAndValidation() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("gotoo-tsnet-discovery-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func makeExecutable(at url: URL, contents: String = "#!/bin/sh\nexit 0\n") throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let bundleURL = root.appendingPathComponent("Gotoo.app", isDirectory: true)
        let bundleHelpersDir = bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let bundleExecutableURL = bundleURL.appendingPathComponent("Contents/MacOS/Gotoo")
        let installedHelpersDir = root.appendingPathComponent("Applications/Gotoo.app/Contents/Helpers", isDirectory: true)
        let cwdDir = root.appendingPathComponent("workspace", isDirectory: true)
        let cwdHelper = cwdDir.appendingPathComponent(".build/gotoo-tsnet")

        try makeExecutable(at: cwdHelper)

        // 1. Release configuration (allowDebugCurrentDirectoryFallback == false) never uses CWD .build/gotoo-tsnet
        let releaseDiscoveryWithoutBundle = TailscaleEmbeddedManager.discoverHelperBinaryPath(
            bundleURL: bundleURL,
            executableURL: bundleExecutableURL,
            installedAppHelpersDirectoryURL: installedHelpersDir,
            currentDirectoryURL: cwdDir,
            allowDebugCurrentDirectoryFallback: false
        )
        #expect(releaseDiscoveryWithoutBundle == nil)

        // 2. Debug configuration allows CWD .build/gotoo-tsnet only as a last fallback after installed app Helpers
        let debugFallbackPath = TailscaleEmbeddedManager.discoverHelperBinaryPath(
            bundleURL: bundleURL,
            executableURL: bundleExecutableURL,
            installedAppHelpersDirectoryURL: installedHelpersDir,
            currentDirectoryURL: cwdDir,
            allowDebugCurrentDirectoryFallback: true
        )
        #expect(debugFallbackPath == cwdHelper.resolvingSymlinksInPath().standardizedFileURL.path)

        let installedHelper = installedHelpersDir.appendingPathComponent("gotoo-tsnet")
        try makeExecutable(at: installedHelper)
        let debugPrefersInstalledPath = TailscaleEmbeddedManager.discoverHelperBinaryPath(
            bundleURL: bundleURL,
            executableURL: bundleExecutableURL,
            installedAppHelpersDirectoryURL: installedHelpersDir,
            currentDirectoryURL: cwdDir,
            allowDebugCurrentDirectoryFallback: true
        )
        #expect(debugPrefersInstalledPath == installedHelper.resolvingSymlinksInPath().standardizedFileURL.path)

        // 3. Reject directory, non-executable file, broken symlink, escaping symlink, and symlinked Helpers dir
        let bundleHelper = bundleHelpersDir.appendingPathComponent("gotoo-tsnet")
        try fm.createDirectory(at: bundleHelper, withIntermediateDirectories: true)
        #expect(TailscaleEmbeddedManager.validateHelperBinaryPath(bundleHelper.path, trustedDirectoryURL: bundleHelpersDir) == nil)
        try fm.removeItem(at: bundleHelper)

        try Data("#!/bin/sh\n".utf8).write(to: bundleHelper)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bundleHelper.path)
        #expect(TailscaleEmbeddedManager.validateHelperBinaryPath(bundleHelper.path, trustedDirectoryURL: bundleHelpersDir) == nil)
        try fm.removeItem(at: bundleHelper)

        let brokenTarget = root.appendingPathComponent("does-not-exist")
        try fm.createSymbolicLink(at: bundleHelper, withDestinationURL: brokenTarget)
        #expect(TailscaleEmbeddedManager.validateHelperBinaryPath(bundleHelper.path, trustedDirectoryURL: bundleHelpersDir) == nil)
        try fm.removeItem(at: bundleHelper)

        let outsideHelper = root.appendingPathComponent("outside/gotoo-tsnet")
        try makeExecutable(at: outsideHelper)
        try fm.createSymbolicLink(at: bundleHelper, withDestinationURL: outsideHelper)
        #expect(TailscaleEmbeddedManager.validateHelperBinaryPath(bundleHelper.path, trustedDirectoryURL: bundleHelpersDir) == nil)
        try fm.removeItem(at: bundleHelper)

        let symlinkedHelpersDir = root.appendingPathComponent("SymlinkBundle.app/Contents/Helpers", isDirectory: true)
        try fm.createDirectory(at: symlinkedHelpersDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkedHelpersDir, withDestinationURL: outsideHelper.deletingLastPathComponent())
        let helperViaSymlinkedDir = symlinkedHelpersDir.appendingPathComponent("gotoo-tsnet")
        #expect(TailscaleEmbeddedManager.validateHelperBinaryPath(helperViaSymlinkedDir.path, trustedDirectoryURL: symlinkedHelpersDir) == nil)

        // 4. Valid regular executable inside bundle Contents/Helpers is accepted and takes priority over installed app
        try makeExecutable(at: bundleHelper)
        let validatedBundlePath = TailscaleEmbeddedManager.validateHelperBinaryPath(bundleHelper.path, trustedDirectoryURL: bundleHelpersDir)
        let canonicalBundleHelper = bundleHelper.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(validatedBundlePath == canonicalBundleHelper)

        let discoveredBundlePath = TailscaleEmbeddedManager.discoverHelperBinaryPath(
            bundleURL: bundleURL,
            executableURL: bundleExecutableURL,
            installedAppHelpersDirectoryURL: installedHelpersDir,
            currentDirectoryURL: cwdDir,
            allowDebugCurrentDirectoryFallback: false
        )
        #expect(discoveredBundlePath == canonicalBundleHelper)

        // 5. Defense-in-depth: ensureDaemonStarted rejects an untrusted path before spawning Process
        let markerFile = root.appendingPathComponent("untrusted-ran.marker")
        let untrustedHelper = root.appendingPathComponent("untrusted/gotoo-tsnet")
        try makeExecutable(at: untrustedHelper, contents: "#!/bin/sh\ntouch '\(markerFile.path)'\nexit 0\n")
        let manager = TailscaleEmbeddedManager(stateRootURL: root.appendingPathComponent("state", isDirectory: true))
        let launchErr = await manager.ensureDaemonStarted(helperPath: untrustedHelper.path)
        #expect(launchErr != nil)
        #expect(!fm.fileExists(atPath: markerFile.path))
    }
}
