import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Remote Servers, Local Identity & Embedded Tailscale")
struct RemoteAndTailscaleTests {

    @Test("LocalHostIdentity distinguishes loopback, local hostnames, local NIC IPs, Tailscale self, colocated companion services, and remote hosts")
    func localVsRemoteClassification() {
        let identity = LocalMachineIdentitySnapshot(
            hostNames: ["localhost", "henri3mbp", "henri3mbp.local", "henris-macbook"],
            localDNSLabel: "henri3mbp",
            interfaceIPs: ["127.0.0.1", "::1", "192.168.1.8", "100.118.55.110", "fd7a:115c:a1e0::8d01:37d5"],
            tailscaleSelfIDs: ["self-node-1"],
            tailscaleSelfHostNames: ["henri3mbp"],
            tailscaleSelfDNSNames: ["henri3mbp.tail2f2fd0.ts.net"],
            tailscaleSelfIPs: ["100.118.55.110", "fd7a:115c:a1e0::8d01:37d5"],
            magicDNSSuffix: "tail2f2fd0.ts.net"
        )

        // 1. Loopback & local hostnames & NIC IPs & Tailscale Self
        #expect(identity.classifyHost("localhost").isLocal)
        #expect(identity.classifyHost("127.0.0.1").isLocal)
        #expect(identity.classifyHost("[::1]").isLocal)
        #expect(identity.classifyHost("Henri3MBP.local").isLocal)
        #expect(identity.classifyHost("192.168.1.8").isLocal)
        #expect(identity.classifyHost("100.118.55.110") == .local(.tailscaleSelf))
        #expect(identity.classifyHost("henri3mbp.tail2f2fd0.ts.net.") == .local(.tailscaleSelf))

        // 2. Co-located companion Tailscale services on the same Mac (e.g. Rex / Gotoo embedded tsnet)
        #expect(identity.classifyHost("henri3mbp-rex.tail2f2fd0.ts.net").isLocal)
        #expect(identity.classifyHost("henri3mbp-gotoo.tail2f2fd0.ts.net").isLocal)

        // 3. SSH port-forwarding tunnel on non-standard port & ProxyJump stay remote
        #expect(identity.classifyHost("localhost", port: 2222, defaultStandardPort: 22) == .remote)
        #expect(identity.classifyHost("100.118.55.110", port: 22, defaultStandardPort: 22, proxyJump: "bastion") == .remote)

        // 4. TailscaleNode classification
        let selfPeer = TailscaleNode(
            id: "self-node-1",
            hostName: "Henri3MBP",
            dnsName: "henri3mbp.tail2f2fd0.ts.net",
            ipv4: "100.118.55.110",
            ipv6: "fd7a:115c:a1e0::8d01:37d5",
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
            hostName: "henri3mbp-rex",
            dnsName: "henri3mbp-rex.tail2f2fd0.ts.net",
            ipv4: "100.106.170.50",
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
            hostName: "Henri's Studio",
            dnsName: "henris-studio.tail2f2fd0.ts.net",
            ipv4: "100.114.12.67",
            ipv6: nil,
            os: "macOS",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil,
            curAddr: "183.23.108.105:28856"
        )
        #expect(identity.classify(tailscaleNode: remoteStudio) == .remote)

        let remoteStudioRex = TailscaleNode(
            id: "nYzz3q1zQk11CNTRL",
            hostName: "henris-studio-rex",
            dnsName: "henris-studio-rex.tail2f2fd0.ts.net",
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
          "hostname": "henri3mbp-gotoo",
          "controlURL": "https://headscale.example.com",
          "outboundEnabled": true,
          "socksAddr": "127.0.0.1:51234",
          "httpProxyAddr": "127.0.0.1:51235",
          "tailnetName": "my-tailnet",
          "magicDNSSuffix": "tail2f2fd0.ts.net",
          "self": {
            "ID": "self-1",
            "HostName": "henri3mbp-gotoo",
            "DNSName": "henri3mbp-gotoo.tail2f2fd0.ts.net.",
            "TailscaleIPs": ["100.100.10.1"],
            "OS": "macOS",
            "Online": true,
            "Active": true
          },
          "peers": [
            {
              "ID": "p1",
              "HostName": "prod-box",
              "DNSName": "prod-box.tail2f2fd0.ts.net.",
              "TailscaleIPs": ["100.114.12.67"],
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

        let route = TailscaleService.resolveDialRoute(forHost: "100.114.12.67", snapshot: snap)
        #expect(route != nil)
        #expect(route?.httpProxyHost == "127.0.0.1")
        #expect(route?.httpProxyPort == 51235)
        #expect(route?.socksProxyPort == 51234)
        #expect(route?.openSSHProxyCommand.contains("dial --socket") == true)

        #expect(TailscaleService.resolveDialRoute(forHost: "prod-box.tail2f2fd0.ts.net", snapshot: snap) != nil)
        #expect(TailscaleService.resolveDialRoute(forHost: "192.168.1.50", snapshot: snap) == nil)
        #expect(TailscaleService.resolveDialRoute(forHost: "100.130.0.1", snapshot: snap) == nil) // outside 100.64.0.0/10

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
            host: "henris-studio.tail2f2fd0.ts.net",
            port: 22,
            username: "henri",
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
        #expect(tsSpec.arguments == ["ssh", "henri@henris-studio.tail2f2fd0.ts.net"]) // "~" must not produce broken `cd '~'`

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
        let sftpCfg = ServerConnectionConfig(name: "Box", kind: .sftp, host: "100.114.12.67", port: 22, username: "alice", basePath: "~")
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
               btn.bezelStyle == .rounded || btn.bezelStyle == .recessed {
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
        #expect(texts.contains("当前服务状态"))
        #expect(texts.contains("启用内置 Tailscale 服务"))
        #expect(texts.contains("控制服务器 URL"))
        #expect(texts.contains("Auth Key 免密注册"))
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
}
