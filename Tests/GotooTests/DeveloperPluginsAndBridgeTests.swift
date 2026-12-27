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
}
