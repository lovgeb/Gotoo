import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Developer Packages & AI Agents Plugins Tests", .serialized)
struct DeveloperPluginsAndBridgeTests {

    @MainActor
    private final class MockHostContext: PluginHostContext {
        var activeDir: URL?
        var chosenFolder: URL?
        var revealedURLs: [URL] = []
        var clipboardTexts: [String] = []
        var statusMessages: [(String, StatusSeverity)] = []

        func activeLocalDirectory() -> URL? { activeDir }

        func activeSelectedEntries() -> [FileEntry] { [] }

        func chooseFolder(defaultDirectory: URL?, title: String?) async -> URL? {
            chosenFolder
        }

        func revealFileInMiddlePane(at fileURL: URL) {
            revealedURLs.append(fileURL)
        }

        func showStatus(message: String, severity: StatusSeverity) {
            statusMessages.append((message, severity))
        }

        func writeClipboardText(_ text: String) {
            clipboardTexts.append(text)
        }

        func notifyPluginReminder(
            pluginID: String,
            pluginName: String,
            title: String,
            body: String,
            revealURL: URL?,
            urgent: Bool
        ) -> PluginReminderDeliveryResult {
            PluginReminderDeliveryResult(delivered: false, reason: "mock")
        }

        func pluginReminderPolicy() -> PluginReminderPolicySnapshot {
            PluginReminderPolicySnapshot(allowPluginReminders: false, style: .bubbleOnly, inQuietHours: false)
        }
    }

    private static func makeTempDir(prefix: String = "gotoo-dev-plugins-test") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("DeveloperPackageInspectorService parses Homebrew, npm, pip, pipx, Cargo, RubyGems, and Go outputs")
    func packageParsersProduceExpectedItems() throws {
        let brewJSON = """
            {
              "formulae": [
                {
                  "name": "ripgrep",
                  "desc": "Fast search tool",
                  "versions": { "stable": "14.1.0" },
                  "installed": [{ "version": "14.1.0", "installed_on_request": true }]
                },
                {
                  "name": "pcre2",
                  "versions": { "stable": "10.43" },
                  "installed": [{ "version": "10.43", "installed_on_request": false }]
                }
              ],
              "casks": [
                {
                  "token": "ghostty",
                  "installed": "1.1.0",
                  "desc": "Terminal emulator"
                }
              ]
            }
            """
        let brewItems = DeveloperPackageInspectorService.parseHomebrewJSON(Data(brewJSON.utf8), cellarBasePath: "/opt/homebrew/Cellar")
        #expect(brewItems.count == 3)
        let rg = try #require(brewItems.first(where: { $0.name == "ripgrep" }))
        #expect(rg.manager == .homebrew)
        #expect(rg.version == "14.1.0")
        #expect(rg.installReason == "explicit")
        #expect(rg.installPath == "/opt/homebrew/Cellar/ripgrep/14.1.0")
        #expect(rg.uninstallCommand == "brew uninstall ripgrep")
        let pcre = try #require(brewItems.first(where: { $0.name == "pcre2" }))
        #expect(pcre.installReason == "dependency")
        let ghostty = try #require(brewItems.first(where: { $0.name == "ghostty" }))
        #expect(ghostty.uninstallCommand == "brew uninstall --cask ghostty")

        let npmJSON = """
            {
              "dependencies": {
                "@openai/codex": { "version": "0.1.2" },
                "typescript": { "version": "5.8.2" }
              }
            }
            """
        let npmItems = DeveloperPackageInspectorService.parseNPMJSON(Data(npmJSON.utf8), globalRootPath: "/usr/local/lib/node_modules")
        #expect(npmItems.count == 2)
        #expect(npmItems[0].name == "@openai/codex")
        #expect(npmItems[0].uninstallCommand == "npm uninstall -g @openai/codex")
        #expect(npmItems[0].installPath == "/usr/local/lib/node_modules/@openai/codex")

        let pipJSON = #"[{"name":"ruff","version":"0.9.1"},{"name":"pytest","version":"8.3.4"}]"#
        let pipItems = DeveloperPackageInspectorService.parsePipJSON(Data(pipJSON.utf8))
        #expect(pipItems.count == 2)
        #expect(pipItems[0].uninstallCommand == "pip3 uninstall -y ruff")

        let pipxJSON = """
            {
              "venvs": {
                "httpie": {
                  "metadata": {
                    "main_package": { "package_version": "3.2.4" },
                    "venv_dir": "/Users/dev/.local/pipx/venvs/httpie"
                  }
                }
              }
            }
            """
        let pipxItems = DeveloperPackageInspectorService.parsePipxJSON(Data(pipxJSON.utf8))
        #expect(pipxItems.count == 1)
        #expect(pipxItems[0].version == "3.2.4")
        #expect(pipxItems[0].uninstallCommand == "pipx uninstall httpie")

        let cargoText = """
            bat v0.24.0:
                bat
            fd-find v10.2.0:
                fd
            """
        let cargoItems = DeveloperPackageInspectorService.parseCargoInstallList(cargoText, cargoBinDirectory: "/Users/dev/.cargo/bin")
        #expect(cargoItems.count == 2)
        #expect(cargoItems[0].name == "bat")
        #expect(cargoItems[0].version == "0.24.0")
        #expect(cargoItems[0].installPath == "/Users/dev/.cargo/bin/bat")
        #expect(cargoItems[0].uninstallCommand == "cargo uninstall bat")

        let gemText = """
            bundler (default: 2.5.11)
            cocoapods (1.16.2, 1.15.2)
            """
        let gemItems = DeveloperPackageInspectorService.parseRubyGemsList(gemText)
        #expect(gemItems.count == 2)
        #expect(gemItems[0].installReason == "default")
        #expect(gemItems[1].name == "cocoapods")
        #expect(gemItems[1].version == "1.16.2")
        #expect(gemItems[1].uninstallCommand == "gem uninstall cocoapods")

        let goMeta = """
            /Users/dev/go/bin/golangci-lint: go1.23.4
            \tpath\tgithub.com/golangci/golangci-lint/cmd/golangci-lint
            \tmod\tgithub.com/golangci/golangci-lint\tv1.62.2\th1:abc
            """
        let goItem = DeveloperPackageInspectorService.parseGoVersionMetadata(
            goMeta,
            binaryName: "golangci-lint",
            binaryPath: "/Users/dev/go/bin/golangci-lint",
            sizeBytes: 24_500_000
        )
        #expect(goItem.manager == .go)
        #expect(goItem.version == "v1.62.2")
        #expect(goItem.sizeBytes == 24_500_000)
        #expect(goItem.description == "github.com/golangci/golangci-lint")
    }

    @Test("AIAgentWorkspaceInspectorService parses lsof localhost listeners and filters protected processes")
    func lsofLocalhostParsingAndSafety() {
        let sampleLsof = """
            p12345
            cnode
            Lalice
            u501
            n127.0.0.1:3000
            p12345
            cnode
            Lalice
            u501
            n[::1]:3000
            p22222
            cpython3
            Lalice
            u501
            n*:8000
            p33333
            cControlCenter
            Lalice
            u501
            n*:7000
            p44444
            cpostgres
            Lroot
            u0
            n127.0.0.1:5432
            p55555
            cnginx
            Lalice
            u501
            n10.0.0.5:8080
            """

        let servers = AIAgentWorkspaceInspectorService.parseLsofListeners(sampleLsof, currentUID: 501, selfPID: 99999)
        #expect(servers.count == 4)

        let nodeSrv = servers.first(where: { $0.port == 3000 })
        #expect(nodeSrv?.processName == "node")
        #expect(nodeSrv?.canStop == true)
        #expect(nodeSrv?.url == "http://localhost:3000")

        let pySrv = servers.first(where: { $0.port == 8000 })
        #expect(pySrv?.canStop == true)

        let ccSrv = servers.first(where: { $0.port == 7000 })
        #expect(ccSrv?.canStop == false)

        let rootSrv = servers.first(where: { $0.port == 5432 })
        #expect(rootSrv?.canStop == false)

        // Non-localhost bound IP (10.0.0.5) must be excluded
        #expect(servers.contains(where: { $0.port == 8080 }) == false)
    }

    @Test("AIAgentWorkspaceInspectorService discovers per-project configs, parses JSON & TOML MCP servers without leaking env values, and copies setup safely")
    func workspaceAgentDiscoveryMCPAndCopy() throws {
        let root = try Self.makeTempDir(prefix: "gotoo-agents-workspace")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectA = root.appendingPathComponent("ProjectA", isDirectory: true)
        let projectB = root.appendingPathComponent("ProjectB", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: projectA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        try Data("# Claude Instructions".utf8).write(to: projectA.appendingPathComponent("CLAUDE.md"))
        try Data("# Codex Instructions".utf8).write(to: projectA.appendingPathComponent("AGENTS.md"))
        try Data("# Gemini Instructions".utf8).write(to: projectA.appendingPathComponent("GEMINI.md"))
        try Data("Always use Swift 6".utf8).write(to: projectA.appendingPathComponent(".cursorrules"))

        let githubDir = projectA.appendingPathComponent(".github", isDirectory: true)
        try FileManager.default.createDirectory(at: githubDir, withIntermediateDirectories: true)
        try Data("# Copilot".utf8).write(to: githubDir.appendingPathComponent("copilot-instructions.md"))

        let mcpJSON = """
            {
              "mcpServers": {
                "gotoo": {
                  "command": "/Applications/Gotoo.app/Contents/MacOS/Gotoo",
                  "args": ["--mcp-stdio"],
                  "env": { "SECRET_TOKEN": "super-secret-value" }
                }
              }
            }
            """
        try Data(mcpJSON.utf8).write(to: projectA.appendingPathComponent(".mcp.json"))

        let codexDir = projectA.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexTOML = """
            [mcp_servers.docs]
            command = "npx"
            args = ["-y", "@modelcontextprotocol/server-filesystem"]

            [mcp_servers.docs.env]
            API_KEY = "do-not-expose"
            """
        try Data(codexTOML.utf8).write(to: codexDir.appendingPathComponent("config.toml"))

        let report = AIAgentWorkspaceInspectorService.inspectWorkspace(
            workspaceDirectory: projectA,
            homeDirectory: fakeHome,
            includeGlobalMCP: true
        )

        let discoveredAgents = Set(report.configs.map(\.agent))
        #expect(discoveredAgents.contains(.claudeCode))
        #expect(discoveredAgents.contains(.codex))
        #expect(discoveredAgents.contains(.cursor))
        #expect(discoveredAgents.contains(.geminiCLI))
        #expect(discoveredAgents.contains(.copilot))

        let gotooCard = try #require(report.mcpServers.first(where: { $0.name == "gotoo" }))
        #expect(gotooCard.scope == "workspace")
        #expect(gotooCard.transport == "stdio")
        #expect(gotooCard.envKeys == ["SECRET_TOKEN"])

        let docsCard = try #require(report.mcpServers.first(where: { $0.name == "docs" }))
        #expect(docsCard.clientId == "codex")
        #expect(docsCard.args == ["-y", "@modelcontextprotocol/server-filesystem"])
        #expect(docsCard.envKeys == ["API_KEY"])

        // Copy setup to ProjectB
        let copyResult = try AIAgentWorkspaceInspectorService.copyAgentSetup(
            from: projectA,
            to: projectB,
            relativePaths: ["CLAUDE.md", ".mcp.json"],
            overwrite: false
        ).get()
        #expect(Set(copyResult.copiedPaths) == Set(["CLAUDE.md", ".mcp.json"]))
        #expect(FileManager.default.fileExists(atPath: projectB.appendingPathComponent("CLAUDE.md").path))
        #expect(FileManager.default.fileExists(atPath: projectB.appendingPathComponent(".mcp.json").path))

        // Reject copying unrecognized or traversal paths
        let traversalResult = AIAgentWorkspaceInspectorService.copyAgentSetup(
            from: projectA,
            to: projectB,
            relativePaths: ["../secret.txt"],
            overwrite: false
        )
        switch traversalResult {
        case .success:
            Issue.record("Expected traversal path to be rejected")
        case .failure(let error):
            #expect(error.code == "unsafe_path")
        }
    }

    @MainActor
    @Test("PluginManager loads com.gotoo.packages and com.gotoo.ai-agents with localized en/zh-Hans metadata and sensitive permissions")
    func builtInPluginsDiscoveryAndSensitivePermissions() throws {
        #expect(PluginPermission.systemPackagesRead.isSensitive == true)
        #expect(PluginPermission.systemLocalhostRead.isSensitive == true)
        #expect(PluginPermission.systemLocalhostStop.isSensitive == true)
        #expect(PluginPermission.agentsConfigRead.isSensitive == true)
        #expect(PluginPermission.agentsConfigWrite.isSensitive == true)
        #expect(PluginPermission.agentsLaunch.isSensitive == true)

        PluginManager.shared.reloadAll()
        let packagesPlugin = try #require(PluginManager.shared.plugin(id: "com.gotoo.packages"))
        let agentsPlugin = try #require(PluginManager.shared.plugin(id: "com.gotoo.ai-agents"))

        #expect(packagesPlugin.source == .builtIn)
        #expect(packagesPlugin.hasRightPanelTab)
        #expect(packagesPlugin.manifest.localizedName(for: "en") == "Packages")
        #expect(packagesPlugin.manifest.localizedName(for: "zh-Hans") == "软件包")
        #expect(packagesPlugin.manifest.hasPermission(.systemPackagesRead))

        #expect(agentsPlugin.source == .builtIn)
        #expect(agentsPlugin.hasRightPanelTab)
        #expect(agentsPlugin.manifest.localizedName(for: "en") == "AI Agents")
        #expect(agentsPlugin.manifest.localizedName(for: "zh-Hans") == "AI 代理")
        #expect(agentsPlugin.manifest.hasPermission(.systemLocalhostRead))
        #expect(agentsPlugin.manifest.hasPermission(.systemLocalhostStop))
        #expect(agentsPlugin.manifest.hasPermission(.agentsConfigRead))
        #expect(agentsPlugin.manifest.hasPermission(.agentsConfigWrite))
        #expect(agentsPlugin.manifest.hasPermission(.agentsLaunch))
    }

    @MainActor
    @Test("PluginBridgeHandler enforces permission gating, stop confirmation, and folder authorization for new RPCs")
    func bridgePermissionGatingAndConfirmation() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-gating")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("Project", isDirectory: true)
        let targetDir = root.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let host = MockHostContext()
        host.activeDir = projectDir
        host.chosenFolder = targetDir

        let minimalManifest = PluginManifest(
            id: "com.example.unprivileged",
            name: "Unprivileged",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [.themeRead]
        )
        let minimalPlugin = LoadedPlugin(
            manifest: minimalManifest,
            rootURL: root,
            source: .installed,
            isEnabled: true
        )
        let deniedHandler = PluginBridgeHandler(
            plugin: minimalPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-denied", isDirectory: true)
        )

        for method in ["packages.inspect", "localhost.list", "localhost.stop", "agents.inspect", "agents.copySetup"] {
            let res = await deniedHandler.handleRequest(method: method, params: [:])
            switch res {
            case .success:
                Issue.record("Expected \(method) to be denied without permission")
            case .failure(let error):
                #expect(error.code == "permission_denied")
            }
        }

        // Built-in privileged plugin with mocked executors
        let fullManifest = PluginManifest(
            id: "com.gotoo.test-dev",
            name: "Dev Test",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [
                .systemPackagesRead,
                .systemLocalhostRead,
                .systemLocalhostStop,
                .agentsConfigRead,
                .workspaceChooseFolder,
                .clipboardWrite,
            ]
        )
        let fullPlugin = LoadedPlugin(
            manifest: fullManifest,
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: fullPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-full", isDirectory: true)
        )
        handler.packagesInspectorForTesting = { _ in
            PackageInspectionReport(
                scannedAt: "2026-01-01T00:00:00Z",
                managers: [
                    PackageManagerSummary(manager: .homebrew, available: true, packageCount: 1, totalSizeBytes: 1024)
                ],
                packages: [
                    DeveloperPackageItem(
                        id: "homebrew:jq",
                        name: "jq",
                        manager: .homebrew,
                        version: "1.7.1",
                        sizeBytes: 1024,
                        uninstallCommand: "brew uninstall jq"
                    )
                ]
            )
        }
        handler.localhostListerForTesting = {
            [
                LocalhostServerItem(
                    pid: 4242,
                    processName: "vite",
                    port: 5173,
                    host: "127.0.0.1",
                    url: "http://localhost:5173",
                    canStop: true
                )
            ]
        }
        handler.localhostStopperForTesting = { pid, _ in
            LocalhostStopResult(stopped: true, pid: pid, message: "Stopped vite on port 5173")
        }
        handler.agentSetupCopierForTesting = { _, dst, rels, _ in
            .success(AgentSetupCopyResult(copiedPaths: rels ?? ["CLAUDE.md"], skippedPaths: [], destinationDirectory: dst.path))
        }

        // packages.inspect succeeds
        let pkgPayload = try await handler.handleRequest(method: "packages.inspect", params: [:]).get()
        #expect(pkgPayload["totalPackageCount"] as? Int == 1)

        // localhost.list succeeds
        let listPayload = try await handler.handleRequest(method: "localhost.list", params: [:]).get()
        let listedServers = try #require(listPayload["servers"] as? [[String: Any]])
        #expect(listedServers.count == 1)
        #expect(listedServers[0]["port"] as? Int == 5173)

        // localhost.stop without confirmation is rejected
        let unconfirmedStop = await handler.handleRequest(method: "localhost.stop", params: ["pid": 4242, "port": 5173])
        switch unconfirmedStop {
        case .success:
            Issue.record("Expected localhost.stop without confirmed=true to fail")
        case .failure(let error):
            #expect(error.code == "confirmation_required")
        }

        // localhost.stop with confirmation succeeds
        let confirmedStop = try await handler.handleRequest(
            method: "localhost.stop",
            params: ["pid": 4242, "port": 5173, "confirmed": true]
        ).get()
        #expect(confirmedStop["stopped"] as? Bool == true)

        // agents.copySetup before chooseFolder is rejected
        let unauthorizedCopy = await handler.handleRequest(
            method: "agents.copySetup",
            params: ["destinationDirectory": targetDir.path]
        )
        switch unauthorizedCopy {
        case .success:
            Issue.record("Expected agents.copySetup to require chooseFolder authorization")
        case .failure(let error):
            #expect(error.code == "directory_not_authorized")
        }

        // Authorize via workspace.chooseFolder, then agents.copySetup succeeds
        let chosenPayload = try await handler.handleRequest(method: "workspace.chooseFolder", params: [:]).get()
        let chosenPath = try #require(chosenPayload["path"] as? String)
        let copyPayload = try await handler.handleRequest(
            method: "agents.copySetup",
            params: ["destinationDirectory": chosenPath, "relativePaths": ["CLAUDE.md"]]
        ).get()
        #expect(copyPayload["copiedPaths"] as? [String] == ["CLAUDE.md"])
    }

    private actor ProbeConcurrencyTracker {
        private var current = 0
        private var peak = 0
        private var total = 0

        func enter() {
            current += 1
            total += 1
            if current > peak {
                peak = current
            }
        }

        func leave() {
            current -= 1
        }

        func snapshot() -> (peak: Int, total: Int) {
            (peak, total)
        }
    }

    private actor InspectionInvocationCounter {
        private var count = 0

        func increment() -> Int {
            count += 1
            return count
        }

        func value() -> Int {
            count
        }
    }

    @Test("DeveloperPackageInspectorService offloads install size enrichment and computes directory and file sizes")
    func offloadedEnrichInstallSizesComputesExpectedBytes() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-pkg-sizing")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirPkg = root.appendingPathComponent("dir-pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: dirPkg, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: dirPkg.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 2048).write(to: dirPkg.appendingPathComponent("b.bin"))

        let filePkg = root.appendingPathComponent("single-bin")
        try Data(repeating: 0x43, count: 1024).write(to: filePkg)

        let missingPath = root.appendingPathComponent("does-not-exist").path

        let items = [
            DeveloperPackageItem(
                id: "homebrew:dir-pkg",
                name: "dir-pkg",
                manager: .homebrew,
                version: "1.0.0",
                sizeBytes: nil,
                installPath: dirPkg.path,
                uninstallCommand: "brew uninstall dir-pkg"
            ),
            DeveloperPackageItem(
                id: "cargo:single-bin",
                name: "single-bin",
                manager: .cargo,
                version: "0.2.0",
                sizeBytes: nil,
                installPath: filePkg.path,
                uninstallCommand: "cargo uninstall single-bin"
            ),
            DeveloperPackageItem(
                id: "npm:presized",
                name: "presized",
                manager: .npm,
                version: "3.0.0",
                sizeBytes: 12_345,
                installPath: dirPkg.path,
                uninstallCommand: "npm uninstall -g presized"
            ),
            DeveloperPackageItem(
                id: "pipx:missing",
                name: "missing",
                manager: .pipx,
                version: "0.1.0",
                sizeBytes: nil,
                installPath: missingPath,
                uninstallCommand: "pipx uninstall missing"
            ),
        ]

        let enriched = await DeveloperPackageInspectorService.enrichInstallSizes(items)
        #expect(enriched.count == 4)
        let dirSize = try #require(enriched[0].sizeBytes)
        #expect(dirSize >= 6144)
        let fileSize = try #require(enriched[1].sizeBytes)
        #expect(fileSize >= 1024)
        #expect(enriched[2].sizeBytes == 12_345)
        #expect(enriched[3].sizeBytes == nil)
    }

    @Test("DeveloperPackageInspectorService bounds parallel Go probes to 8 concurrent tasks and improves wall-clock latency")
    func boundedParallelGoProbesAndWallClockTiming() async {
        let binaryCount = 24
        let binaries: [DeveloperPackageInspectorService.GoBinaryEntry] = (0..<binaryCount).map { index in
            let name = String(format: "tool-%02d", index)
            return DeveloperPackageInspectorService.GoBinaryEntry(
                url: URL(fileURLWithPath: "/tmp/fake-go/bin/\(name)"),
                sizeBytes: Int64(1000 + index)
            )
        }

        let probeDelay: Duration = .milliseconds(25)
        let clock = ContinuousClock()

        let sequentialStart = clock.now
        let sequentialItems = await DeveloperPackageInspectorService.probeGoBinaries(
            binaries,
            maxConcurrency: 1
        ) { url in
            try? await Task.sleep(for: probeDelay)
            let name = url.lastPathComponent
            return """
                \(url.path): go1.24.0
                \tmod\tgithub.com/example/\(name)\tv1.0.0\th1:abc
                """
        }
        let sequentialDuration = clock.now - sequentialStart

        let tracker = ProbeConcurrencyTracker()
        let parallelStart = clock.now
        let parallelItems = await DeveloperPackageInspectorService.probeGoBinaries(
            binaries,
            maxConcurrency: DeveloperPackageInspectorService.maxConcurrentGoProbes
        ) { url in
            await tracker.enter()
            try? await Task.sleep(for: probeDelay)
            await tracker.leave()
            let name = url.lastPathComponent
            return """
                \(url.path): go1.24.0
                \tmod\tgithub.com/example/\(name)\tv1.0.0\th1:abc
                """
        }
        let parallelDuration = clock.now - parallelStart

        let stats = await tracker.snapshot()
        #expect(stats.total == binaryCount)
        #expect(stats.peak <= DeveloperPackageInspectorService.maxConcurrentGoProbes)
        #expect(stats.peak >= 2)
        #expect(parallelItems == sequentialItems)
        #expect(parallelItems.count == binaryCount)
        #expect(parallelItems.first?.name == "tool-00")
        #expect(parallelItems.last?.name == "tool-23")
        #expect(parallelItems.first?.version == "v1.0.0")
        #expect(parallelDuration < sequentialDuration)
    }

    @MainActor
    @Test("PluginBridgeHandler coalesces concurrent packages.inspect calls per normalized manager list and clears slot after completion")
    func bridgeCoalescesConcurrentPackagesInspectRequests() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-coalesce")
        defer { try? FileManager.default.removeItem(at: root) }

        let host = MockHostContext()
        let manifest = PluginManifest(
            id: "com.gotoo.test-coalesce",
            name: "Coalesce Test",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [.systemPackagesRead]
        )
        let plugin = LoadedPlugin(
            manifest: manifest,
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: plugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data", isDirectory: true)
        )

        let counter = InspectionInvocationCounter()
        handler.packagesInspectorForTesting = { managers in
            let invocation = await counter.increment()
            try? await Task.sleep(for: .milliseconds(50))
            let summaryManager = managers.first ?? .homebrew
            return PackageInspectionReport(
                scannedAt: "2026-01-01T00:00:0\(invocation)Z",
                managers: [
                    PackageManagerSummary(manager: summaryManager, available: true, packageCount: invocation, totalSizeBytes: 512)
                ],
                packages: [
                    DeveloperPackageItem(
                        id: "\(summaryManager.rawValue):pkg-\(invocation)",
                        name: "pkg-\(invocation)",
                        manager: summaryManager,
                        version: "1.0.\(invocation)",
                        sizeBytes: 512,
                        uninstallCommand: "echo \(invocation)"
                    )
                ]
            )
        }

        // Equivalent default / full-list requests coalesce into a single scan.
        let req1 = Task { @MainActor in
            try await handler.handleRequest(method: "packages.inspect", params: [:]).get()["scannedAt"] as? String
        }
        let req2 = Task { @MainActor in
            try await handler.handleRequest(method: "packages.inspect", params: ["managers": []]).get()["scannedAt"] as? String
        }
        let req3 = Task { @MainActor in
            try await handler.handleRequest(
                method: "packages.inspect",
                params: ["managers": ["go", "homebrew", "npm", "pip", "pipx", "cargo", "rubygems"]]
            ).get()["scannedAt"] as? String
        }
        let scannedAt1 = try await req1.value
        let scannedAt2 = try await req2.value
        let scannedAt3 = try await req3.value
        let countAfterFullCoalesce = await counter.value()
        #expect(countAfterFullCoalesce == 1)
        #expect(scannedAt1 == scannedAt2)
        #expect(scannedAt2 == scannedAt3)

        // Normalized subset requests coalesce with each other, while a distinct subset runs independently.
        let subA = Task { @MainActor in
            try await handler.handleRequest(method: "packages.inspect", params: ["managers": ["npm", "homebrew"]]).get()["scannedAt"] as? String
        }
        let subB = Task { @MainActor in
            try await handler.handleRequest(method: "packages.inspect", params: ["managers": ["homebrew", "npm", "npm"]]).get()["scannedAt"] as? String
        }
        let subC = Task { @MainActor in
            try await handler.handleRequest(method: "packages.inspect", params: ["managers": ["go"]]).get()["scannedAt"] as? String
        }
        let scannedAtA = try await subA.value
        let scannedAtB = try await subB.value
        _ = try await subC.value
        let countAfterSubsetCoalesce = await counter.value()
        #expect(countAfterSubsetCoalesce == 3)
        #expect(scannedAtA == scannedAtB)

        // After completion, the in-flight slot is cleared so a subsequent scan runs fresh.
        let followUp = try await handler.handleRequest(method: "packages.inspect", params: [:]).get()
        let countAfterFollowUp = await counter.value()
        #expect(countAfterFollowUp == 4)
        #expect(followUp["scannedAt"] as? String == "2026-01-01T00:00:04Z")
    }

    @Test("PackageManagerSummary serializes status and errorMessage and preserves default status inference")
    func packageManagerSummaryBridgeSerialization() throws {
        let okSummary = PackageManagerSummary(
            manager: .homebrew,
            available: true,
            packageCount: 3,
            totalSizeBytes: 2048
        )
        #expect(okSummary.status == .ok)
        #expect(okSummary.errorMessage == nil)
        let okDict = okSummary.toBridgeDictionary()
        #expect(okDict["status"] as? String == "ok")
        #expect(okDict["errorMessage"] is NSNull)

        let unavailableSummary = PackageManagerSummary(
            manager: .pipx,
            available: false,
            packageCount: 0,
            totalSizeBytes: 0
        )
        #expect(unavailableSummary.status == .unavailable)
        let unavailableDict = unavailableSummary.toBridgeDictionary()
        #expect(unavailableDict["status"] as? String == "unavailable")
        #expect(unavailableDict["errorMessage"] is NSNull)

        let timedOutSummary = PackageManagerSummary(
            manager: .npm,
            available: true,
            packageCount: 0,
            totalSizeBytes: 0,
            status: .timedOut,
            errorMessage: "Command timed out"
        )
        let timedOutDict = timedOutSummary.toBridgeDictionary()
        #expect(timedOutDict["status"] as? String == "timed_out")
        #expect(timedOutDict["errorMessage"] as? String == "Command timed out")

        let failedSummary = PackageManagerSummary(
            manager: .cargo,
            available: true,
            packageCount: 0,
            totalSizeBytes: 0,
            status: .failed,
            errorMessage: "permission denied"
        )
        let failedDict = failedSummary.toBridgeDictionary()
        #expect(failedDict["status"] as? String == "failed")
        #expect(failedDict["errorMessage"] as? String == "permission denied")
    }

    @Test("DeveloperPackageInspectorService classifies timeout, cancellation, launch errors, non-zero exits, and valid npm JSON")
    func processFailureClassificationAndNPMJSONValidation() {
        let timeoutResult = AsyncProcessResult(
            terminationStatus: -1,
            stdout: Data(),
            stderr: Data(),
            timedOut: true
        )
        let timeoutClass = DeveloperPackageInspectorService.classifyProcessFailure(timeoutResult)
        #expect(timeoutClass.status == .timedOut)
        #expect(timeoutClass.errorMessage == "Command timed out")

        let cancelledResult = AsyncProcessResult(
            terminationStatus: -1,
            stdout: Data(),
            stderr: Data(),
            cancelled: true
        )
        let cancelledClass = DeveloperPackageInspectorService.classifyProcessFailure(cancelledResult)
        #expect(cancelledClass.status == .failed)
        #expect(cancelledClass.errorMessage == "Command cancelled")

        let launchResult = AsyncProcessResult(
            terminationStatus: -1,
            stdout: Data(),
            stderr: Data(),
            launchError: NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(EACCES),
                userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"]
            )
        )
        let launchClass = DeveloperPackageInspectorService.classifyProcessFailure(launchResult)
        #expect(launchClass.status == .failed)
        #expect(launchClass.errorMessage == "Operation not permitted")

        let stderrResult = AsyncProcessResult(
            terminationStatus: 1,
            stdout: Data(),
            stderr: Data("\n  brew: database locked  \nsecond line".utf8)
        )
        let stderrClass = DeveloperPackageInspectorService.classifyProcessFailure(stderrResult)
        #expect(stderrClass.status == .failed)
        #expect(stderrClass.errorMessage == "brew: database locked")

        let exitCodeResult = AsyncProcessResult(
            terminationStatus: 2,
            stdout: Data(),
            stderr: Data()
        )
        let exitCodeClass = DeveloperPackageInspectorService.classifyProcessFailure(exitCodeResult)
        #expect(exitCodeClass.status == .failed)
        #expect(exitCodeClass.errorMessage == "Command exited with status 2")

        let validPeerWarningJSON = Data(
            #"{"dependencies":{"typescript":{"version":"5.8.2"}},"problems":["peer dep missing"]}"#.utf8
        )
        #expect(DeveloperPackageInspectorService.hasValidNPMListJSON(validPeerWarningJSON) == true)
        #expect(DeveloperPackageInspectorService.hasValidNPMListJSON(Data("{}".utf8)) == true)
        #expect(
            DeveloperPackageInspectorService.hasValidNPMListJSON(
                Data(#"{"error":{"code":"EACCES","summary":"permission denied"}}"#.utf8)
            ) == false
        )
        #expect(DeveloperPackageInspectorService.hasValidNPMListJSON(Data()) == false)
    }

    @MainActor
    @Test("PluginBridgeHandler packages.inspect propagates failed and timed_out manager status metadata")
    func bridgePackagesInspectPropagatesFailedManagers() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-pkg-errors")
        defer { try? FileManager.default.removeItem(at: root) }

        let host = MockHostContext()
        let manifest = PluginManifest(
            id: "com.gotoo.test-packages-errors",
            name: "Packages Errors Test",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [.systemPackagesRead]
        )
        let plugin = LoadedPlugin(
            manifest: manifest,
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: plugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data", isDirectory: true)
        )
        handler.packagesInspectorForTesting = { _ in
            PackageInspectionReport(
                scannedAt: "2026-01-01T00:00:00Z",
                managers: [
                    PackageManagerSummary(
                        manager: .homebrew,
                        available: true,
                        packageCount: 1,
                        totalSizeBytes: 1024,
                        status: .ok,
                        errorMessage: nil
                    ),
                    PackageManagerSummary(
                        manager: .npm,
                        available: true,
                        packageCount: 0,
                        totalSizeBytes: 0,
                        status: .timedOut,
                        errorMessage: "Command timed out"
                    ),
                    PackageManagerSummary(
                        manager: .pip,
                        available: true,
                        packageCount: 0,
                        totalSizeBytes: 0,
                        status: .failed,
                        errorMessage: "pip3: broken environment"
                    ),
                ],
                packages: [
                    DeveloperPackageItem(
                        id: "homebrew:jq",
                        name: "jq",
                        manager: .homebrew,
                        version: "1.7.1",
                        sizeBytes: 1024,
                        uninstallCommand: "brew uninstall jq"
                    )
                ]
            )
        }

        let payload = try await handler.handleRequest(method: "packages.inspect", params: [:]).get()
        let managers = try #require(payload["managers"] as? [[String: Any]])
        #expect(managers.count == 3)

        let brew = try #require(managers.first(where: { $0["id"] as? String == "homebrew" }))
        #expect(brew["status"] as? String == "ok")
        #expect(brew["errorMessage"] is NSNull)

        let npm = try #require(managers.first(where: { $0["id"] as? String == "npm" }))
        #expect(npm["status"] as? String == "timed_out")
        #expect(npm["errorMessage"] as? String == "Command timed out")

        let pip = try #require(managers.first(where: { $0["id"] as? String == "pip" }))
        #expect(pip["status"] as? String == "failed")
        #expect(pip["errorMessage"] as? String == "pip3: broken environment")
    }

    @Test("DeveloperPackageInspectorService detects Homebrew orphan dependencies, cask roots, multi-keg installs, and custom taps")
    func homebrewOrphanGraphAndMultiKegDetection() throws {
        let brewJSON = """
            {
              "formulae": [
                {
                  "name": "ripgrep",
                  "full_name": "homebrew/core/ripgrep",
                  "tap": "homebrew/core",
                  "desc": "Fast search tool",
                  "dependencies": ["pcre2"],
                  "versions": { "stable": "14.1.0" },
                  "installed": [{
                    "version": "14.1.0",
                    "installed_on_request": true,
                    "runtime_dependencies": [{ "full_name": "pcre2" }]
                  }]
                },
                {
                  "name": "pcre2",
                  "tap": "homebrew/core",
                  "dependencies": ["zlib"],
                  "versions": { "stable": "10.43" },
                  "installed": [{ "version": "10.43", "installed_on_request": false }]
                },
                {
                  "name": "zlib",
                  "tap": "homebrew/core",
                  "versions": { "stable": "1.3.1" },
                  "installed": [{ "version": "1.3.1", "installed_on_request": false }]
                },
                {
                  "name": "orphan-parent",
                  "tap": "homebrew/core",
                  "dependencies": ["orphan-child"],
                  "versions": { "stable": "1.0.0" },
                  "installed": [{ "version": "1.0.0", "installed_on_request": false }]
                },
                {
                  "name": "orphan-child",
                  "tap": "homebrew/core",
                  "versions": { "stable": "0.5.0" },
                  "installed": [{ "version": "0.5.0", "installed_on_request": false }]
                },
                {
                  "name": "cask-dep-tool",
                  "tap": "homebrew/core",
                  "versions": { "stable": "2.0.0" },
                  "installed": [{ "version": "2.0.0", "installed_on_request": false }]
                },
                {
                  "name": "bun",
                  "full_name": "oven-sh/bun/bun",
                  "tap": "oven-sh/bun",
                  "versions": { "stable": "1.2.0" },
                  "installed": [
                    { "version": "1.1.0", "installed_on_request": true },
                    { "version": "1.2.0", "installed_on_request": true }
                  ]
                }
              ],
              "casks": [
                {
                  "token": "ghostty",
                  "tap": "homebrew/cask",
                  "installed": "1.1.0",
                  "depends_on": { "formula": ["cask-dep-tool"] },
                  "artifacts": [{ "app": ["Ghostty.app"] }]
                }
              ]
            }
            """
        let data = Data(brewJSON.utf8)
        let items = DeveloperPackageInspectorService.parseHomebrewJSON(data, cellarBasePath: "/opt/homebrew/Cellar")
        #expect(items.count == 8)

        let ripgrep = try #require(items.first(where: { $0.name == "ripgrep" }))
        #expect(ripgrep.isOrphanDependency == false)
        #expect(ripgrep.tap == "homebrew/core")

        // Direct and transitive dependencies of an explicit formula are not orphans.
        let pcre2 = try #require(items.first(where: { $0.name == "pcre2" }))
        #expect(pcre2.isOrphanDependency == false)
        let zlib = try #require(items.first(where: { $0.name == "zlib" }))
        #expect(zlib.isOrphanDependency == false)

        // Unreachable dependency chain is flagged as orphaned.
        let orphanParent = try #require(items.first(where: { $0.name == "orphan-parent" }))
        #expect(orphanParent.isOrphanDependency == true)
        let orphanChild = try #require(items.first(where: { $0.name == "orphan-child" }))
        #expect(orphanChild.isOrphanDependency == true)

        // Formula depended on by an installed cask is protected from orphan detection.
        let caskDep = try #require(items.first(where: { $0.name == "cask-dep-tool" }))
        #expect(caskDep.isOrphanDependency == false)

        // Multi-keg formula is flagged as a duplicate group and preserves custom tap.
        let bun = try #require(items.first(where: { $0.name == "bun" }))
        #expect(bun.duplicateGroupKey == "bun")
        #expect(bun.tap == "oven-sh/bun")

        // Cask app artifact extraction works without extra subprocesses.
        let appNames = DeveloperPackageInspectorService.parseHomebrewCaskAppNames(data)
        #expect(appNames["homebrew-cask:ghostty"] == ["Ghostty.app"])
    }

    @Test("DeveloperPackageInspectorService groups versioned formulae, multi-keg installs, and cross-manager duplicates")
    func duplicateVersionGroupingAcrossManagers() throws {
        #expect(DeveloperPackageInspectorService.normalizedDuplicateBaseName("node@24") == "node")
        #expect(DeveloperPackageInspectorService.normalizedDuplicateBaseName("python@3.12") == "python")
        #expect(DeveloperPackageInspectorService.normalizedDuplicateBaseName("@openai/codex") == "@openai/codex")

        let input = [
            DeveloperPackageItem(
                id: "homebrew:node",
                name: "node",
                manager: .homebrew,
                version: "23.0.0",
                uninstallCommand: "brew uninstall node"
            ),
            DeveloperPackageItem(
                id: "homebrew:node@24",
                name: "node@24",
                manager: .homebrew,
                version: "24.1.0",
                uninstallCommand: "brew uninstall node@24"
            ),
            DeveloperPackageItem(
                id: "homebrew:ripgrep",
                name: "ripgrep",
                manager: .homebrew,
                version: "14.1.0",
                uninstallCommand: "brew uninstall ripgrep"
            ),
            DeveloperPackageItem(
                id: "cargo:ripgrep",
                name: "ripgrep",
                manager: .cargo,
                version: "14.1.0",
                uninstallCommand: "cargo uninstall ripgrep"
            ),
            DeveloperPackageItem(
                id: "homebrew:git",
                name: "git",
                manager: .homebrew,
                version: "2.46.0",
                uninstallCommand: "brew uninstall git",
                duplicateGroupKey: "git"
            ),
            DeveloperPackageItem(
                id: "npm:typescript",
                name: "typescript",
                manager: .npm,
                version: "5.8.2",
                uninstallCommand: "npm uninstall -g typescript"
            ),
        ]

        let annotated = DeveloperPackageInspectorService.annotateDuplicates(input)
        let node = try #require(annotated.first(where: { $0.id == "homebrew:node" }))
        let node24 = try #require(annotated.first(where: { $0.id == "homebrew:node@24" }))
        let rgBrew = try #require(annotated.first(where: { $0.id == "homebrew:ripgrep" }))
        let rgCargo = try #require(annotated.first(where: { $0.id == "cargo:ripgrep" }))
        let git = try #require(annotated.first(where: { $0.id == "homebrew:git" }))
        let ts = try #require(annotated.first(where: { $0.id == "npm:typescript" }))

        #expect(node.duplicateGroupKey == "node")
        #expect(node24.duplicateGroupKey == "node")
        #expect(rgBrew.duplicateGroupKey == "ripgrep")
        #expect(rgCargo.duplicateGroupKey == "ripgrep")
        #expect(git.duplicateGroupKey == "git")
        #expect(ts.duplicateGroupKey == nil)
    }

    @Test("DeveloperPackageInspectorService classifies 90-day unused threshold and handles missing timestamps gracefully")
    func unusedClassificationAndBridgeSerialization() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let days89Ago = now.addingTimeInterval(-89 * 86_400)
        let days90Ago = now.addingTimeInterval(-90 * 86_400)
        let days120Ago = now.addingTimeInterval(-120 * 86_400)

        #expect(DeveloperPackageInspectorService.classifyUnused(lastUsedAt: nil, referenceDate: now) == false)
        #expect(DeveloperPackageInspectorService.classifyUnused(lastUsedAt: days89Ago, referenceDate: now) == false)
        #expect(DeveloperPackageInspectorService.classifyUnused(lastUsedAt: days90Ago, referenceDate: now) == true)
        #expect(DeveloperPackageInspectorService.classifyUnused(lastUsedAt: days120Ago, referenceDate: now) == true)

        let item = DeveloperPackageItem(
            id: "homebrew:old-tool",
            name: "old-tool",
            manager: .homebrew,
            version: "1.0.0",
            installReason: "dependency",
            uninstallCommand: "brew uninstall old-tool",
            isOrphanDependency: true,
            duplicateGroupKey: "old-tool",
            lastUsedAt: "2026-01-01T00:00:00Z",
            isUnused: true,
            tap: "homebrew/core"
        )
        let dict = item.toBridgeDictionary()
        #expect(dict["isOrphanDependency"] as? Bool == true)
        #expect(dict["duplicateGroupKey"] as? String == "old-tool")
        #expect(dict["lastUsedAt"] as? String == "2026-01-01T00:00:00Z")
        #expect(dict["isUnused"] as? Bool == true)
        #expect(dict["tap"] as? String == "homebrew/core")

        let report = PackageInspectionReport(
            scannedAt: "2026-06-01T00:00:00Z",
            managers: [PackageManagerSummary(manager: .homebrew, available: true, packageCount: 1, totalSizeBytes: 0)],
            packages: [item]
        )
        #expect(report.orphanCount == 1)
        #expect(report.duplicateCount == 1)
        #expect(report.unusedCount == 1)
        let payload = report.toBridgePayload()
        #expect(payload["orphanCount"] as? Int == 1)
        #expect(payload["duplicateCount"] as? Int == 1)
        #expect(payload["unusedCount"] as? Int == 1)
    }

    @Test("DeveloperPackageInspectorService formats deterministic Brewfile and multi-manager setup list")
    func deterministicBrewfileFormatting() {
        let report = PackageInspectionReport(
            scannedAt: "2026-06-01T12:00:00Z",
            managers: [],
            packages: [
                DeveloperPackageItem(
                    id: "homebrew:ripgrep",
                    name: "ripgrep",
                    manager: .homebrew,
                    version: "14.1.0",
                    installReason: "explicit",
                    uninstallCommand: "brew uninstall ripgrep",
                    tap: "homebrew/core"
                ),
                DeveloperPackageItem(
                    id: "homebrew:bun",
                    name: "bun",
                    manager: .homebrew,
                    version: "1.2.0",
                    installReason: "explicit",
                    uninstallCommand: "brew uninstall bun",
                    tap: "oven-sh/bun"
                ),
                DeveloperPackageItem(
                    id: "homebrew:pcre2",
                    name: "pcre2",
                    manager: .homebrew,
                    version: "10.43",
                    installReason: "dependency",
                    uninstallCommand: "brew uninstall pcre2",
                    tap: "homebrew/core"
                ),
                DeveloperPackageItem(
                    id: "homebrew-cask:ghostty",
                    name: "ghostty",
                    manager: .homebrew,
                    version: "1.1.0",
                    installReason: "cask",
                    uninstallCommand: "brew uninstall --cask ghostty",
                    tap: "homebrew/cask"
                ),
                DeveloperPackageItem(
                    id: "npm:typescript",
                    name: "typescript",
                    manager: .npm,
                    version: "5.8.2",
                    installReason: "global",
                    uninstallCommand: "npm uninstall -g typescript"
                ),
                DeveloperPackageItem(
                    id: "pip:ruff",
                    name: "ruff",
                    manager: .pip,
                    version: "0.9.1",
                    installReason: "installed",
                    uninstallCommand: "pip3 uninstall -y ruff"
                ),
                DeveloperPackageItem(
                    id: "pipx:httpie",
                    name: "httpie",
                    manager: .pipx,
                    version: "3.2.4",
                    installReason: "isolated-cli",
                    uninstallCommand: "pipx uninstall httpie"
                ),
                DeveloperPackageItem(
                    id: "cargo:bat",
                    name: "bat",
                    manager: .cargo,
                    version: "0.24.0",
                    installReason: "binary-crate",
                    uninstallCommand: "cargo uninstall bat"
                ),
                DeveloperPackageItem(
                    id: "rubygems:bundler",
                    name: "bundler",
                    manager: .rubygems,
                    version: "2.5.11",
                    installReason: "default",
                    uninstallCommand: "gem uninstall bundler"
                ),
                DeveloperPackageItem(
                    id: "rubygems:cocoapods",
                    name: "cocoapods",
                    manager: .rubygems,
                    version: "1.16.2",
                    installReason: "installed",
                    uninstallCommand: "gem uninstall cocoapods"
                ),
                DeveloperPackageItem(
                    id: "go:golangci-lint",
                    name: "golangci-lint",
                    manager: .go,
                    version: "v1.62.2",
                    installReason: "go-install",
                    uninstallCommand: "rm -i /Users/dev/go/bin/golangci-lint",
                    description: "github.com/golangci/golangci-lint"
                ),
            ]
        )

        let output = DeveloperPackageInspectorService.formatSetupList(from: report)
        #expect(output.contains("tap \"oven-sh/bun\""))
        #expect(!output.contains("tap \"homebrew/core\""))
        #expect(!output.contains("tap \"homebrew/cask\""))
        #expect(output.contains("brew \"oven-sh/bun/bun\""))
        #expect(output.contains("brew \"ripgrep\""))
        #expect(!output.contains("brew \"pcre2\""))
        #expect(output.contains("cask \"ghostty\""))
        #expect(output.contains("# npm install -g typescript"))
        #expect(output.contains("# pip3 install ruff"))
        #expect(output.contains("# pipx install httpie"))
        #expect(output.contains("# cargo install bat"))
        #expect(output.contains("# gem install cocoapods"))
        #expect(!output.contains("# gem install bundler"))
        #expect(output.contains("# go install github.com/golangci/golangci-lint@v1.62.2"))
    }

    @MainActor
    @Test("PluginBridgeHandler packages.exportList enforces permission gating, saves Brewfile via NSSavePanel, and preserves allowedSaveExtensions")
    func bridgePackagesExportListPermissionAndSavePanel() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-pkg-export")
        defer { try? FileManager.default.removeItem(at: root) }

        let host = MockHostContext()
        host.activeDir = root

        // Ensure allowedSaveExtensions was not weakened for generic workspace.saveFile.
        #expect(!PluginBridgeHandler.allowedSaveExtensions.contains(""))
        if case .success = PluginBridgeHandler.validateSafeFileName("Brewfile") {
            Issue.record("Expected generic validateSafeFileName to continue rejecting extensionless Brewfile")
        }

        // Unprivileged plugin is denied packages.exportList.
        let deniedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.example.no-pkg-export",
                name: "No Export",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.themeRead]
            ),
            rootURL: root,
            source: .installed,
            isEnabled: true
        )
        let deniedHandler = PluginBridgeHandler(
            plugin: deniedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-denied", isDirectory: true)
        )
        let deniedRes = await deniedHandler.handleRequest(method: "packages.exportList", params: [:])
        switch deniedRes {
        case .success:
            Issue.record("Expected packages.exportList to be denied without system.packages.read")
        case .failure(let error):
            #expect(error.code == "permission_denied")
        }

        // Privileged plugin can format and save Brewfile through NSSavePanel.
        let privilegedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.gotoo.packages",
                name: "Packages",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.systemPackagesRead]
            ),
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: privilegedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-priv", isDirectory: true)
        )
        handler.packagesInspectorForTesting = { _ in
            PackageInspectionReport(
                scannedAt: "2026-06-01T12:00:00Z",
                managers: [
                    PackageManagerSummary(manager: .homebrew, available: true, packageCount: 2, totalSizeBytes: 2048)
                ],
                packages: [
                    DeveloperPackageItem(
                        id: "homebrew:jq",
                        name: "jq",
                        manager: .homebrew,
                        version: "1.7.1",
                        installReason: "explicit",
                        uninstallCommand: "brew uninstall jq",
                        tap: "homebrew/core"
                    ),
                    DeveloperPackageItem(
                        id: "homebrew-cask:ghostty",
                        name: "ghostty",
                        manager: .homebrew,
                        version: "1.1.0",
                        installReason: "cask",
                        uninstallCommand: "brew uninstall --cask ghostty",
                        tap: "homebrew/cask"
                    ),
                ]
            )
        }

        // Action "format" returns Brewfile content without opening NSSavePanel.
        let formatPayload = try await handler.handleRequest(
            method: "packages.exportList",
            params: ["action": "format"]
        ).get()
        let formattedContent = try #require(formatPayload["content"] as? String)
        #expect(formattedContent.contains("brew \"jq\""))
        #expect(formattedContent.contains("cask \"ghostty\""))
        #expect(formatPayload["defaultFileName"] as? String == "Brewfile")

        // Cancellation returns saved=false, cancelled=true.
        handler.packagesExportSavePanelForTesting = { panel in
            #expect(panel.nameFieldStringValue == "Brewfile")
            return nil
        }
        let cancelledPayload = try await handler.handleRequest(method: "packages.exportList", params: [:]).get()
        #expect(cancelledPayload["saved"] as? Bool == false)
        #expect(cancelledPayload["cancelled"] as? Bool == true)

        // Confirmed save writes valid Brewfile to user-selected URL.
        let outputURL = root.appendingPathComponent("Brewfile")
        handler.packagesExportSavePanelForTesting = { panel in
            #expect(panel.nameFieldStringValue == "Brewfile")
            return outputURL
        }
        let savedPayload = try await handler.handleRequest(method: "packages.exportList", params: [:]).get()
        #expect(savedPayload["saved"] as? Bool == true)
        #expect(savedPayload["cancelled"] as? Bool == false)
        #expect(savedPayload["fileName"] as? String == "Brewfile")
        let written = try String(contentsOf: outputURL, encoding: .utf8)
        #expect(written.contains("brew \"jq\""))
        #expect(written.contains("cask \"ghostty\""))

        // Blocked system directory is rejected even if returned by panel.
        handler.packagesExportSavePanelForTesting = { _ in
            URL(fileURLWithPath: "/System/Brewfile")
        }
        let blockedRes = await handler.handleRequest(method: "packages.exportList", params: [:])
        switch blockedRes {
        case .success:
            Issue.record("Expected /System/Brewfile to be rejected")
        case .failure(let error):
            #expect(error.code == "unsafe_path")
        }
    }

    @Test("AIAgentWorkspaceInspectorService discovers OpenCode and Antigravity workspace and global configs")
    func openCodeAndAntigravityDiscovery() throws {
        let root = try Self.makeTempDir(prefix: "gotoo-agents-opencode-ag")
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("App", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let openCodeJSON = """
            {
              "mcp": {
                "filesystem": {
                  "type": "local",
                  "command": ["npx", "-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
                  "environment": { "OC_TOKEN": "hidden-opencode-secret" }
                }
              }
            }
            """
        try Data(openCodeJSON.utf8).write(to: project.appendingPathComponent("opencode.json"))

        let agDir = project.appendingPathComponent(".antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: agDir, withIntermediateDirectories: true)
        try Data("# Antigravity Rules".utf8).write(to: agDir.appendingPathComponent("rules.md"))

        let agGlobalDir = fakeHome.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: agGlobalDir, withIntermediateDirectories: true)
        let agMCP = """
            {
              "mcpServers": {
                "ag-docs": {
                  "command": "uvx",
                  "args": ["mcp-docs"],
                  "env": { "AG_KEY": "hidden-ag-secret" }
                }
              }
            }
            """
        try Data(agMCP.utf8).write(to: agGlobalDir.appendingPathComponent("mcp_config.json"))

        let report = AIAgentWorkspaceInspectorService.inspectWorkspace(
            workspaceDirectory: project,
            homeDirectory: fakeHome,
            includeGlobalMCP: true
        )

        let discoveredAgents = Set(report.configs.map(\.agent))
        #expect(discoveredAgents.contains(.openCode))
        #expect(discoveredAgents.contains(.antigravity))

        let ocServer = try #require(report.mcpServers.first(where: { $0.name == "filesystem" }))
        #expect(ocServer.clientId == "opencode")
        #expect(ocServer.command == "npx")
        #expect(ocServer.args == ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"])
        #expect(ocServer.envKeys == ["OC_TOKEN"])

        let agServer = try #require(report.mcpServers.first(where: { $0.name == "ag-docs" }))
        #expect(agServer.clientId == "antigravity")
        #expect(agServer.scope == "global")
        #expect(agServer.envKeys == ["AG_KEY"])

        #expect(SystemIntegrationService.MCPClientKind.allCases.contains(.openCode))
        #expect(SystemIntegrationService.MCPClientKind.allCases.contains(.antigravity))
    }

    @Test("AIAgentWorkspaceInspectorService parses local usage logs across 5 agents, rejects symlink escapes, and caches unchanged files")
    func localUsageAnalyticsParsingRangesAndCache() throws {
        AIAgentWorkspaceInspectorService.clearUsageCache()
        defer { AIAgentWorkspaceInspectorService.clearUsageCache() }

        let root = try Self.makeTempDir(prefix: "gotoo-usage-analytics")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let referenceDate = try #require(formatter.date(from: "2026-06-15T14:00:00Z"))
        let todayISO = "2026-06-15T10:30:00Z"
        let threeDaysAgoISO = "2026-06-12T09:00:00Z"
        let twentyDaysAgoISO = "2026-05-26T16:00:00Z"

        // 1. Claude Code JSONL (today + malformed line)
        let claudeDir = fakeHome.appendingPathComponent(".claude/projects/-Users-dev-Gotoo", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let claudeJSONL = """
            {"timestamp":"\(todayISO)","cwd":"/Users/dev/Gotoo","message":{"model":"claude-sonnet-4-20250514","usage":{"input_tokens":1000,"output_tokens":500,"cache_read_input_tokens":200,"cache_creation_input_tokens":100}}}
            not-valid-json-should-be-skipped
            """
        try Data(claudeJSONL.utf8).write(to: claudeDir.appendingPathComponent("session.jsonl"))

        // 2. Codex JSONL (3 days ago -> in Week and Month, not Today)
        let codexDir = fakeHome.appendingPathComponent(".codex/sessions/2026/06/12", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexJSONL = """
            {"timestamp":"\(threeDaysAgoISO)","cwd":"/Users/dev/API","model":"gpt-5-codex","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":2000,"output_tokens":800,"cached_input_tokens":400}}}}
            """
        try Data(codexJSONL.utf8).write(to: codexDir.appendingPathComponent("rollout.jsonl"))

        // 3. Gemini CLI JSON (20 days ago -> in Month only)
        let geminiDir = fakeHome.appendingPathComponent(".gemini/tmp/proj-a/chats", isDirectory: true)
        try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: true)
        let geminiJSON = """
            {
              "messages": [
                {
                  "timestamp": "\(twentyDaysAgoISO)",
                  "model": "gemini-2.5-pro",
                  "tokens": { "input": 3000, "output": 1000, "cached": 500 }
                }
              ]
            }
            """
        try Data(geminiJSON.utf8).write(to: geminiDir.appendingPathComponent("session-1.json"))

        // 4. Copilot CLI JSONL (today)
        let copilotDir = fakeHome.appendingPathComponent(".copilot/session-state", isDirectory: true)
        try FileManager.default.createDirectory(at: copilotDir, withIntermediateDirectories: true)
        let copilotJSONL = """
            {"timestamp":"\(todayISO)","cwd":"/Users/dev/Gotoo","model":"gpt-4o","usage":{"prompt_tokens":400,"completion_tokens":100}}
            """
        try Data(copilotJSONL.utf8).write(to: copilotDir.appendingPathComponent("events.jsonl"))

        // 5. OpenCode JSON (today)
        let openCodeDir = fakeHome.appendingPathComponent(".local/share/opencode/storage/message", isDirectory: true)
        try FileManager.default.createDirectory(at: openCodeDir, withIntermediateDirectories: true)
        let openCodeJSON = """
            {
              "created": "\(todayISO)",
              "project": "Gotoo",
              "modelID": "claude-haiku-3-5",
              "tokens": { "input": 600, "output": 200, "cache": { "read": 50, "write": 25 } }
            }
            """
        try Data(openCodeJSON.utf8).write(to: openCodeDir.appendingPathComponent("msg-1.json"))

        // 6. Symlink escape outside home directory (must be ignored)
        let outsideFile = outsideDir.appendingPathComponent("escaped.jsonl")
        let escapedJSONL = """
            {"timestamp":"\(todayISO)","cwd":"/Outside","message":{"model":"claude-opus-4","usage":{"input_tokens":999999,"output_tokens":999999}}}
            """
        try Data(escapedJSONL.utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: claudeDir.appendingPathComponent("escape.jsonl"),
            withDestinationURL: outsideFile
        )

        let firstReport = AIAgentWorkspaceInspectorService.inspectLocalUsage(
            homeDirectory: fakeHome,
            referenceDate: referenceDate,
            calendar: utcCalendar
        )
        #expect(firstReport.filesScanned == 5)
        #expect(firstReport.cacheHits == 0)

        // Today: Claude (1000+500+200+100=1800) + Copilot (400+100=500) + OpenCode (600+200+50+25=875) = 3175
        #expect(firstReport.today.totals.totalTokens == 3175)
        #expect(firstReport.today.totals.estimatedCostUSD > 0)
        #expect(firstReport.today.byAgent.count == 3)

        // Week: Today (3175) + Codex (2000+800+400=3200) = 6375
        #expect(firstReport.week.totals.totalTokens == 6375)
        #expect(firstReport.week.byAgent.count == 4)

        // Month: Week (6375) + Gemini (3000+1000+500=4500) = 10875
        #expect(firstReport.month.totals.totalTokens == 10875)
        #expect(firstReport.month.byAgent.count == 5)
        #expect(firstReport.month.byDay.count == 3)
        #expect(firstReport.month.byModel.contains(where: { $0.key == "gemini-2.5-pro" }))

        // Second scan hits cache for all 5 unchanged files
        let secondReport = AIAgentWorkspaceInspectorService.inspectLocalUsage(
            homeDirectory: fakeHome,
            referenceDate: referenceDate,
            calendar: utcCalendar
        )
        #expect(secondReport.filesScanned == 5)
        #expect(secondReport.cacheHits == 5)
        #expect(secondReport.month.totals == firstReport.month.totals)
    }

    @Test("AIAgentWorkspaceInspectorService skips files older than monthCutoff before reading or caching")
    func localUsageAnalyticsSkipsStaleFilesBeforeReading() throws {
        AIAgentWorkspaceInspectorService.clearUsageCache()
        defer { AIAgentWorkspaceInspectorService.clearUsageCache() }

        let root = try Self.makeTempDir(prefix: "gotoo-usage-stale-filter")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let claudeDir = fakeHome.appendingPathComponent(".claude/projects/-Users-dev-Gotoo", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let referenceDate = try #require(formatter.date(from: "2026-06-15T14:00:00Z"))
        let staleModDate = try #require(formatter.date(from: "2026-05-01T12:00:00Z"))
        let recentModDate = try #require(formatter.date(from: "2026-06-15T10:30:00Z"))
        let todayISO = "2026-06-15T10:30:00Z"

        // Stale file: modDate is older than monthCutoff (2026-05-17). Even though its JSONL payload
        // contains a recent timestamp, it must be skipped before reading, counting, or caching.
        let staleFile = claudeDir.appendingPathComponent("stale.jsonl")
        let staleJSONL = #"{"timestamp":"\#(todayISO)","cwd":"/Users/dev/Gotoo","usage":{"input_tokens":9999,"output_tokens":1}}"#
        try Data(staleJSONL.utf8).write(to: staleFile)
        try FileManager.default.setAttributes([.modificationDate: staleModDate], ofItemAtPath: staleFile.path)

        let recentFile = claudeDir.appendingPathComponent("recent.jsonl")
        let recentJSONL = #"{"timestamp":"\#(todayISO)","cwd":"/Users/dev/Gotoo","usage":{"input_tokens":150,"output_tokens":50}}"#
        try Data(recentJSONL.utf8).write(to: recentFile)
        try FileManager.default.setAttributes([.modificationDate: recentModDate], ofItemAtPath: recentFile.path)

        let firstReport = AIAgentWorkspaceInspectorService.inspectLocalUsage(
            homeDirectory: fakeHome,
            referenceDate: referenceDate,
            calendar: utcCalendar
        )
        #expect(firstReport.filesScanned == 1)
        #expect(firstReport.cacheHits == 0)
        #expect(firstReport.month.totals.totalTokens == 200)

        let secondReport = AIAgentWorkspaceInspectorService.inspectLocalUsage(
            homeDirectory: fakeHome,
            referenceDate: referenceDate,
            calendar: utcCalendar
        )
        #expect(secondReport.filesScanned == 1)
        #expect(secondReport.cacheHits == 1)
        #expect(secondReport.month.totals.totalTokens == 200)
    }

    @Test("Allowlisted CLI detection and TerminalService.safeAgentLaunchCommand quoting work safely")
    func allowlistedCLIDetectionAndSafeQuoting() throws {
        let root = try Self.makeTempDir(prefix: "gotoo-cli-detect")
        defer { try? FileManager.default.removeItem(at: root) }

        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let fakeClaude = binDir.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho claude\n".utf8).write(to: fakeClaude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        let options = AIAgentWorkspaceInspectorService.detectLaunchableAgents(
            homeDirectory: root,
            cliSearchDirectories: [binDir]
        )
        let claudeOpt = try #require(options.first(where: { $0.agent == .claudeCode }))
        #expect(claudeOpt.installed == true)
        #expect(claudeOpt.executablePath != nil)

        let codexOpt = try #require(options.first(where: { $0.agent == .codex }))
        #expect(codexOpt.installed == false)
        #expect(codexOpt.executablePath == nil)
        #expect(codexOpt.installCommand.contains("@openai/codex"))

        // Quoting spaces and single quotes safely
        let zshCmd = try #require(
            TerminalService.safeAgentLaunchCommand(
                binaryPath: "/opt/homebrew/bin/claude",
                workingDirectory: "/tmp/My Project's Folder",
                shellPath: "/bin/zsh"
            )
        )
        #expect(zshCmd.contains("cd --"))
        #expect(zshCmd.contains("'/opt/homebrew/bin/claude'"))
        #expect(zshCmd.hasSuffix("\r"))

        let fishCmd = try #require(
            TerminalService.safeAgentLaunchCommand(
                binaryPath: "/opt/homebrew/bin/codex",
                workingDirectory: "/tmp/work",
                shellPath: "/opt/homebrew/bin/fish"
            )
        )
        #expect(fishCmd.contains("; and "))

        // Control characters must be rejected
        #expect(
            TerminalService.safeAgentLaunchCommand(
                binaryPath: "/opt/homebrew/bin/claude\nrm -rf /",
                workingDirectory: "/tmp/work",
                shellPath: "/bin/zsh"
            ) == nil
        )
    }

    @Test("Cross-agent MCP sharing merges JSON and Codex TOML atomically, preserves secret env inside Swift, detects conflicts, and undoes byte-for-byte")
    func crossAgentMCPSharingAndReversibleUndo() throws {
        AIAgentWorkspaceInspectorService.clearMCPShareSnapshots()
        defer { AIAgentWorkspaceInspectorService.clearMCPShareSnapshots() }

        let root = try Self.makeTempDir(prefix: "gotoo-mcp-share")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        let project = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let sourceMCP = project.appendingPathComponent(".mcp.json")
        let sourceJSON = """
            {
              "mcpServers": {
                "gotoo": {
                  "command": "/usr/local/bin/gotoo-mcp",
                  "args": ["--stdio"],
                  "env": {
                    "SECRET_TOKEN": "top-secret-42"
                  }
                }
              }
            }
            """
        try Data(sourceJSON.utf8).write(to: sourceMCP)

        // Pre-existing Cursor config to verify byte-for-byte Undo
        let cursorDir = fakeHome.appendingPathComponent(".cursor", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        let cursorConfig = cursorDir.appendingPathComponent("mcp.json")
        let originalCursorBytes = Data("{\n  \"mcpServers\": {\n    \"existing\": {\"command\": \"echo\"}\n  }\n}\n".utf8)
        try originalCursorBytes.write(to: cursorConfig)

        // 1. Share to Cursor (JSON mcpServers)
        let cursorShare = try AIAgentWorkspaceInspectorService.shareMCPServer(
            serverName: "gotoo",
            sourceConfigPath: sourceMCP.path,
            targetClient: .cursor,
            overwrite: false,
            homeDirectory: fakeHome,
            workspaceDirectory: project
        ).get()
        #expect(cursorShare.createdFile == false)
        #expect(cursorShare.overwritten == false)

        // Secret env value was copied strictly inside Swift into Cursor config
        let cursorAfterText = try String(contentsOf: cursorConfig, encoding: .utf8)
        #expect(cursorAfterText.contains("top-secret-42"))
        #expect(cursorAfterText.contains("existing"))

        // Bridge payload never leaks secret value
        let sharePayloadJSON = try JSONSerialization.data(withJSONObject: cursorShare.toBridgePayload())
        let sharePayloadStr = String(decoding: sharePayloadJSON, as: UTF8.self)
        #expect(sharePayloadStr.contains("top-secret-42") == false)

        // Duplicate share without overwrite returns conflict
        let conflictResult = AIAgentWorkspaceInspectorService.shareMCPServer(
            serverName: "gotoo",
            sourceConfigPath: sourceMCP.path,
            targetClient: .cursor,
            overwrite: false,
            homeDirectory: fakeHome,
            workspaceDirectory: project
        )
        switch conflictResult {
        case .success:
            Issue.record("Expected conflict when sharing existing MCP server without overwrite")
        case .failure(let error):
            #expect(error.code == "conflict")
        }

        // Undo restores exact pre-write bytes
        let cursorUndo = try AIAgentWorkspaceInspectorService.undoMCPShare(shareId: cursorShare.shareId).get()
        #expect(cursorUndo.undone == true)
        #expect(cursorUndo.removedCreatedFile == false)
        let restoredCursorBytes = try Data(contentsOf: cursorConfig)
        #expect(restoredCursorBytes == originalCursorBytes)

        // 2. Share to Codex (TOML, newly created file) -> verify TOML & Undo removes file
        let codexShare = try AIAgentWorkspaceInspectorService.shareMCPServer(
            serverName: "gotoo",
            sourceConfigPath: sourceMCP.path,
            targetClient: .codex,
            overwrite: false,
            homeDirectory: fakeHome,
            workspaceDirectory: project
        ).get()
        #expect(codexShare.createdFile == true)
        let codexConfig = fakeHome.appendingPathComponent(".codex/config.toml")
        let codexText = try String(contentsOf: codexConfig, encoding: .utf8)
        #expect(codexText.contains("[mcp_servers.gotoo]"))
        #expect(codexText.contains("[mcp_servers.gotoo.env]"))
        #expect(codexText.contains("top-secret-42"))

        let codexUndo = try AIAgentWorkspaceInspectorService.undoMCPShare(shareId: codexShare.shareId).get()
        #expect(codexUndo.undone == true)
        #expect(codexUndo.removedCreatedFile == true)
        #expect(FileManager.default.fileExists(atPath: codexConfig.path) == false)

        // 3. Share to OpenCode (JSON "mcp" container with command array + environment)
        let openCodeShare = try AIAgentWorkspaceInspectorService.shareMCPServer(
            serverName: "gotoo",
            sourceConfigPath: sourceMCP.path,
            targetClient: .openCode,
            overwrite: false,
            homeDirectory: fakeHome,
            workspaceDirectory: project
        ).get()
        let openCodeConfig = fakeHome.appendingPathComponent(".config/opencode/opencode.json")
        let openCodeData = try Data(contentsOf: openCodeConfig)
        let openCodeObj = try #require(try JSONSerialization.jsonObject(with: openCodeData) as? [String: Any])
        let mcpMap = try #require(openCodeObj["mcp"] as? [String: Any])
        let gotooEntry = try #require(mcpMap["gotoo"] as? [String: Any])
        #expect(gotooEntry["command"] as? [String] == ["/usr/local/bin/gotoo-mcp", "--stdio"])
        let envMap = try #require(gotooEntry["environment"] as? [String: String])
        #expect(envMap["SECRET_TOKEN"] == "top-secret-42")
        _ = try AIAgentWorkspaceInspectorService.undoMCPShare(shareId: openCodeShare.shareId).get()
    }

    @MainActor
    @Test("PluginBridgeHandler gates agents.usage, agents.launch, agents.shareMCP, and agents.undoMCPShare")
    func bridgeAgentsUsageLaunchAndShareRPCs() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-agents-ext")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let host = MockHostContext()
        host.activeDir = projectDir

        // Denied plugin without agents.* permissions
        let deniedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.example.denied-agents",
                name: "Denied",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.themeRead]
            ),
            rootURL: root,
            source: .installed,
            isEnabled: true
        )
        let deniedHandler = PluginBridgeHandler(
            plugin: deniedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-denied", isDirectory: true)
        )
        for method in ["agents.usage", "agents.launch", "agents.shareMCP", "agents.undoMCPShare"] {
            let res = await deniedHandler.handleRequest(method: method, params: [:])
            switch res {
            case .success:
                Issue.record("Expected \(method) to be denied")
            case .failure(let error):
                #expect(error.code == "permission_denied")
            }
        }

        // Authorized plugin with mocked hooks
        let authorizedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.gotoo.test-agents-ext",
                name: "Agents Ext",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.agentsConfigRead, .agentsConfigWrite, .agentsLaunch]
            ),
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: authorizedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-auth", isDirectory: true)
        )
        handler.agentUsageInspectorForTesting = {
            AgentUsageReport(
                scannedAt: "2026-06-15T14:00:00Z",
                today: AgentUsageRangeReport(
                    totals: AgentUsageTotals(inputTokens: 1000, outputTokens: 250, estimatedCostUSD: 0.01, entryCount: 1)
                ),
                filesScanned: 1,
                cacheHits: 0
            )
        }
        handler.agentLaunchOptionResolverForTesting = { agent in
            AgentLaunchOption(
                agent: agent,
                displayName: agent.displayName,
                binaryName: "claude",
                installed: true,
                executablePath: "/opt/homebrew/bin/claude",
                installCommand: "npm install -g @anthropic-ai/claude-code"
            )
        }
        handler.agentTerminalLauncherForTesting = { _, _, _ in
            .success("Started Claude Code")
        }
        handler.mcpServerSharerForTesting = { serverName, _, targetClient, overwrite in
            .success(
                MCPShareResult(
                    shareId: "share-123",
                    serverName: serverName,
                    targetClientId: targetClient.rawValue,
                    targetClientDisplayName: targetClient.displayName,
                    targetConfigPath: "/tmp/cursor-mcp.json",
                    createdFile: false,
                    overwritten: overwrite
                )
            )
        }
        handler.mcpShareUndoerForTesting = { shareId in
            .success(
                MCPShareUndoResult(
                    undone: true,
                    shareId: shareId,
                    targetConfigPath: "/tmp/cursor-mcp.json",
                    removedCreatedFile: false
                )
            )
        }

        let usagePayload = try await handler.handleRequest(method: "agents.usage", params: [:]).get()
        #expect(usagePayload["filesScanned"] as? Int == 1)

        let launchPayload = try await handler.handleRequest(
            method: "agents.launch",
            params: ["agent": "claude_code"]
        ).get()
        #expect(launchPayload["launched"] as? Bool == true)

        let sharePayload = try await handler.handleRequest(
            method: "agents.shareMCP",
            params: [
                "serverName": "gotoo",
                "sourceConfigPath": projectDir.appendingPathComponent(".mcp.json").path,
                "targetClientId": "cursor",
            ]
        ).get()
        #expect(sharePayload["shareId"] as? String == "share-123")

        let undoPayload = try await handler.handleRequest(
            method: "agents.undoMCPShare",
            params: ["shareId": "share-123"]
        ).get()
        #expect(undoPayload["undone"] as? Bool == true)
    }

    @Test("AIAgentWorkspaceInspectorService reads, atomically writes, and undoes workspace configs with path and directory guardrails")
    func workspaceConfigReadWriteUndoAndGuardrails() throws {
        AIAgentWorkspaceInspectorService.clearConfigWriteSnapshots()
        let root = try Self.makeTempDir(prefix: "gotoo-config-drawer")
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("Project", isDirectory: true)
        let outsideFile = root.appendingPathComponent("outside.md", isDirectory: false)
        let commandsDir = project.appendingPathComponent(".claude/commands", isDirectory: true)
        try FileManager.default.createDirectory(at: commandsDir, withIntermediateDirectories: true)
        try Data("# Outside Secret".utf8).write(to: outsideFile)

        let claudeFile = project.appendingPathComponent("CLAUDE.md", isDirectory: false)
        let originalText = "# Project Rules\nUse Swift 6.\n"
        try Data(originalText.utf8).write(to: claudeFile)

        // Symlink inside workspace pointing outside workspace must be rejected
        let symlinkEscape = project.appendingPathComponent("AGENTS.md", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideFile)

        // 1. Read discovered text config
        let readResult = try AIAgentWorkspaceInspectorService.readWorkspaceConfig(
            relativePath: "CLAUDE.md",
            in: project
        ).get()
        #expect(readResult.relativePath == "CLAUDE.md")
        #expect(readResult.content == originalText)
        #expect(readResult.sizeBytes == Data(originalText.utf8).count)

        // 2. Write atomically and verify disk content
        let updatedText = "# Project Rules\nUse Swift 6 and strict concurrency.\n"
        let writeResult = try AIAgentWorkspaceInspectorService.writeWorkspaceConfig(
            relativePath: "CLAUDE.md",
            content: updatedText,
            in: project
        ).get()
        #expect(writeResult.canUndo == true)
        #expect(!writeResult.writeId.isEmpty)
        #expect(try String(contentsOf: claudeFile, encoding: .utf8) == updatedText)

        // 3. Undo restores exact pre-write bytes
        let undoResult = try AIAgentWorkspaceInspectorService.undoWorkspaceConfigWrite(
            writeId: writeResult.writeId,
            in: project
        ).get()
        #expect(undoResult.undone == true)
        #expect(undoResult.content == originalText)
        #expect(try String(contentsOf: claudeFile, encoding: .utf8) == originalText)

        // 4. Reject directory config entry
        let dirRead = AIAgentWorkspaceInspectorService.readWorkspaceConfig(
            relativePath: ".claude/commands",
            in: project
        )
        switch dirRead {
        case .success:
            Issue.record("Expected directory config read to fail")
        case .failure(let error):
            #expect(error.code == "invalid_params")
        }

        // 5. Reject out-of-workspace path and symlink escape
        for badPath in ["../outside.md", "AGENTS.md", "unrecognized.txt"] {
            let badRead = AIAgentWorkspaceInspectorService.readWorkspaceConfig(relativePath: badPath, in: project)
            switch badRead {
            case .success:
                Issue.record("Expected unsafe config read \(badPath) to fail")
            case .failure(let error):
                #expect(error.code == "unsafe_path")
            }

            let badWrite = AIAgentWorkspaceInspectorService.writeWorkspaceConfig(
                relativePath: badPath,
                content: "hack",
                in: project
            )
            switch badWrite {
            case .success:
                Issue.record("Expected unsafe config write \(badPath) to fail")
            case .failure(let error):
                #expect(error.code == "unsafe_path")
            }
        }

        // 6. Reject oversized write above maxConfigFileBytes
        let oversized = String(repeating: "a", count: AIAgentWorkspaceInspectorService.maxConfigFileBytes + 16)
        let oversizedWrite = AIAgentWorkspaceInspectorService.writeWorkspaceConfig(
            relativePath: "CLAUDE.md",
            content: oversized,
            in: project
        )
        switch oversizedWrite {
        case .success:
            Issue.record("Expected oversized config write to fail")
        case .failure(let error):
            #expect(error.code == "invalid_params")
        }
    }

    @Test("AIAgentWorkspaceInspectorService parses batched ps and lsof cwd metadata and validates localhost browser URLs")
    func batchedLocalhostEnrichmentAndBrowserURLValidation() throws {
        #expect(AIAgentWorkspaceInspectorService.parsePsElapsedTimeSeconds("05:12") == 312)
        #expect(AIAgentWorkspaceInspectorService.parsePsElapsedTimeSeconds("01:05:12") == 3912)
        #expect(AIAgentWorkspaceInspectorService.parsePsElapsedTimeSeconds("2-03:04:05") == 183_845)
        #expect(AIAgentWorkspaceInspectorService.parsePsElapsedTimeSeconds("invalid") == nil)

        let baseItems = [
            LocalhostServerItem(
                pid: 1234,
                processName: "node",
                port: 3000,
                host: "127.0.0.1",
                url: "http://localhost:3000",
                canStop: true
            ),
            LocalhostServerItem(
                pid: 5678,
                processName: "python3",
                port: 8000,
                host: "*",
                url: "http://localhost:8000",
                canStop: true
            ),
        ]

        let psOutput = """
              1234    05:12 /opt/homebrew/bin/node /tmp/web-app/node_modules/.bin/vite --port 3000
              5678 1-02:30:00 /usr/bin/python3 -m http.server 8000
            """
        let lsofCwdOutput = """
            p1234
            n/tmp/web-app
            p5678
            n/tmp/api-docs
            """

        let enriched = AIAgentWorkspaceInspectorService.enrichLocalhostServers(
            baseItems,
            psOutput: psOutput,
            lsofCwdOutput: lsofCwdOutput
        )
        let nodeSrv = try #require(enriched.first(where: { $0.pid == 1234 }))
        #expect(nodeSrv.projectName == "web-app")
        #expect(nodeSrv.workingDirectory?.hasSuffix("/web-app") == true)
        #expect(nodeSrv.uptimeSeconds == 312)
        #expect(nodeSrv.commandSummary == "node /tmp/web-app/node_modules/.bin/vite --port 3000")

        let pySrv = try #require(enriched.first(where: { $0.pid == 5678 }))
        #expect(pySrv.projectName == "api-docs")
        #expect(pySrv.uptimeSeconds == 95_400)
        #expect(pySrv.commandSummary == "python3 -m http.server 8000")

        // Valid active loopback URLs
        let validLocalhost = try AIAgentWorkspaceInspectorService.validatedLocalhostBrowserURL(
            from: "http://localhost:3000",
            activeServers: enriched
        ).get()
        #expect(validLocalhost.absoluteString == "http://localhost:3000")

        let validIPv4 = try AIAgentWorkspaceInspectorService.validatedLocalhostBrowserURL(
            from: "http://127.0.0.1:8000",
            activeServers: enriched
        ).get()
        #expect(validIPv4.absoluteString == "http://127.0.0.1:8000")

        // Inactive port rejected as not_found
        let inactivePort = AIAgentWorkspaceInspectorService.validatedLocalhostBrowserURL(
            from: "http://localhost:9999",
            activeServers: enriched
        )
        switch inactivePort {
        case .success:
            Issue.record("Expected inactive port to fail")
        case .failure(let error):
            #expect(error.code == "not_found")
        }

        // Non-loopback or non-http URLs rejected as invalid_params
        for badURL in ["https://localhost:3000", "http://example.com:3000", "file:///etc/passwd", "http://user:pass@localhost:3000"] {
            let res = AIAgentWorkspaceInspectorService.validatedLocalhostBrowserURL(from: badURL, activeServers: enriched)
            switch res {
            case .success:
                Issue.record("Expected \(badURL) to be rejected")
            case .failure(let error):
                #expect(error.code == "invalid_params")
            }
        }
    }

    @Test("AIAgentWorkspaceInspectorService resolves stdio MCP executables without false warnings on HTTP servers")
    func mcpExecutableResolution() throws {
        let root = try Self.makeTempDir(prefix: "gotoo-mcp-exec")
        defer { try? FileManager.default.removeItem(at: root) }

        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let project = root.appendingPathComponent("Project", isDirectory: true)
        let fakeHome = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let fakeBinary = binDir.appendingPathComponent("fake-mcp-cli", isDirectory: false)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let absOK = AIAgentWorkspaceInspectorService.resolveMCPExecutable(
            transport: "stdio",
            command: fakeBinary.path,
            homeDirectory: fakeHome,
            cliSearchDirectories: [binDir]
        )
        #expect(absOK.status == .ok)
        #expect(absOK.resolvedPath != nil)

        let bareOK = AIAgentWorkspaceInspectorService.resolveMCPExecutable(
            transport: "stdio",
            command: "fake-mcp-cli",
            homeDirectory: fakeHome,
            cliSearchDirectories: [binDir]
        )
        #expect(bareOK.status == .ok)
        #expect(bareOK.resolvedPath != nil)

        let missingBare = AIAgentWorkspaceInspectorService.resolveMCPExecutable(
            transport: "stdio",
            command: "nonexistent-mcp-binary-xyz",
            homeDirectory: fakeHome,
            cliSearchDirectories: [binDir]
        )
        #expect(missingBare.status == .missing)
        #expect(missingBare.resolvedPath == nil)

        let httpUnverified = AIAgentWorkspaceInspectorService.resolveMCPExecutable(
            transport: "http",
            command: nil,
            homeDirectory: fakeHome,
            cliSearchDirectories: [binDir]
        )
        #expect(httpUnverified.status == .unverified)
        #expect(httpUnverified.resolvedPath == nil)

        // End-to-end workspace inspection populates executableStatus on cards
        let mcpJSON = """
            {
              "mcpServers": {
                "valid-tool": { "command": "fake-mcp-cli", "args": ["--stdio"] },
                "broken-tool": { "command": "definitely-missing-cli", "args": [] },
                "remote-http": { "url": "https://mcp.example.com/sse" }
              }
            }
            """
        try Data(mcpJSON.utf8).write(to: project.appendingPathComponent(".mcp.json"))

        let report = AIAgentWorkspaceInspectorService.inspectWorkspace(
            workspaceDirectory: project,
            homeDirectory: fakeHome,
            includeGlobalMCP: false,
            includeUsage: false,
            cliSearchDirectories: [binDir]
        )
        let validCard = try #require(report.mcpServers.first(where: { $0.name == "valid-tool" }))
        #expect(validCard.executableStatus == .ok)
        let brokenCard = try #require(report.mcpServers.first(where: { $0.name == "broken-tool" }))
        #expect(brokenCard.executableStatus == .missing)
        let remoteCard = try #require(report.mcpServers.first(where: { $0.name == "remote-http" }))
        #expect(remoteCard.executableStatus == .unverified)
    }

    @MainActor
    @Test("PluginBridgeHandler gates localhost.openBrowser and agents.{readConfig,writeConfig,undoConfigWrite}")
    func bridgeConfigDrawerAndOpenBrowserRPCs() async throws {
        let root = try Self.makeTempDir(prefix: "gotoo-bridge-config-drawer")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let claudeFile = projectDir.appendingPathComponent("CLAUDE.md", isDirectory: false)
        try Data("Initial".utf8).write(to: claudeFile)

        let host = MockHostContext()
        host.activeDir = projectDir

        // Denied plugin without permissions
        let deniedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.example.denied-drawer",
                name: "Denied Drawer",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.themeRead]
            ),
            rootURL: root,
            source: .installed,
            isEnabled: true
        )
        let deniedHandler = PluginBridgeHandler(
            plugin: deniedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-denied", isDirectory: true)
        )
        for method in ["localhost.openBrowser", "agents.readConfig", "agents.writeConfig", "agents.undoConfigWrite"] {
            let res = await deniedHandler.handleRequest(method: method, params: [:])
            switch res {
            case .success:
                Issue.record("Expected \(method) to be denied")
            case .failure(let error):
                #expect(error.code == "permission_denied")
            }
        }

        // Authorized plugin
        let authorizedPlugin = LoadedPlugin(
            manifest: PluginManifest(
                id: "com.gotoo.test-drawer",
                name: "Drawer Test",
                version: "1.0.0",
                kind: [.widget],
                slots: [.rightPanelTab],
                widget: PluginWidgetConfig(entry: "ui/index.html"),
                permissions: [.systemLocalhostRead, .agentsConfigRead, .agentsConfigWrite]
            ),
            rootURL: root,
            source: .builtIn,
            isEnabled: true
        )
        let handler = PluginBridgeHandler(
            plugin: authorizedPlugin,
            hostContext: host,
            pluginDataDirectory: root.appendingPathComponent("data-auth", isDirectory: true)
        )
        handler.localhostListerForTesting = {
            [
                LocalhostServerItem(
                    pid: 4242,
                    processName: "vite",
                    port: 5173,
                    host: "127.0.0.1",
                    url: "http://localhost:5173",
                    canStop: true
                )
            ]
        }
        var openedURLs: [URL] = []
        handler.localhostBrowserOpenerForTesting = { url in
            openedURLs.append(url)
            return true
        }

        let openPayload = try await handler.handleRequest(
            method: "localhost.openBrowser",
            params: ["url": "http://localhost:5173"]
        ).get()
        #expect(openPayload["opened"] as? Bool == true)
        #expect(openedURLs.map(\.absoluteString) == ["http://localhost:5173"])

        let readPayload = try await handler.handleRequest(
            method: "agents.readConfig",
            params: ["relativePath": "CLAUDE.md"]
        ).get()
        #expect(readPayload["content"] as? String == "Initial")

        let writePayload = try await handler.handleRequest(
            method: "agents.writeConfig",
            params: ["relativePath": "CLAUDE.md", "content": "Updated"]
        ).get()
        let writeId = try #require(writePayload["writeId"] as? String)
        #expect(try String(contentsOf: claudeFile, encoding: .utf8) == "Updated")

        let undoPayload = try await handler.handleRequest(
            method: "agents.undoConfigWrite",
            params: ["writeId": writeId]
        ).get()
        #expect(undoPayload["undone"] as? Bool == true)
        #expect(undoPayload["content"] as? String == "Initial")
        #expect(try String(contentsOf: claudeFile, encoding: .utf8) == "Initial")
    }
}
