import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Terminal Enhanced (Autocomplete Memory, Tailscale, SSH)")
struct TerminalEnhancedTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GotooTermEnhanced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. TailscaleService JSON 解析与节点排序

    @Test("TailscaleService.parseStatusJSON decodes Running state, peers sorting, SSH capability, and edge states")
    func tailscaleStatusParsing() {
        let json = """
            {
              "BackendState": "Running",
              "MagicDNSSuffix": "tailnet-abc.ts.net.",
              "CurrentTailnet": { "Name": "my-tailnet" },
              "Self": {
                "ID": "self-1",
                "HostName": "macbook-pro",
                "DNSName": "macbook-pro.tailnet-abc.ts.net.",
                "TailscaleIPs": ["100.64.0.1", "fd7a::1"],
                "OS": "macOS",
                "Online": true,
                "Active": true
              },
              "Peer": {
                "node-offline": {
                  "ID": "n-off",
                  "HostName": "archive-nas",
                  "DNSName": "archive-nas.tailnet-abc.ts.net.",
                  "TailscaleIPs": ["100.64.0.99"],
                  "OS": "linux",
                  "Online": false,
                  "Active": false
                },
                "node-gpu": {
                  "ID": "n-gpu",
                  "HostName": "prod-gpu-01",
                  "DNSName": "prod-gpu-01.tailnet-abc.ts.net.",
                  "TailscaleIPs": ["100.64.0.20", "fd7a::20"],
                  "OS": "linux",
                  "Online": true,
                  "Active": true,
                  "SSHHostKeys": ["ssh-ed25519 AAAA..."],
                  "LastSeen": "2026-12-10T10:30:00Z"
                },
                "node-dev": {
                  "ID": "n-dev",
                  "HostName": "dev-box",
                  "DNSName": "",
                  "TailscaleIPs": ["100.64.0.12"],
                  "OS": "linux",
                  "Online": true,
                  "Active": false
                }
              }
            }
            """

        let snap = TailscaleService.parseStatusJSON(Data(json.utf8), cliPath: "/usr/local/bin/tailscale")
        #expect(snap.state == .running)
        #expect(snap.tailnetName == "my-tailnet")
        #expect(snap.magicDNSSuffix == "tailnet-abc.ts.net")
        #expect(snap.selfNode?.hostName == "macbook-pro")
        #expect(snap.peers.count == 3)

        // 排序：在线+活跃 -> 在线非活跃 -> 离线
        #expect(snap.peers[0].hostName == "prod-gpu-01")
        #expect(snap.peers[0].supportsTailscaleSSH == true)
        #expect(snap.peers[0].dnsName == "prod-gpu-01.tailnet-abc.ts.net")
        #expect(snap.peers[0].preferredConnectHost == "prod-gpu-01.tailnet-abc.ts.net")
        #expect(snap.peers[0].ipv4 == "100.64.0.20")
        #expect(snap.peers[0].ipv6 == "fd7a::20")
        #expect(snap.peers[0].lastSeen != nil)

        #expect(snap.peers[1].hostName == "dev-box")
        #expect(snap.peers[1].supportsTailscaleSSH == false)
        #expect(snap.peers[1].preferredConnectHost == "100.64.0.12")

        #expect(snap.peers[2].hostName == "archive-nas")
        #expect(snap.peers[2].isOnline == false)
        #expect(snap.onlinePeers.count == 2)

        // NeedsLogin + Peer: null
        let loginJSON = #"{"BackendState":"NeedsLogin","Peer":null}"#
        let loginSnap = TailscaleService.parseStatusJSON(Data(loginJSON.utf8))
        #expect(loginSnap.state == .needsLogin)
        #expect(loginSnap.peers.isEmpty)

        // Stopped
        let stoppedJSON = #"{"BackendState":"Stopped"}"#
        #expect(TailscaleService.parseStatusJSON(Data(stoppedJSON.utf8)).state == .stopped)

        // Invalid JSON
        let badSnap = TailscaleService.parseStatusJSON(Data("not-json".utf8))
        if case .error = badSnap.state {} else { Issue.record("Expected error state on invalid JSON") }
    }

    // MARK: - 2. SSHConfigParser & SSHConnectionService 安全校验

    @Test("SSHConfigParser parses aliases, quotes, equals syntax, Match blocks, and recursive Include")
    func sshConfigParsingAndIncludes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let confD = dir.appendingPathComponent("conf.d", isDirectory: true)
        try FileManager.default.createDirectory(at: confD, withIntermediateDirectories: true)
        let extraConf = """
            Host staging
                HostName 10.0.2.50
                User deploy
                Port=2222
                IdentityFile "~/.ssh/id_staging"
            """
        try extraConf.write(to: confD.appendingPathComponent("work.conf"), atomically: true, encoding: .utf8)

        let mainConfig = """
            # Global comment
            Include conf.d/*.conf

            Host prod prod-alias *.ignored !excluded
                HostName 192.168.10.20 # inline comment
                User ubuntu
                Port 2200
                ProxyJump bastion
                ForwardAgent yes

            Match host *.internal
                User match-should-not-bleed

            Host *
                ServerAliveInterval 60
            """

        let entries = SSHConfigParser.parse(content: mainConfig, baseDirectory: dir)
        #expect(entries.count == 3)  // staging, prod, prod-alias

        let staging = try #require(entries.first(where: { $0.alias == "staging" }))
        #expect(staging.hostName == "10.0.2.50")
        #expect(staging.user == "deploy")
        #expect(staging.port == 2222)
        #expect(staging.identityFile?.hasSuffix("/.ssh/id_staging") == true)

        let prod = try #require(entries.first(where: { $0.alias == "prod" }))
        #expect(prod.hostName == "192.168.10.20")
        #expect(prod.user == "ubuntu")
        #expect(prod.port == 2200)
        #expect(prod.proxyJump == "bastion")
        #expect(prod.forwardAgent == true)

        let prodAlias = try #require(entries.first(where: { $0.alias == "prod-alias" }))
        #expect(prodAlias.hostName == "192.168.10.20")
    }

    @Test("SSHConnectionService builds valid OpenSSH/Tailscale specs and blocks argument injection")
    func sshLaunchSpecAndInjectionGuard() {
        // 1. parseQuickConnectSpec
        let p1 = SSHConnectionService.parseQuickConnectSpec("ssh://alice@example.com:2222")
        #expect(p1?.username == "alice")
        #expect(p1?.host == "example.com")
        #expect(p1?.port == 2222)

        let p2 = SSHConnectionService.parseQuickConnectSpec("[::1]:2202")
        #expect(p2?.host == "::1")
        #expect(p2?.port == 2202)

        // 2. SavedServer OpenSSH spec
        let srv = ServerConnectionConfig(
            name: "Prod",
            kind: .ssh,
            host: "prod.example.com",
            port: 2222,
            username: "deploy",
            basePath: "/srv/app",
            sshIdentityFile: "~/.ssh/id_ed25519",
            proxyJump: "jump@bastion"
        )
        let res = SSHConnectionService.buildLaunchSpec(for: .savedServer(srv), initialRemotePath: "/srv/app")
        guard case .success(let spec) = res else {
            Issue.record("Expected valid SSH spec")
            return
        }
        #expect(spec.executable == "/usr/bin/ssh")
        #expect(spec.arguments.contains("-p"))
        #expect(spec.arguments.contains("2222"))
        #expect(spec.arguments.contains("-J"))
        #expect(spec.arguments.contains("jump@bastion"))
        #expect(spec.arguments.contains("IdentitiesOnly=yes"))
        #expect(spec.arguments.contains("--"))
        #expect(spec.arguments.contains("deploy@prod.example.com"))
        #expect(spec.sftpConfig?.kind == .sftp)

        // 3. Tailscale SSH spec
        let tsNode = TailscaleNode(
            id: "n1",
            hostName: "gpu-box",
            dnsName: "gpu-box.ts.net",
            ipv4: "100.64.0.8",
            ipv6: nil,
            os: "linux",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: true,
            tags: [],
            lastSeen: nil
        )
        let tsRes = SSHConnectionService.buildLaunchSpec(
            for: .tailscaleNode(tsNode, username: "ubuntu", useTailscaleSSH: true),
            tailscaleCLIPath: "/usr/local/bin/tailscale"
        )
        guard case .success(let tsSpec) = tsRes else {
            Issue.record("Expected Tailscale SSH spec")
            return
        }
        #expect(tsSpec.executable == "/usr/local/bin/tailscale")
        #expect(tsSpec.badgeText == "TS-SSH")
        #expect(tsSpec.arguments == ["ssh", "ubuntu@gpu-box.ts.net"])

        // 4. 注入防御
        let badHosts = ["-oProxyCommand=calc", "bad host", "host\nrm -rf /", ""]
        for bad in badHosts {
            let badTarget = SSHLaunchTarget.quickConnect(host: bad, port: 22, username: "user", identityFile: nil, proxyJump: nil, remotePath: nil)
            if case .success = SSHConnectionService.buildLaunchSpec(for: badTarget) {
                Issue.record("Expected injection host '\(bad)' to be rejected")
            }
        }
        let badPortTarget = SSHLaunchTarget.quickConnect(host: "ok.host", port: 70000, username: "user", identityFile: nil, proxyJump: nil, remotePath: nil)
        if case .success = SSHConnectionService.buildLaunchSpec(for: badPortTarget) {
            Issue.record("Expected out-of-range port to be rejected")
        }
    }

    // MARK: - 3. TerminalCommandMemoryStore & TerminalInputLineTracker

    @Test("TerminalCommandMemoryStore parses zsh/bash/fish history, filters secrets, and ranks by scope + frecency")
    func commandMemoryParsingSecurityAndRanking() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Zsh history（含 extended timestamp、续行和 metafy 0x83 + (char ^ 0x20)）
        // 'a' (0x61) metafied => 0x83, 0x41
        var zshData = Data(": 1700000100:0;git status\n".utf8)
        zshData.append(contentsOf: Data(": 1700000200:2;echo ".utf8))
        zshData.append(contentsOf: [0x83, 0x41, 0x0a])  // echoes "echo a"
        zshData.append(contentsOf: Data(": 1700000300:0;docker compose \\\nup -d\n".utf8))
        let zshParsed = TerminalCommandMemoryStore.parseZshHistory(data: zshData)
        #expect(zshParsed.count == 3)
        #expect(zshParsed[0].command == "git status")
        #expect(zshParsed[0].timestamp != nil)
        #expect(zshParsed[1].command == "echo a")
        #expect(zshParsed[2].command == "docker compose  up -d")

        // 2. Bash history
        let bashText = "#1700000500\nls -la\n#not-a-timestamp\npwd\n"
        let bashParsed = TerminalCommandMemoryStore.parseBashHistory(text: bashText)
        #expect(bashParsed.count == 3)
        #expect(bashParsed[0].command == "ls -la")
        #expect(bashParsed[0].timestamp != nil)
        #expect(bashParsed[1].command == "#not-a-timestamp")
        #expect(bashParsed[2].command == "pwd")

        // 3. Fish history
        let fishText = """
            - cmd: swift test --filter Foo
              when: 1700000800
            - cmd: echo hello\\nworld
              when: 1700000900
            """
        let fishParsed = TerminalCommandMemoryStore.parseFishHistory(text: fishText)
        #expect(fishParsed.count == 2)
        #expect(fishParsed[0].command == "swift test --filter Foo")
        #expect(fishParsed[1].command == "echo hello world")

        // 4. 敏感命令过滤
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: " git status") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "export API_KEY=123456") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "curl -H 'Authorization: Bearer secretToken1234' https://x") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "echo ghp_1234567890abcdef123456") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "mysql -u root -pMySecretPass") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "swift build -c release") == true)

        // 5. Frecency + Scope 排名 & 模糊查询 & 持久化往返
        let storeURL = dir.appendingPathComponent("memory.json")
        let store = TerminalCommandMemoryStore(storageURL: storeURL)
        let now = Date()
        store.record(command: "swift test --filter Other", scopeKey: "global", now: now.addingTimeInterval(-60))
        store.record(command: "swift test --filter Other", scopeKey: "global", now: now.addingTimeInterval(-60))
        store.record(command: "swift test --filter TerminalEnhancedTests", scopeKey: "local:/work/gotoo", now: now)
        store.record(command: "docker ps -a", scopeKey: "ssh:prod:22", now: now)

        let prefixHits = store.prefixSuggestions(for: "swift ", scopeKey: "local:/work/gotoo", limit: 5, now: now)
        #expect(prefixHits.first?.command == "swift test --filter TerminalEnhancedTests")
        #expect(prefixHits.first?.ghostSuffix == "test --filter TerminalEnhancedTests")
        #expect(prefixHits.first?.scopeMatched == true)

        let fuzzyHits = store.fuzzySearch(query: "sw enh", scopeKey: nil, limit: 10, now: now)
        #expect(fuzzyHits.first?.command == "swift test --filter TerminalEnhancedTests")
        #expect(!(fuzzyHits.first?.matchedRanges.isEmpty ?? true))

        store.saveSynchronously()
        let reloaded = TerminalCommandMemoryStore(storageURL: storeURL)
        reloaded.loadSynchronously(importShellHistory: false)
        #expect(reloaded.recordCount == 3)

        reloaded.delete(command: "docker ps -a", scopeKey: "ssh:prod:22")
        #expect(reloaded.recordCount == 2)
    }

    @Test("TerminalInputLineTracker tracks editing, word chunks, and suppresses password prompt lines")
    func inputLineTrackerAndSensitivePrompts() {
        #expect(TerminalInputLineTracker.isSensitivePromptLine("ubuntu@prod's password:") == true)
        #expect(TerminalInputLineTracker.isSensitivePromptLine("[sudo] password for tester:") == true)
        #expect(TerminalInputLineTracker.isSensitivePromptLine("Enter passphrase for key '/Users/x/.ssh/id_ed25519':") == true)
        #expect(TerminalInputLineTracker.isSensitivePromptLine("tester@mac ~/Gotoo %") == false)

        #expect(TerminalInputLineTracker.nextWordChunk(from: " commit -m 'feat'") == " commit")
        #expect(TerminalInputLineTracker.nextWordChunk(from: "Sources/GotooCore/AppState.swift") == "Sources/")

        var tracker = TerminalInputLineTracker()
        tracker.insertText("git comit", currentPromptLine: "% ")
        tracker.handleControl(.deleteWordBackward)
        tracker.insertText("commit --amend", currentPromptLine: "% ")
        #expect(tracker.lineBuffer == "git commit --amend")
        let committed = tracker.commitLine(currentPromptLine: "% ")
        #expect(committed == "git commit --amend")

        // 密码提示下输入必须被抑制
        tracker.insertText("my-secret-pw", currentPromptLine: "Password:")
        #expect(tracker.canShowSuggestions == false)
        #expect(tracker.commitLine(currentPromptLine: "Password:") == nil)
    }

    // MARK: - 4. 向后兼容性解码

    @Test("Legacy UserSettings and ServerConnectionConfig decode cleanly without new fields")
    func legacySettingsAndServerDecoding() throws {
        let legacyServerJSON = """
            {
              "name": "Legacy SFTP",
              "kind": "SFTP",
              "host": "files.example.com",
              "port": 22,
              "username": "alice",
              "basePath": "/home/alice",
              "useTLS": false
            }
            """
        let srv = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyServerJSON.utf8))
        #expect(srv.proxyJump == nil)
        #expect(srv.useTailscaleSSH == false)

        let legacySettingsJSON = #"{"themePreset":"北境蓝灰","showHiddenFiles":true}"#
        let settings = try JSONDecoder().decode(UserSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(settings.embeddedTerminalAutocompleteEnabled == true)
        #expect(settings.embeddedTerminalShowSuggestionPopup == true)
        #expect(settings.embeddedTerminalImportShellHistory == true)
        #expect(settings.showTailscaleInSidebar == true)
        #expect(settings.showSSHConfigHosts == true)
        #expect(settings.sshDefaultUsername == "")
    }

    // MARK: - 5. PTY startProcess & EmbeddedTerminalPanelView 多标签生命周期

    @Test("TerminalPTYSession.startProcess runs standalone binary and EmbeddedTerminalPanelView manages multiple tabs")
    @MainActor
    func ptyStartProcessAndMultiSessionTabs() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            var text = ""
            var exitCode: Int32?
            func append(_ d: Data) {
                lock.withLock { text += String(data: d, encoding: .utf8) ?? "" }
            }
            func markExit(_ c: Int32) {
                lock.withLock { exitCode = c }
            }
            func snapshot() -> (String, Int32?) {
                lock.withLock { (text, exitCode) }
            }
        }

        let box = OutputBox()
        let pty = TerminalPTYSession()
        pty.onOutput = { box.append($0) }
        pty.onExit = { box.markExit($0) }

        try pty.startProcess(
            executable: "/bin/echo",
            arguments: ["gotoo-pty-process-ok"],
            workingDirectory: dir,
            cols: 80,
            rows: 24
        )
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            let snap = box.snapshot()
            if snap.0.contains("gotoo-pty-process-ok") && snap.1 != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        let finalSnap = box.snapshot()
        #expect(finalSnap.0.contains("gotoo-pty-process-ok"))
        #expect(finalSnap.1 == 0)

        // 多标签管理测试
        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 380, height: 520))
        panel.layoutSubtreeIfNeeded()
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        #expect(panel.activeSessionCount == 1)
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        #expect(panel.activeSessionCount == 2)

        panel.selectPreviousSession()
        panel.selectNextSession()

        // 幽灵文本与历史浮层触发稳定性
        panel.canvasView.ghostText = "status --short"
        panel.openHistorySearch()
        #expect(panel.completionPopup.isHidden == false)
        panel.terminateSession()
        #expect(panel.activeSessionCount == 0)
    }

    // MARK: - 6. OSC 133 & OSC 7 协议解析与面板隔离

    @Test("TerminalScreenBuffer parses OSC 133 A/B/C/D with parameters and preserves OSC 7 host")
    @MainActor
    func osc133AndOsc7Parsing() {
        let buf = TerminalScreenBuffer(cols: 80, rows: 24)
        var promptStates: [Bool] = []
        var finishedCodes: [Int?] = []
        var changedDirs: [URL] = []

        buf.onPromptStateChanged = { promptStates.append($0) }
        buf.onCommandFinished = { finishedCodes.append($0) }
        buf.onDirectoryChanged = { changedDirs.append($0) }

        // OSC 133;A with extra metadata, then B (prompt input), then C (running), then D;0;aid=123
        buf.feed("\u{1b}]133;A;cl=line\u{07}")
        #expect(buf.osc133InPromptInput == false)
        #expect(buf.osc133CommandRunning == false)

        buf.feed("\u{1b}]133;B\u{07}")
        #expect(buf.osc133InPromptInput == true)
        #expect(buf.osc133CommandRunning == false)

        buf.feed("\u{1b}]133;C\u{07}")
        #expect(buf.osc133InPromptInput == false)
        #expect(buf.osc133CommandRunning == true)

        buf.feed("\u{1b}]133;D;0;aid=123\u{07}")
        #expect(buf.osc133InPromptInput == false)
        #expect(buf.osc133CommandRunning == false)
        #expect(buf.lastCommandExitCode == 0)

        // Second command exits with 127, then third finishes without explicit exit code
        buf.feed("\u{1b}]133;C\u{07}\u{1b}]133;D;127\u{07}")
        #expect(buf.lastCommandExitCode == 127)
        buf.feed("\u{1b}]133;C\u{07}\u{1b}]133;D\u{1b}\\")
        #expect(buf.lastCommandExitCode == nil)
        #expect(promptStates == [false, true, false, false, false])
        #expect(finishedCodes == [0, 127, nil])

        // OSC 7 preserves host before standardizedFileURL
        buf.feed("\u{1b}]7;file://remote-host.example.com/var/log\u{07}")
        #expect(buf.reportedDirectoryHost == "remote-host.example.com")
        #expect(buf.reportedDirectory?.path == "/var/log")
        #expect(changedDirs.last?.path == "/var/log")

        // Local path without host resets reportedDirectoryHost to nil
        buf.feed("\u{1b}]7;file:///tmp\u{07}")
        #expect(buf.reportedDirectoryHost == nil)
        #expect(buf.reportedDirectory?.path == "/tmp")
    }

    @Test("EmbeddedTerminalPanelView isolates remote OSC 7 from local sessions and tracks remoteCurrentDirectory for SSH")
    @MainActor
    func panelOsc7LocalHostFilteringAndSshRemoteTracking() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 380, height: 520))
        defer { panel.terminateSession() }
        panel.layoutSubtreeIfNeeded()

        // 1. Local session ignores remote OSC 7 host
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        let initialLocalPath = panel.currentDirectoryPath
        panel.canvasView.buffer.feed("\u{1b}]7;file://remote-gpu.example.com/opt/data\u{07}")
        #expect(panel.currentDirectoryPath == initialLocalPath)

        // 2. SSH session tracks remoteCurrentDirectory from OSC 7 and exposes it in tooltips
        let ok = panel.openSSHSession(
            target: .quickConnect(host: "127.0.0.1", port: 22, username: "alice", identityFile: nil, proxyJump: nil, remotePath: "/srv/init"),
            initialRemotePath: "/srv/init"
        )
        #expect(ok == true)
        panel.canvasView.buffer.feed("\u{1b}]7;file://remote-gpu.example.com/srv/app/releases\u{07}")

        func allLabels(in root: NSView) -> [NSTextField] {
            var out: [NSTextField] = []
            if let tf = root as? NSTextField { out.append(tf) }
            for sub in root.subviews { out.append(contentsOf: allLabels(in: sub)) }
            return out
        }
        let headerLabels = allLabels(in: panel)
        #expect(headerLabels.contains { ($0.toolTip ?? "").contains("/srv/app/releases") })

        // Invalid SSH target fails cleanly with false
        let badOk = panel.openSSHSession(
            target: .quickConnect(host: "-oProxyCommand=id", port: 22, username: "alice", identityFile: nil, proxyJump: nil, remotePath: nil)
        )
        #expect(badOk == false)
    }

    // MARK: - 7. CommandMemory 敏感过滤、跨重启去重、根目录层级与退出码评分

    @Test("TerminalCommandMemoryStore filters expanded secrets, persists importedStamps, matches local:/ hierarchy, and attributes exit codes")
    func commandMemorySecretsStampsHierarchyAndExitCodes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Expanded secret filters
        let secretCmds = [
            "tailscale up --authkey tskey-auth-k1234567890-abcdef123456",
            "echo ghp_1234567890abcdef123456",
            "echo gho_1234567890abcdef123456",
            "export GH=github_pat_11ABCDEF0123456789_xyz",
            "export AWS_KEY=AKIAIOSFODNN7EXAMPLE",
            "curl https://alice:supersecret@api.example.com/v1/items",
            "OPENAI_API_KEY=sk-proj1234567890abcdef123456 python3 run.py",
            "curl -u admin:s3cr3t https://internal.example.com",
            "sshpass -p hunter2 ssh deploy@prod",
        ]
        for cmd in secretCmds {
            #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: cmd) == false)
        }
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "curl -s https://api.example.com/health") == true)

        // 2. Persisted importedStamps avoid inflating count across restarts
        let fakeHome = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let zshHist = fakeHome.appendingPathComponent(".zsh_history")
        try Data(": 1700000100:0;git status --short\n: 1700000200:0;git status --short\n".utf8).write(to: zshHist)

        let storeURL = dir.appendingPathComponent("memory-stamps.json")
        let store1 = TerminalCommandMemoryStore(storageURL: storeURL)
        store1.loadSynchronously(importShellHistory: true, shellHistoryDirectory: fakeHome)
        let countAfterFirstImport = store1.fuzzySearch(query: "git status --short", scopeKey: "global").first?.count
        #expect(countAfterFirstImport == 2)
        store1.saveSynchronously()

        let store2 = TerminalCommandMemoryStore(storageURL: storeURL)
        store2.loadSynchronously(importShellHistory: true, shellHistoryDirectory: fakeHome)
        let countAfterRestart = store2.fuzzySearch(query: "git status --short", scopeKey: "global").first?.count
        #expect(countAfterRestart == 2)

        // 3. "local:/" root parent hierarchy matching & exit-code attribution
        let now = Date()
        let rankStore = TerminalCommandMemoryStore(storageURL: dir.appendingPathComponent("memory-rank.json"))
        rankStore.record(command: "find . -maxdepth 2", scopeKey: "local:/", now: now)
        rankStore.record(command: "find . -name '*.log'", scopeKey: "ssh:prod:22", now: now)
        let rootHits = rankStore.prefixSuggestions(for: "find ", scopeKey: "local:/work/app", limit: 5, now: now)
        #expect(rootHits.first?.command == "find . -maxdepth 2")

        // Exit code attribution: 127 penalizes, 0 clears penalty, 130/143 are ignored
        rankStore.record(command: "cargo build --release", scopeKey: "local:/work/app", exitCode: 0, now: now)
        rankStore.record(command: "cargo build --broken", scopeKey: "local:/work/app", exitCode: 127, now: now)
        let afterFail = rankStore.prefixSuggestions(for: "cargo build", scopeKey: "local:/work/app", limit: 5, now: now)
        #expect(afterFail.first?.command == "cargo build --release")

        // Signal interruptions (130 / 143) must not penalize
        rankStore.record(command: "cargo build --sigint", scopeKey: "local:/work/app", exitCode: 0, now: now)
        let scoreBeforeSig = try #require(
            rankStore.prefixSuggestions(for: "cargo build --sig", scopeKey: "local:/work/app", limit: 5, now: now).first?.score
        )
        rankStore.updateLastCommandExitCode(command: "cargo build --sigint", scopeKey: "local:/work/app", exitCode: 130)
        rankStore.updateLastCommandExitCode(command: "cargo build --sigint", scopeKey: "local:/work/app", exitCode: 143)
        let scoreAfterSig = try #require(
            rankStore.prefixSuggestions(for: "cargo build --sig", scopeKey: "local:/work/app", limit: 5, now: now).first?.score
        )
        #expect(abs(scoreBeforeSig - scoreAfterSig) < 0.001)

        // Exit code 0 clears prior failure penalty
        let scoreWhileFailed = try #require(
            rankStore.prefixSuggestions(for: "cargo build --brok", scopeKey: "local:/work/app", limit: 5, now: now).first?.score
        )
        rankStore.updateLastCommandExitCode(command: "cargo build --broken", scopeKey: "local:/work/app", exitCode: 0)
        let scoreAfterRecover = try #require(
            rankStore.prefixSuggestions(for: "cargo build --brok", scopeKey: "local:/work/app", limit: 5, now: now).first?.score
        )
        #expect(scoreAfterRecover > scoreWhileFailed)
    }

    // MARK: - 8. SSH Config 继承/Include、SFTP 参数与 Tailscale Starting/CapMap

    @Test(
        "SSHConfigParser handles Host * / negation inheritance, multi-block recursive Includes, and SSHConnectionService URI path stripping + username backfill"
    )
    func sshConfigInheritanceMultiIncludeAndLaunchSpecBackfill() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let teamA = dir.appendingPathComponent("conf.d/team-a", isDirectory: true)
        let teamB = dir.appendingPathComponent("conf.d/team-b", isDirectory: true)
        try FileManager.default.createDirectory(at: teamA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: teamB, withIntermediateDirectories: true)

        try """
        Host api.internal
            HostName 10.10.1.10
        """.write(to: teamA.appendingPathComponent("api.conf"), atomically: true, encoding: .utf8)

        try """
        Host bastion.internal
            HostName 10.10.0.1
            User jumpuser
        """.write(to: teamB.appendingPathComponent("bastion.conf"), atomically: true, encoding: .utf8)

        let config = """
            Include conf.d/*/*.conf

            Host api.internal
                User apiuser

            Host *.internal !bastion.internal
                Port 2222
                ProxyJump bastion.internal
                ForwardAgent yes

            Host *
                User fallbackuser
                Port 2200
                ForwardAgent no
            """
        let entries = SSHConfigParser.parse(content: config, baseDirectory: dir)
        let api = try #require(entries.first(where: { $0.alias == "api.internal" }))
        #expect(api.hostName == "10.10.1.10")
        #expect(api.user == "apiuser")  // first-match-wins over Host *
        #expect(api.port == 2222)  // inherited from Host *.internal over Host *
        #expect(api.proxyJump == "bastion.internal")
        #expect(api.forwardAgent == true)

        let bastion = try #require(entries.first(where: { $0.alias == "bastion.internal" }))
        #expect(bastion.user == "jumpuser")
        #expect(bastion.port == 2200)  // !bastion.internal excluded from *.internal, fell back to Host *
        #expect(bastion.proxyJump == nil)
        #expect(bastion.forwardAgent == false)

        // parseQuickConnectSpec strips URI path
        let parsed = SSHConnectionService.parseQuickConnectSpec("ssh://alice@example.com:2222/srv/app")
        #expect(parsed?.username == "alice")
        #expect(parsed?.host == "example.com")
        #expect(parsed?.port == 2222)

        // buildLaunchSpec backfills sftpConfig.username from fallbackUsername
        let tsNode = TailscaleNode(
            id: "n-ts",
            hostName: "ml-box",
            dnsName: "ml-box.ts.net",
            ipv4: "100.64.0.55",
            ipv6: nil,
            os: "linux",
            isOnline: true,
            isActive: true,
            isExitNode: false,
            supportsTailscaleSSH: false,
            tags: [],
            lastSeen: nil
        )
        let launchRes = SSHConnectionService.buildLaunchSpec(
            for: .tailscaleNode(tsNode, username: nil, useTailscaleSSH: false),
            fallbackUsername: "ubuntu"
        )
        guard case .success(let spec) = launchRes else {
            Issue.record("Expected launch spec success")
            return
        }
        #expect(spec.sftpConfig?.username == "ubuntu")
    }

    @Test("NetworkService.buildSFTPArguments expands tilde key, passes ProxyJump, and blocks injection")
    func sftpArgumentBuilderAndSecurityGuard() {
        let valid = ServerConnectionConfig(
            name: "SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 2222,
            username: "deploy",
            basePath: "/srv",
            sshIdentityFile: "~/.ssh/id_ed25519",
            proxyJump: "jump@bastion"
        )
        let res = NetworkService.buildSFTPArguments(for: valid)
        guard case .success(let args) = res else {
            Issue.record("Expected valid SFTP arguments")
            return
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(args.contains("\(home)/.ssh/id_ed25519"))
        #expect(args.contains("-J"))
        #expect(args.contains("jump@bastion"))
        #expect(args.contains("--"))
        #expect(args.contains("deploy@sftp.example.com"))

        let injectedJump = ServerConnectionConfig(
            name: "Bad",
            kind: .sftp,
            host: "sftp.example.com",
            port: 22,
            username: "deploy",
            proxyJump: "-oProxyCommand=calc"
        )
        if case .success = NetworkService.buildSFTPArguments(for: injectedJump) {
            Issue.record("Expected ProxyJump injection to be rejected")
        }

        let injectedHost = ServerConnectionConfig(
            name: "BadHost",
            kind: .sftp,
            host: "-oProxyCommand=calc",
            port: 22,
            username: "deploy"
        )
        if case .success = NetworkService.buildSFTPArguments(for: injectedHost) {
            Issue.record("Expected host injection to be rejected")
        }
    }

    @Test("TailscaleService decodes Starting BackendState and CapMap SSH capability URI")
    func tailscaleStartingStateAndCapMapSSH() {
        let json = """
            {
              "BackendState": "Starting",
              "Peer": {
                "node-cap": {
                  "ID": "n-cap",
                  "HostName": "cap-ssh-box",
                  "DNSName": "cap-ssh-box.ts.net.",
                  "TailscaleIPs": ["100.64.0.77"],
                  "OS": "linux",
                  "Online": true,
                  "Active": false,
                  "CapMap": {
                    "https://tailscale.com/cap/ssh": []
                  }
                }
              }
            }
            """
        let snap = TailscaleService.parseStatusJSON(Data(json.utf8))
        #expect(snap.state == .starting)
        #expect(snap.peers.count == 1)
        #expect(snap.peers.first?.supportsTailscaleSSH == true)
    }

    // MARK: - 9. 输入跟踪、快捷键注册、终端交互分支与快速连接弹窗校验

    @Test("TerminalInputLineTracker covers expanded sensitive tokens and word navigation")
    func inputLineTrackerSensitiveTokensAndWordMove() {
        for prompt in [
            "Verification code:",
            "Enter PIN:",
            "Auth Code (6 digits):",
            "Token:",
            "API Key:",
            "GPG passphrase:",
            "Unlock keychain:",
        ] {
            #expect(TerminalInputLineTracker.isSensitivePromptLine(prompt) == true)
        }

        var tracker = TerminalInputLineTracker()
        tracker.insertText("git commit -m fix", currentPromptLine: "% ")
        #expect(tracker.cursorOffset == 17)
        #expect(tracker.canShowSuggestions == true)

        tracker.handleControl(.moveWordLeft)
        #expect(tracker.cursorOffset == 14)  // before "fix"
        #expect(tracker.canShowSuggestions == false)

        tracker.handleControl(.moveWordLeft)
        #expect(tracker.cursorOffset == 11)  // before "-m"

        tracker.handleControl(.moveWordRight)
        #expect(tracker.cursorOffset == 13)  // after "-m"
        tracker.handleControl(.moveWordRight)
        #expect(tracker.cursorOffset == 17)  // at end
        #expect(tracker.canShowSuggestions == true)
    }

    @Test("ShortcutRegistry defines closeTerminalSession (⌃⇧W) without default conflicts")
    func closeTerminalSessionShortcutHasNoConflicts() {
        let binding = ShortcutRegistry.defaultBinding(for: .closeTerminalSession)
        #expect(binding.displayString == "⌃⇧W")
        #expect(ShortcutRegistry.findConflict(for: binding, excluding: .closeTerminalSession, custom: [:]) == nil)
        for desc in ShortcutRegistry.allDescriptors {
            #expect(ShortcutRegistry.findConflict(for: desc.defaultBinding, excluding: desc.action, custom: [:]) == nil)
        }
    }

    @Test("TerminalCanvasView handles Option-arrow escape sequences, multiline paste confirmation, and performKeyEquivalent hook")
    @MainActor
    func canvasViewKeysPasteAndKeyEquivalent() throws {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        var sent: [String] = []
        canvas.onSendBytes = { sent.append($0) }

        // Primary vs alternate-screen Option-Left / Option-Right
        let optLeft = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{F702}",
                charactersIgnoringModifiers: "\u{F702}",
                isARepeat: false,
                keyCode: 123
            ))
        let optRight = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{F703}",
                charactersIgnoringModifiers: "\u{F703}",
                isARepeat: false,
                keyCode: 124
            ))

        canvas.keyDown(with: optLeft)
        canvas.keyDown(with: optRight)
        #expect(sent == ["\u{1b}b", "\u{1b}f"])

        sent.removeAll()
        canvas.buffer.feed("\u{1b}[?1049h")
        #expect(canvas.buffer.usingAlternateScreen == true)
        canvas.keyDown(with: optLeft)
        canvas.keyDown(with: optRight)
        #expect(sent == ["\u{1b}[1;3D", "\u{1b}[1;3C"])

        // Bracketed paste stripping + non-bracketed multiline confirmation cancel/confirm
        sent.removeAll()
        var promptedLineCount = 0
        canvas.onConfirmMultilinePaste = { count in
            promptedLineCount = count
            return false
        }
        canvas.sendPastedString("\u{1b}[200~echo one\necho two\u{1b}[201~")
        #expect(promptedLineCount == 2)
        #expect(sent.isEmpty)

        canvas.onConfirmMultilinePaste = { _ in true }
        canvas.sendPastedString("\u{1b}[200~echo one\necho two\u{1b}[201~")
        #expect(sent == ["echo one\recho two"])

        // performKeyEquivalent hook triggers when canvas is first responder
        let win = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = canvas
        win.makeFirstResponder(canvas)
        var intercepted = false
        canvas.onPerformKeyEquivalent = { _ in
            intercepted = true
            return true
        }
        let ctrlShiftW = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .shift],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "W",
                charactersIgnoringModifiers: "w",
                isARepeat: false,
                keyCode: 13
            ))
        #expect(canvas.performKeyEquivalent(with: ctrlShiftW) == true)
        #expect(intercepted == true)
    }

    @Test("EmbeddedTerminalPanelView passes Ctrl+R through in alternate screen and closes sessions cleanly")
    @MainActor
    func panelAlternateScreenCtrlRPassthroughAndSessionClosing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 380, height: 520))
        defer { panel.terminateSession() }
        panel.layoutSubtreeIfNeeded()

        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        #expect(panel.activeSessionCount == 3)

        // Enter alternate screen -> Ctrl+R must NOT open completionPopup and forwards \u{12}
        panel.canvasView.buffer.feed("\u{1b}[?1049h")
        var forwardedBytes: [String] = []
        let origSend = panel.canvasView.onSendBytes
        panel.canvasView.onSendBytes = { str in
            forwardedBytes.append(str)
            origSend?(str)
        }
        let ctrlR = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{12}",
                charactersIgnoringModifiers: "r",
                isARepeat: false,
                keyCode: 15
            ))
        panel.canvasView.keyDown(with: ctrlR)
        #expect(panel.completionPopup.isHidden == true)
        #expect(forwardedBytes == ["\u{12}"])

        // Close active session (3 -> 2) and closeOtherSessions (2 -> 1)
        panel.closeActiveSession()
        #expect(panel.activeSessionCount == 2)

        func findTabBar(in root: NSView) -> TerminalSessionTabBarView? {
            if let tb = root as? TerminalSessionTabBarView { return tb }
            for sub in root.subviews {
                if let hit = findTabBar(in: sub) { return hit }
            }
            return nil
        }
        let tabBar = try #require(findTabBar(in: panel))
        let keepID = try #require(tabBar.items.first?.id)
        panel.closeOtherSessions(keeping: keepID)
        #expect(panel.activeSessionCount == 1)
        #expect(tabBar.isHidden == true)
    }

    @Test("SSHQuickConnectWindowController falls back to quickConnect on preset edit and keeps window open on validation failure")
    @MainActor
    func sshQuickConnectPresetFallbackAndValidationPersistence() {
        let wc = SSHQuickConnectWindowController()
        defer { wc.window?.orderOut(nil) }
        wc.showWindow(nil)
        #expect(wc.window?.isVisible == true)

        // 1. Preset edit fallback: savedServer preset -> edit port -> quickConnect
        let saved = ServerConnectionConfig(
            name: "Prod",
            kind: .ssh,
            host: "prod.example.com",
            port: 22,
            username: "deploy",
            basePath: "/srv/app"
        )
        wc.selectPresetTarget(.savedServer(saved))
        wc.portField.stringValue = "2222"
        let resolved = wc.resolveTarget()
        if case .quickConnect(let host, let port, let user, _, _, _)? = resolved?.0 {
            #expect(host == "prod.example.com")
            #expect(port == 2222)
            #expect(user == "deploy")
        } else {
            Issue.record("Expected quickConnect fallback after editing preset port")
        }

        // 2. Pre-close validation failure keeps window open and populates lastValidationError
        wc.targetField.stringValue = "-oProxyCommand=calc"
        wc.connectEmbedded()
        #expect(wc.lastValidationError != nil)
        #expect(wc.window?.isVisible == true)
    }

    // MARK: - 10. Gate 2 发现缺陷回归测试

    @Test(
        "Gate 2 regressions: IPv6 SFTP, popup Ctrl+R, restartSession reset, quickConnect bounds, quoted ProxyJump, bare TOKEN & IPv6 scope, 6+ tab bar clamping"
    )
    @MainActor
    func gate2EmpiricalFixRegressions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. NetworkService.buildSFTPArguments wraps IPv6 host in brackets
        let ipv6WithUser = ServerConnectionConfig(
            name: "V6",
            kind: .sftp,
            host: "::1",
            port: 22,
            username: "deploy"
        )
        guard case .success(let v6UserArgs) = NetworkService.buildSFTPArguments(for: ipv6WithUser) else {
            Issue.record("Expected valid IPv6 SFTP arguments with user")
            return
        }
        #expect(v6UserArgs.last == "deploy@[::1]")

        let ipv6NoUser = ServerConnectionConfig(
            name: "V6NoUser",
            kind: .sftp,
            host: "::1",
            port: 22,
            username: ""
        )
        guard case .success(let v6NoUserArgs) = NetworkService.buildSFTPArguments(for: ipv6NoUser) else {
            Issue.record("Expected valid IPv6 SFTP arguments without explicit user")
            return
        }
        let expectedEmptyUserTarget = NSUserName().isEmpty ? "[::1]" : "\(NSUserName())@[::1]"
        #expect(v6NoUserArgs.last == expectedEmptyUserTarget)

        // 2. TerminalCompletionPopupView Ctrl+R toggles limitToCurrentScope via NSWindow.sendEvent when searchField is focused
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        let win = NSWindow(contentRect: popup.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = popup
        popup.beginHistorySearch(initialQuery: "", scopeLabel: "Gotoo", limitToCurrentScope: true)
        popup.layoutSubtreeIfNeeded()
        #expect(popup.limitToCurrentScope == true)

        let ctrlR = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "\u{12}",
                charactersIgnoringModifiers: "r",
                isARepeat: false,
                keyCode: 15
            ))
        win.sendEvent(ctrlR)
        #expect(popup.limitToCurrentScope == false)
        win.sendEvent(ctrlR)
        #expect(popup.limitToCurrentScope == true)

        // 3. EmbeddedTerminalPanelView.restartSession() resets alternate screen, OSC 133 running, and bracketed paste
        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 380, height: 520))
        defer { panel.terminateSession() }
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        panel.canvasView.buffer.feed("\u{1b}[?1049h\u{1b}]133;C\u{07}\u{1b}[?2004h")
        #expect(panel.canvasView.buffer.usingAlternateScreen == true)
        #expect(panel.canvasView.buffer.osc133CommandRunning == true)
        #expect(panel.canvasView.buffer.bracketedPasteMode == true)

        panel.restartSession()
        #expect(panel.canvasView.buffer.usingAlternateScreen == false)
        #expect(panel.canvasView.buffer.osc133CommandRunning == false)
        #expect(panel.canvasView.buffer.bracketedPasteMode == false)

        // 4. SSHConnectionService.parseQuickConnectSpec rejects out-of-range ports and unclosed IPv6 brackets
        #expect(SSHConnectionService.parseQuickConnectSpec("ssh://alice@example.com:99999/srv/app") == nil)
        #expect(SSHConnectionService.parseQuickConnectSpec("[::1]:99999") == nil)
        #expect(SSHConnectionService.parseQuickConnectSpec("[::1") == nil)

        // 5. SSHConfigParser unquotes quoted ProxyJump values
        let sshCfg = """
            Host quoted-jump
                HostName 10.0.5.10
                ProxyJump "bastion.internal"
            """
        let parsedHosts = SSHConfigParser.parse(content: sshCfg)
        let quotedJumpEntry = try #require(parsedHosts.first(where: { $0.alias == "quoted-jump" }))
        #expect(quotedJumpEntry.proxyJump == "bastion.internal")

        // 6. TerminalCommandMemoryStore bare TOKEN=, x-api-key header, and IPv6 SSH scope separation
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "TOKEN=supersecret12345 python3 app.py") == false)
        #expect(TerminalCommandMemoryStore.shouldRemember(rawCommand: "curl -H 'x-api-key: secret12345' https://api.example.com") == false)

        let now = Date()
        let memStore = TerminalCommandMemoryStore(storageURL: dir.appendingPathComponent("ipv6-scope.json"))
        memStore.record(command: "v6cmd --host1", scopeKey: "ssh:fe80::1:22", now: now)
        memStore.record(command: "v6cmd --other", scopeKey: "local:/tmp", now: now)
        memStore.record(command: "v6cmd --other", scopeKey: "local:/tmp", now: now)
        let diffV6Hits = memStore.prefixSuggestions(for: "v6cmd ", scopeKey: "ssh:fe80::2:22", limit: 5, now: now)
        #expect(diffV6Hits.first?.command == "v6cmd --other")

        let sameV6DiffPortHits = memStore.prefixSuggestions(for: "v6cmd ", scopeKey: "ssh:fe80::1:2222", limit: 5, now: now)
        #expect(sameV6DiffPortHits.first?.command == "v6cmd --host1")

        // 7. TerminalSessionTabBarView with >= 6 tabs at 340pt keeps all chips strictly left of addButton
        let tabBar = TerminalSessionTabBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        let sixItems = (1...6).map { idx in
            TerminalSessionTabItem(
                id: UUID(),
                title: "tab-\(idx)",
                symbolName: "terminal",
                isRunning: true,
                isRemote: false
            )
        }
        tabBar.updateSessions(sixItems, activeID: sixItems.first?.id)
        tabBar.layoutSubtreeIfNeeded()
        let addBtn = try #require(tabBar.subviews.compactMap { $0 as? IconToolButton }.first)
        let chips = tabBar.subviews.filter { !($0 is IconToolButton) && !($0 is HairlineView) }
        #expect(chips.count == 6)
        #expect(chips.allSatisfy { $0.frame.maxX <= addBtn.frame.minX && $0.frame.minX >= 0 })

        // 8. EmbeddedTerminalPanelView.openSSHSession rejects invalid target cleanly with false
        #expect(
            panel.openSSHSession(
                target: .quickConnect(host: "-oProxyCommand=id", port: 22, username: "alice", identityFile: nil, proxyJump: nil, remotePath: nil)
            ) == false)
    }

    @Test("TailscaleService.parseISO8601Date and parseStatusJSON handle fractional/basic fallback, concurrency, and batch runtime")
    func tailscaleISO8601CacheFallbackConcurrencyAndBatchRuntime() async throws {
        let fractionalStr = "2026-12-10T10:30:00.123456Z"
        let basicStr = "2026-12-10T10:30:00Z"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFrac = try #require(freshFrac.date(from: fractionalStr))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasic = try #require(freshBasic.date(from: basicStr))

        #expect(TailscaleService.parseISO8601Date(fractionalStr) == expectedFrac)
        #expect(TailscaleService.parseISO8601Date(basicStr) == expectedBasic)
        #expect(TailscaleService.parseISO8601Date("") == nil)
        #expect(TailscaleService.parseISO8601Date("not-an-iso-date") == nil)

        // Build a 200-peer status payload with fractional, basic, empty, and invalid LastSeen values
        var peerEntries: [String] = []
        peerEntries.reserveCapacity(200)
        for i in 0..<200 {
            let lastSeen: String
            switch i % 4 {
            case 0, 1: lastSeen = fractionalStr
            case 2: lastSeen = basicStr
            default: lastSeen = (i % 8 == 3) ? "" : "invalid-ts"
            }
            peerEntries.append(
                """
                "peer-\(i)": {
                  "ID": "id-\(i)",
                  "HostName": "host-\(i)",
                  "DNSName": "host-\(i).tailnet-abc.ts.net.",
                  "TailscaleIPs": ["100.64.\(i / 256).\(i % 256)"],
                  "OS": "linux",
                  "Online": true,
                  "Active": false,
                  "LastSeen": "\(lastSeen)"
                }
                """)
        }
        let payload = """
            {
              "BackendState": "Running",
              "MagicDNSSuffix": "tailnet-abc.ts.net.",
              "Peer": { \(peerEntries.joined(separator: ",")) }
            }
            """
        let payloadData = Data(payload.utf8)

        let snap = TailscaleService.parseStatusJSON(payloadData)
        #expect(snap.peers.count == 200)
        #expect(snap.peers.compactMap(\.lastSeen).count == 150)

        // Concurrent parseStatusJSON calls share the locked ISO8601 formatters safely
        let concurrentCounts = await withTaskGroup(of: (Int, Int).self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let parsed = TailscaleService.parseStatusJSON(payloadData)
                    return (parsed.peers.count, parsed.peers.compactMap(\.lastSeen).count)
                }
            }
            var results: [(Int, Int)] = []
            for await r in group {
                results.append(r)
            }
            return results
        }
        #expect(concurrentCounts.count == 8)
        #expect(concurrentCounts.allSatisfy { $0.0 == 200 && $0.1 == 150 })

        // Before-and-after batch runtime comparison across 1,000 timestamps
        let timestamps = (0..<1_000).map { $0.isMultiple(of: 2) ? fractionalStr : basicStr }
        let clock = ContinuousClock()
        var uncachedDates: [Date?] = []
        uncachedDates.reserveCapacity(timestamps.count)
        let uncachedElapsed = clock.measure {
            for ts in timestamps {
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let d = f.date(from: ts) {
                    uncachedDates.append(d)
                } else {
                    let b = ISO8601DateFormatter()
                    b.formatOptions = [.withInternetDateTime]
                    uncachedDates.append(b.date(from: ts))
                }
            }
        }

        var cachedDates: [Date?] = []
        cachedDates.reserveCapacity(timestamps.count)
        let cachedElapsed = clock.measure {
            for ts in timestamps {
                cachedDates.append(TailscaleService.parseISO8601Date(ts))
            }
        }

        #expect(cachedDates == uncachedDates)
        #expect(uncachedElapsed > .zero)
        #expect(cachedElapsed < .seconds(2), "1,000 cached ISO8601 parses took \(cachedElapsed) vs uncached \(uncachedElapsed)")
    }

    // MARK: - 11. Strict Hostname, ProxyJump & Token Allowlists

    @Test("SSHConnectionService, NetworkService, and TailscaleService enforce strict hostname, ProxyJump, and token allowlists")
    func strictHostnameAndProxyJumpAllowlists() {
        let tsSnapshot = TailscaleStatusSnapshot(
            state: .running,
            source: .embedded,
            cliPath: nil,
            tailnetName: "example-tailnet",
            magicDNSSuffix: "tail000000.ts.net",
            selfNode: nil,
            peers: [],
            outboundEnabled: true,
            helperBinaryPath: "/tmp/gotoo-tsnet",
            socketPath: "/tmp/gotoo-ts.sock"
        )
        let route = TailscaleDialRoute(helperPath: "/tmp/gotoo-tsnet", socketPath: "/tmp/gotoo-ts.sock")

        // 1. Valid DNS, IPv4, IPv6 (with optional zone ID), and .ts.net hosts pass
        let validHosts = [
            "prod.example.com",
            "prod.example.com.",
            "my_host.internal",
            "100.64.0.12",
            "::1",
            "[::1]",
            "fd7a:115c:a1e0::1",
            "[fd7a:115c:a1e0::1]",
            "fe80::1%en0",
            "[fe80::1%en0]",
            "gpu-box.tail000000.ts.net",
            "gpu-box.tail000000.ts.net.",
        ]
        for host in validHosts {
            if case .failure(let err) = SSHConnectionService.validateHost(host, fieldName: "Host") {
                Issue.record("Expected valid host '\(host)' to pass validateHost, got: \(err.message)")
            }
            let sshTarget = SSHLaunchTarget.quickConnect(
                host: host,
                port: 22,
                username: "deploy",
                identityFile: nil,
                proxyJump: nil,
                remotePath: nil
            )
            if case .failure(let err) = SSHConnectionService.buildLaunchSpec(for: sshTarget, tailscaleDialRoute: route) {
                Issue.record("Expected valid host '\(host)' to pass buildLaunchSpec, got: \(err.message)")
            }
            let sftpCfg = ServerConnectionConfig(
                name: "Valid",
                kind: .sftp,
                host: host,
                port: 22,
                username: "deploy"
            )
            if case .failure(let err) = NetworkService.buildSFTPArguments(for: sftpCfg, tailscaleRoute: route) {
                Issue.record("Expected valid host '\(host)' to pass buildSFTPArguments, got: \(err.message)")
            }
        }

        // Valid Tailscale addresses still match isTailscaleAddress
        #expect(TailscaleService.isTailscaleAddress("100.64.0.12", snapshot: tsSnapshot) == true)
        #expect(TailscaleService.isTailscaleAddress("fd7a:115c:a1e0::1", snapshot: tsSnapshot) == true)
        #expect(TailscaleService.isTailscaleAddress("[fd7a:115c:a1e0::1]", snapshot: tsSnapshot) == true)
        #expect(TailscaleService.isTailscaleAddress("gpu-box.tail000000.ts.net", snapshot: tsSnapshot) == true)
        #expect(TailscaleService.isTailscaleAddress("gpu-box.tail000000.ts.net.", snapshot: tsSnapshot) == true)
        #expect(TailscaleService.isTailscaleAddress("prod.example.com", snapshot: tsSnapshot) == false)

        // 2. Shell metacharacters and malformed hostnames are rejected everywhere
        let maliciousHosts = [
            "$(id).ts.net",
            "`id`.ts.net",
            "box;id.ts.net",
            "box|id.ts.net",
            "box&id.ts.net",
            "box'id'.ts.net",
            "box\"id\".ts.net",
            "attacker@example.com",
            "fe80::1%$(id)",
            "fd7a:115c:a1e0::$(id)",
            "[example.com]",
            "example.com..",
            "100.64.0.999",
            "-oProxyCommand=id",
        ]
        for badHost in maliciousHosts {
            if case .success = SSHConnectionService.validateHost(badHost, fieldName: "Host") {
                Issue.record("Expected malicious host '\(badHost)' to fail validateHost")
            }
            let badTarget = SSHLaunchTarget.quickConnect(
                host: badHost,
                port: 22,
                username: "deploy",
                identityFile: nil,
                proxyJump: nil,
                remotePath: nil
            )
            if case .success = SSHConnectionService.buildLaunchSpec(for: badTarget, tailscaleDialRoute: route) {
                Issue.record("Expected malicious host '\(badHost)' to fail buildLaunchSpec")
            }
            let badSFTP = ServerConnectionConfig(
                name: "Bad",
                kind: .sftp,
                host: badHost,
                port: 22,
                username: "deploy"
            )
            if case .success = NetworkService.buildSFTPArguments(for: badSFTP, tailscaleRoute: route) {
                Issue.record("Expected malicious host '\(badHost)' to fail buildSFTPArguments")
            }
            #expect(TailscaleService.isTailscaleAddress(badHost, snapshot: tsSnapshot) == false)
        }

        // 3. ProxyJump multi-hop chains pass when well-formed and fail on metacharacters/invalid hops
        let validJumps = [
            "bastion",
            "jump@bastion.internal:2222",
            "jump1@bastion1:22,ops@[::1]:2200",
            "jump@[fe80::1%en0]:2222",
        ]
        for jump in validJumps {
            let target = SSHLaunchTarget.quickConnect(
                host: "prod.example.com",
                port: 22,
                username: "deploy",
                identityFile: nil,
                proxyJump: jump,
                remotePath: nil
            )
            if case .failure(let err) = SSHConnectionService.buildLaunchSpec(for: target) {
                Issue.record("Expected valid ProxyJump '\(jump)' to pass buildLaunchSpec, got: \(err.message)")
            }
            let sftp = ServerConnectionConfig(
                name: "JumpOK",
                kind: .sftp,
                host: "prod.example.com",
                port: 22,
                username: "deploy",
                proxyJump: jump
            )
            if case .failure(let err) = NetworkService.buildSFTPArguments(for: sftp) {
                Issue.record("Expected valid ProxyJump '\(jump)' to pass buildSFTPArguments, got: \(err.message)")
            }
        }

        let maliciousJumps = [
            "jump@$(id).ts.net",
            "$(id)@bastion",
            "bastion;id",
            "bastion,-oProxyCommand=id",
            "jump@bastion:70000",
            "jump@bastion,",
            "jump@bastion, ops@host2",
        ]
        for badJump in maliciousJumps {
            let target = SSHLaunchTarget.quickConnect(
                host: "prod.example.com",
                port: 22,
                username: "deploy",
                identityFile: nil,
                proxyJump: badJump,
                remotePath: nil
            )
            if case .success = SSHConnectionService.buildLaunchSpec(for: target) {
                Issue.record("Expected malicious ProxyJump '\(badJump)' to fail buildLaunchSpec")
            }
            let sftp = ServerConnectionConfig(
                name: "JumpBad",
                kind: .sftp,
                host: "prod.example.com",
                port: 22,
                username: "deploy",
                proxyJump: badJump
            )
            if case .success = NetworkService.buildSFTPArguments(for: sftp) {
                Issue.record("Expected malicious ProxyJump '\(badJump)' to fail buildSFTPArguments")
            }
        }

        // 4. Shell metacharacters in usernames and SSH config aliases are rejected
        for badToken in ["user;id", "$(whoami)", "user`id`", "user|cat"] {
            let badUserTarget = SSHLaunchTarget.quickConnect(
                host: "prod.example.com",
                port: 22,
                username: badToken,
                identityFile: nil,
                proxyJump: nil,
                remotePath: nil
            )
            if case .success = SSHConnectionService.buildLaunchSpec(for: badUserTarget) {
                Issue.record("Expected malicious username '\(badToken)' to fail buildLaunchSpec")
            }
            let badAliasTarget = SSHLaunchTarget.sshConfigHost(SSHConfigHostEntry(alias: badToken))
            if case .success = SSHConnectionService.buildLaunchSpec(for: badAliasTarget) {
                Issue.record("Expected malicious SSH config alias '\(badToken)' to fail buildLaunchSpec")
            }
            let badUserSFTP = ServerConnectionConfig(
                name: "BadUser",
                kind: .sftp,
                host: "prod.example.com",
                port: 22,
                username: badToken
            )
            if case .success = NetworkService.buildSFTPArguments(for: badUserSFTP) {
                Issue.record("Expected malicious SFTP username '\(badToken)' to fail buildSFTPArguments")
            }
        }
    }

    // MARK: - 12. Remote SFTP/SSH Terminal Dispatch & Context Menu

    @Test("MainWindowController resolves SFTP/SSH remote targets, forwards forceAppPath, and rejects non-SSH remote/cloud targets")
    @MainActor
    func remoteSSHTerminalDispatchAndNonSSHRejection() throws {
        _ = NSApplication.shared
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sftpServer = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 2222,
            username: "deploy",
            basePath: "/srv/app"
        )
        let sshServer = ServerConnectionConfig(
            name: "Prod SSH",
            kind: .ssh,
            host: "ssh.example.com",
            port: 22,
            username: "ops",
            basePath: "/opt/service"
        )
        let ftpServer = ServerConnectionConfig(
            name: "Legacy FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser"
        )
        let webdavServer = ServerConnectionConfig(
            name: "Docs WebDAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "davuser"
        )

        var initialSettings = UserSettings()
        initialSettings.motionSpeed = .off
        initialSettings.terminalLaunchMode = .externalApp
        initialSettings.savedServers = [sftpServer, sshServer, ftpServer, webdavServer]

        let isolatedState = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            initialSettings: initialSettings,
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let controller = MainWindowController(state: isolatedState)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let tab = isolatedState.addTab(url: tempDir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)

        var externalLaunches: [(spec: SSHProcessSpec, forceAppPath: String?)] = []
        controller.externalSSHLauncherOverrideForTesting = { spec, forceAppPath in
            externalLaunches.append((spec, forceAppPath))
            return .success("ok")
        }

        var embeddedLaunches: [(target: SSHLaunchTarget, remotePath: String?)] = []
        controller.embeddedSSHLauncherOverrideForTesting = { target, remotePath in
            embeddedLaunches.append((target, remotePath))
            return true
        }

        // 1. Active SFTP pane resolves with override == nil and dispatches external SSH via invokeTerminalInCurrentFolder & openExternalTerminal
        let sftpPaneURL = RemoteLocationURL.make(serverID: sftpServer.id, remotePath: "/srv/app/releases")
        isolatedState.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.activeCloudAccountID = nil
            pane.remotePath = "/srv/app/releases"
            pane.currentURL = sftpPaneURL
        }

        let activeSFTPTarget = try #require(controller.activeRemoteSSHTargetForTerminal(override: nil))
        #expect(activeSFTPTarget.config.id == sftpServer.id)
        #expect(activeSFTPTarget.remotePath == "/srv/app/releases")

        // When pane.remotePath is nil, activeRemoteSSHTargetForTerminal falls back to cfg.basePath
        isolatedState.updatePane(id: paneID) { pane in
            pane.remotePath = nil
        }
        let fallbackSFTPTarget = try #require(controller.activeRemoteSSHTargetForTerminal(override: nil))
        #expect(fallbackSFTPTarget.config.id == sftpServer.id)
        #expect(fallbackSFTPTarget.remotePath == "/srv/app")

        isolatedState.updatePane(id: paneID) { pane in
            pane.remotePath = "/srv/app/releases"
        }

        controller.invokeTerminalInCurrentFolder(targetDirectory: nil, toggleIfAlreadyActive: true)
        #expect(externalLaunches.count == 1)
        #expect(externalLaunches[0].spec.target == .savedServer(sftpServer))
        #expect(externalLaunches[0].forceAppPath == nil)
        #expect(externalLaunches[0].spec.arguments.contains(where: { $0.contains("cd '/srv/app/releases'") }))

        let customAppPath = "/Applications/iTerm.app"
        controller.openExternalTerminal(in: nil, appPath: customAppPath)
        #expect(externalLaunches.count == 2)
        #expect(externalLaunches[1].spec.target == .savedServer(sftpServer))
        #expect(externalLaunches[1].forceAppPath == customAppPath)
        #expect(externalLaunches[1].spec.arguments.contains(where: { $0.contains("cd '/srv/app/releases'") }))

        // 2. Explicit gotoo-remote:// subfolder URL (with spaces/quotes) resolves and routes both external and embedded SSH
        let sftpSubfolderURL = RemoteLocationURL.make(serverID: sftpServer.id, remotePath: "/srv/my app/it's live")
        let resolvedSubfolder = try #require(controller.activeRemoteSSHTargetForTerminal(override: sftpSubfolderURL))
        #expect(resolvedSubfolder.config.id == sftpServer.id)
        #expect(resolvedSubfolder.remotePath == "/srv/my app/it's live")

        controller.openExternalTerminal(in: sftpSubfolderURL, appPath: "/Applications/Ghostty.app")
        #expect(externalLaunches.count == 3)
        #expect(externalLaunches[2].forceAppPath == "/Applications/Ghostty.app")
        #expect(externalLaunches[2].spec.arguments.contains(where: { $0.contains("cd '/srv/my app/it'\\''s live'") }))

        controller.openEmbeddedTerminal(in: sftpSubfolderURL, toggleIfAlreadyActive: false)
        #expect(embeddedLaunches.count == 1)
        #expect(embeddedLaunches[0].target == .savedServer(sftpServer))
        #expect(embeddedLaunches[0].remotePath == "/srv/my app/it's live")

        // 3. SSH server subfolder URL also resolves and forwards forceAppPath
        let sshSubfolderURL = RemoteLocationURL.make(serverID: sshServer.id, remotePath: "/opt/service/logs")
        controller.openExternalTerminal(in: sshSubfolderURL, appPath: "/Applications/WezTerm.app")
        #expect(externalLaunches.count == 4)
        #expect(externalLaunches[3].spec.target == .savedServer(sshServer))
        #expect(externalLaunches[3].forceAppPath == "/Applications/WezTerm.app")
        #expect(externalLaunches[3].spec.arguments.contains(where: { $0.contains("cd '/opt/service/logs'") }))

        // 4. FTP, WebDAV, Cloud, and local file URLs are rejected by activeRemoteSSHTargetForTerminal
        let ftpURL = RemoteLocationURL.make(serverID: ftpServer.id, remotePath: "/pub")
        let webdavURL = RemoteLocationURL.make(serverID: webdavServer.id, remotePath: "/docs")
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "folder-1")
        #expect(controller.activeRemoteSSHTargetForTerminal(override: ftpURL) == nil)
        #expect(controller.activeRemoteSSHTargetForTerminal(override: webdavURL) == nil)
        #expect(controller.activeRemoteSSHTargetForTerminal(override: cloudURL) == nil)
        #expect(controller.activeRemoteSSHTargetForTerminal(override: tempDir) == nil)

        // Active FTP pane keeps local-only info status message and does not launch external SSH
        isolatedState.updatePane(id: paneID) { pane in
            pane.activeServerID = ftpServer.id
            pane.activeCloudAccountID = nil
            pane.remotePath = "/pub"
            pane.currentURL = ftpURL
        }
        #expect(controller.activeRemoteSSHTargetForTerminal(override: nil) == nil)
        controller.invokeTerminalInCurrentFolder(targetDirectory: nil, toggleIfAlreadyActive: true)
        #expect(externalLaunches.count == 4)
        #expect(isolatedState.statusMessage == "仅支持在本地文件夹中调用外部终端")

        controller.openExternalTerminal(in: webdavURL, appPath: customAppPath)
        #expect(externalLaunches.count == 4)
        #expect(isolatedState.statusMessage == "仅支持在本地文件夹中调用外部终端")

        // Active Cloud pane is also rejected
        let cloudAccountID = UUID()
        isolatedState.updatePane(id: paneID) { pane in
            pane.activeServerID = nil
            pane.activeCloudAccountID = cloudAccountID
            pane.currentURL = cloudURL
        }
        #expect(controller.activeRemoteSSHTargetForTerminal(override: nil) == nil)
        controller.openExternalTerminal(in: nil, appPath: customAppPath)
        #expect(externalLaunches.count == 4)
        #expect(isolatedState.statusMessage == "仅支持在本地文件夹中调用外部终端")

        // 5. Existing close-panel toggle behavior is preserved when right terminal is already visible and directory == nil
        controller.openEmbeddedTerminal(in: tempDir, toggleIfAlreadyActive: false)
        #expect(controller.isRightTerminalVisibleForTesting == true)
        isolatedState.updatePane(id: paneID) { pane in
            pane.activeServerID = sftpServer.id
            pane.activeCloudAccountID = nil
            pane.remotePath = "/srv/app"
            pane.currentURL = sftpPaneURL
        }
        controller.openEmbeddedTerminal(in: nil, toggleIfAlreadyActive: true)
        #expect(controller.isRightTerminalVisibleForTesting == false)
        #expect(embeddedLaunches.count == 1)
    }

    @Test("FileContextMenu exposes remote SSH terminal actions only when supportsRemoteSSH is enabled")
    @MainActor
    func fileContextMenuRemoteSSHTerminalVisibility() throws {
        let origMode = AppState.shared.settings.terminalLaunchMode
        defer { AppState.shared.updateSettings { $0.terminalLaunchMode = origMode } }

        let menuBuilder = FileContextMenu()
        var actions: [FileContextMenu.ContextAction] = []
        menuBuilder.onAction = { actions.append($0) }

        let serverID = UUID()
        let remoteDir = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv")
        let remoteFolder = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/app"),
            name: "app",
            isDirectory: true,
            isRemote: true
        )

        let openTerminalTitle = GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal")
        let openExternalTitle = GotooL10n.text("contextMenu.openInExternalTerminal", defaultValue: "Open in External Terminal")
        let openRightTitle = GotooL10n.text("contextMenu.openInEmbeddedTerminal", defaultValue: "Open in Right Terminal")

        // 1. Embedded launch mode + supportsRemoteSSH: shows Open in Terminal + Open in External Terminal
        AppState.shared.updateSettings { $0.terminalLaunchMode = .embedded }
        let sftpEmbeddedMenu = menuBuilder.buildMenu(
            for: [remoteFolder],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            supportsRemoteSSH: true
        )
        let primaryItem = try #require(sftpEmbeddedMenu.items.first { $0.title == openTerminalTitle })
        let externalItem = try #require(sftpEmbeddedMenu.items.first { $0.title == openExternalTitle })
        #expect(sftpEmbeddedMenu.items.contains { $0.title == openRightTitle } == false)
        #expect(primaryItem.isEnabled)
        #expect(externalItem.isEnabled)
        if let action = primaryItem.action {
            _ = menuBuilder.perform(action, with: primaryItem)
        }
        if let action = externalItem.action {
            _ = menuBuilder.perform(action, with: externalItem)
        }

        // 2. External launch mode + supportsRemoteSSH (blank area): shows Open in Terminal + Open in Right Terminal
        AppState.shared.updateSettings { $0.terminalLaunchMode = .externalApp }
        let sftpExternalBlankMenu = menuBuilder.buildMenu(
            for: [],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            supportsRemoteSSH: true
        )
        #expect(sftpExternalBlankMenu.items.contains { $0.title == openTerminalTitle })
        let rightItem = try #require(sftpExternalBlankMenu.items.first { $0.title == openRightTitle })
        #expect(sftpExternalBlankMenu.items.contains { $0.title == openExternalTitle } == false)
        if let action = rightItem.action {
            _ = menuBuilder.perform(action, with: rightItem)
        }

        #expect(actions.count == 3)
        if case .openInTerminal = actions[0] {} else { Issue.record("Expected .openInTerminal") }
        if case .openInExternalTerminal = actions[1] {} else { Issue.record("Expected .openInExternalTerminal") }
        if case .openInEmbeddedTerminal = actions[2] {} else { Issue.record("Expected .openInEmbeddedTerminal") }

        // 3. Non-SSH remote context (FTP / WebDAV, supportsRemoteSSH == false): hides all terminal items
        let ftpMenu = menuBuilder.buildMenu(
            for: [remoteFolder],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            supportsRemoteSSH: false
        )
        #expect(ftpMenu.items.contains { $0.title == openTerminalTitle } == false)
        #expect(ftpMenu.items.contains { $0.title == openExternalTitle } == false)
        #expect(ftpMenu.items.contains { $0.title == openRightTitle } == false)

        // 4. Cloud context never exposes remote SSH terminal items even if supportsRemoteSSH is true
        let cloudDir = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root")
        let cloudMenu = menuBuilder.buildMenu(
            for: [],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: false,
            isCloudDirectory: true,
            supportsRemoteSSH: true
        )
        #expect(cloudMenu.items.contains { $0.title == openTerminalTitle } == false)
        #expect(cloudMenu.items.contains { $0.title == openExternalTitle } == false)
        #expect(cloudMenu.items.contains { $0.title == openRightTitle } == false)
    }

    // MARK: - 13. Typed Termination State, Launch-Failure Banner & Recovery Actions

    @Test("Failed local, SSH, and Quick Launch starts render danger error banner, clear PTY/coalescer, and persist across tab switches")
    @MainActor
    func launchFailureBannerRenderingAndTabSwitchPersistence() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 480))
        defer { panel.terminateSession() }
        panel.layoutSubtreeIfNeeded()

        let normalExitCopy = GotooL10n.text(
            "terminal.exited.defaultMessage",
            defaultValue: "Terminal session ended · Press Return or click Restart"
        )

        // 1. Failed local launch
        let localError = FileOpError(message: "Local shell executable missing")
        let expectedLocalMsg = UserFacingErrorMapper.map(
            localError,
            action: GotooL10n.text("terminal.action.startTerminal", defaultValue: "Start Terminal")
        ).message
        panel.localLaunchOverrideForTesting = { _, _ in
            throw localError
        }
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")

        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerBorderWidthForTesting == DesignTokens.strokeRegular)
        #expect(panel.terminationBannerTextForTesting.contains(expectedLocalMsg))
        #expect(panel.terminationBannerTextForTesting != normalExitCopy)
        #expect(panel.activeSessionHasPTYForTesting == false)
        #expect(panel.activeSessionHasCoalescerForTesting == false)
        #expect(panel.isSecondaryRecoveryButtonVisibleForTesting == true)
        #expect(
            panel.secondaryRecoveryButtonTitleForTesting
                == GotooL10n.text("terminal.launchFailed.fallbackShellButton", defaultValue: "Fallback Shell")
        )

        // 2. Failed SSH launch
        let sshError = FileOpError(message: "SSH binary failed to spawn")
        let expectedSSHMsg = UserFacingErrorMapper.map(
            sshError,
            action: GotooL10n.text("terminal.action.startRemote", defaultValue: "Start Remote Connection")
        ).message
        panel.processLaunchOverrideForTesting = { _, _, _ in
            throw sshError
        }
        let sshTarget = SSHLaunchTarget.quickConnect(
            host: "ssh-fail.example.com",
            port: 22,
            username: "deploy",
            identityFile: nil,
            proxyJump: nil,
            remotePath: nil
        )
        let sshStarted = panel.openSSHSession(target: sshTarget, reuseExisting: false)
        #expect(sshStarted == false)
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerBorderWidthForTesting == DesignTokens.strokeRegular)
        #expect(panel.terminationBannerTextForTesting.contains(expectedSSHMsg))
        #expect(panel.terminationBannerTextForTesting != normalExitCopy)
        #expect(panel.activeSessionHasPTYForTesting == false)
        #expect(panel.activeSessionHasCoalescerForTesting == false)
        #expect(panel.isSecondaryRecoveryButtonVisibleForTesting == true)
        #expect(
            panel.secondaryRecoveryButtonTitleForTesting
                == GotooL10n.text("terminal.launchFailed.openExternalButton", defaultValue: "Open External")
        )

        // 3. Failed Quick Launch command
        let cmdError = FileOpError(message: "Quick Launch command spawn failed")
        let expectedCmdMsg = UserFacingErrorMapper.map(
            cmdError,
            action: GotooL10n.text("quickLaunch.action.runCommand", defaultValue: "Run Quick Launch command")
        ).message
        panel.processLaunchOverrideForTesting = { _, _, _ in
            throw cmdError
        }
        let cmdStarted = panel.openCommandSession(
            title: "Build",
            command: "echo hi",
            workingDirectory: dir,
            fontSize: 12
        )
        #expect(cmdStarted == false)
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerTextForTesting.contains(expectedCmdMsg))
        #expect(panel.activeSessionHasPTYForTesting == false)
        #expect(panel.activeSessionHasCoalescerForTesting == false)
        #expect(
            panel.secondaryRecoveryButtonTitleForTesting
                == GotooL10n.text("terminal.launchFailed.openExternalButton", defaultValue: "Open External")
        )

        // 4. Add a running tab and verify switching away and back preserves each failed tab's error banner
        panel.localLaunchOverrideForTesting = { _, _ in }
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        #expect(panel.isTerminationBannerVisibleForTesting == false)

        // Switch back to Quick Launch tab
        panel.selectPreviousSession()
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerTextForTesting.contains(expectedCmdMsg))
        #expect(panel.terminationBannerTextForTesting != normalExitCopy)

        // Switch back to SSH tab
        panel.selectPreviousSession()
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerTextForTesting.contains(expectedSSHMsg))
        #expect(panel.terminationBannerTextForTesting != normalExitCopy)

        // Switch back to Local failed tab
        panel.selectPreviousSession()
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)
        #expect(panel.terminationBannerTextForTesting.contains(expectedLocalMsg))
        #expect(panel.terminationBannerTextForTesting != normalExitCopy)
    }

    @Test("Secondary recovery button starts fallback /bin/zsh for failed local tabs and invokes external hooks for failed SSH and command tabs")
    @MainActor
    func launchFailureRecoveryActionsAndRestartReset() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 480))
        defer { panel.terminateSession() }
        panel.layoutSubtreeIfNeeded()

        // 1. Local launch failure -> Fallback Shell starts /bin/zsh in home directory
        var localLaunches: [(shell: String, directory: URL)] = []
        var shouldFailLocal = true
        panel.localLaunchOverrideForTesting = { shell, directory in
            localLaunches.append((shell, directory))
            if shouldFailLocal {
                throw FileOpError(message: "Broken local shell")
            }
        }
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        #expect(panel.isTerminationBannerErrorStyledForTesting == true)

        shouldFailLocal = false
        panel.clickSecondaryRecoveryButtonForTesting()
        #expect(localLaunches.count == 2)
        #expect(localLaunches[1].shell == "/bin/zsh")
        #expect(localLaunches[1].directory.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)
        #expect(panel.isTerminationBannerVisibleForTesting == false)

        // 2. SSH launch failure -> Open External invokes onOpenExternalSSH
        var externalSSHSpecs: [SSHProcessSpec] = []
        panel.onOpenExternalSSH = { externalSSHSpecs.append($0) }
        panel.processLaunchOverrideForTesting = { _, _, _ in
            throw FileOpError(message: "SSH launch error")
        }
        let sshTarget = SSHLaunchTarget.quickConnect(
            host: "recover.example.com",
            port: 2222,
            username: "ops",
            identityFile: nil,
            proxyJump: nil,
            remotePath: nil
        )
        _ = panel.openSSHSession(target: sshTarget, reuseExisting: false)
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        panel.clickSecondaryRecoveryButtonForTesting()
        #expect(externalSSHSpecs.count == 1)
        #expect(externalSSHSpecs[0].displayTitle.contains("recover.example.com"))

        // 3. Command launch failure -> Open External invokes onOpenInExternalTerminal
        var externalDirs: [URL] = []
        panel.onOpenInExternalTerminal = { externalDirs.append($0) }
        _ = panel.openCommandSession(
            title: "Run Tests",
            command: "swift test",
            workingDirectory: dir,
            fontSize: 12
        )
        #expect(panel.isTerminationBannerVisibleForTesting == true)
        panel.clickSecondaryRecoveryButtonForTesting()
        #expect(externalDirs.count == 1)
        #expect(externalDirs[0].standardizedFileURL.path == dir.standardizedFileURL.path)

        // 4. Restart button resets TerminationState to .running when retry succeeds
        panel.processLaunchOverrideForTesting = { _, _, _ in }
        panel.clickRestartBannerButtonForTesting()
        #expect(panel.isTerminationBannerVisibleForTesting == false)
    }

    @Test("Launch-failure banner switches buttons to icon-only with tooltips and zero overlap at 208pt and 220pt widths")
    @MainActor
    func launchFailureBannerCompactWidthNoOverlap() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 480))
        defer { panel.terminateSession() }

        panel.localLaunchOverrideForTesting = { _, _ in
            throw FileOpError(message: "Failed to start configured shell at /opt/homebrew/bin/missing-shell because the file does not exist")
        }
        panel.openNewLocalSession(in: dir, shell: "/bin/zsh")

        for width in [DesignTokens.previewCompactMinWidth, DesignTokens.previewMinWidth] {
            panel.frame = NSRect(x: 0, y: 0, width: width, height: 480)
            panel.layoutSubtreeIfNeeded()

            #expect(panel.isCompactHeaderModeForTesting == true)
            #expect(panel.isTerminationBannerVisibleForTesting == true)
            #expect(panel.isBannerActionCompactIconOnlyForTesting == true)
            #expect(!(panel.restartBannerButtonTooltipForTesting ?? "").isEmpty)
            #expect(!(panel.secondaryRecoveryButtonTooltipForTesting ?? "").isEmpty)

            let bannerBounds = panel.bannerBoundsForTesting
            let frames = panel.bannerElementFramesForTesting
            #expect(frames.count == 4)  // error icon, label, recovery button, restart button
            for i in 0..<frames.count {
                #expect(frames[i].width > 0)
                #expect(frames[i].minX >= -0.5)
                #expect(frames[i].maxX <= bannerBounds.width + 0.5)
                for j in (i + 1)..<frames.count {
                    #expect(!frames[i].intersects(frames[j]))
                }
            }
        }

        // Restoring standard width exits compact icon-only mode
        panel.frame = NSRect(x: 0, y: 0, width: 340, height: 480)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isCompactHeaderModeForTesting == false)
        #expect(panel.isBannerActionCompactIconOnlyForTesting == false)
    }
}
