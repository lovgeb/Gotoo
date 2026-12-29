import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Preferences AI & MCP Controls Tests")
struct PreferencesAIMCPControlsTests {

    private func makeTempDir() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-prefs-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    @Test("SystemIntegrationService generates client-specific MCP snippets, config paths, and Applications path warning without writing third-party files")
    func clientSpecificMCPSnippetsAndPaths() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let devBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"

        #expect(SystemIntegrationService.isExecutableInApplicationsApp(executablePath: appBinary))
        #expect(!SystemIntegrationService.isExecutableInApplicationsApp(executablePath: devBinary))

        for client in SystemIntegrationService.MCPClientKind.allCases {
            let snippet = SystemIntegrationService.mcpConfigSnippetJSON(for: client, executablePath: appBinary)
            if client == .codex {
                #expect(snippet.contains("[mcp_servers.gotoo]"))
                let parsed = AIAgentWorkspaceInspectorService.parseMCPServersTOML(
                    snippet,
                    clientId: client.rawValue,
                    clientDisplayName: client.displayName,
                    scope: "global",
                    configPath: "/tmp/config.toml"
                )
                let gotoo = try #require(parsed.first(where: { $0.name == "gotoo" }))
                #expect(gotoo.command == appBinary)
                #expect(gotoo.args == ["--mcp-stdio"])
            } else {
                let data = try #require(snippet.data(using: .utf8))
                let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                let servers = try #require(obj["mcpServers"] as? [String: Any])
                let gotoo = try #require(servers["gotoo"] as? [String: Any])
                #expect(gotoo["command"] as? String == appBinary)
                #expect(gotoo["args"] as? [String] == ["--mcp-stdio"])
                if client == .cursor {
                    #expect(gotoo["type"] as? String == "stdio")
                }
            }

            let configURL = SystemIntegrationService.mcpConfigFileURL(for: client, homeDirectory: fakeHome)
            #expect(!FileManager.default.fileExists(atPath: configURL.path))

            let revealTarget = SystemIntegrationService.revealTargetURLForMCPConfig(for: client, homeDirectory: fakeHome)
            #expect(revealTarget == fakeHome.standardizedFileURL)
            // Must never create third-party config files or directories
            #expect(!FileManager.default.fileExists(atPath: configURL.path))
        }

        let helpText = SystemIntegrationService.mcpHelpSummaryText(executablePath: appBinary)
        for client in SystemIntegrationService.MCPClientKind.allCases {
            #expect(helpText.contains(client.displayName))
            #expect(helpText.contains(client.configRelativePath))
        }

        let claudeURL = SystemIntegrationService.mcpConfigFileURL(for: .claudeDesktop, homeDirectory: fakeHome)
        #expect(claudeURL.path.hasSuffix("Library/Application Support/Claude/claude_desktop_config.json"))
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        #expect(cursorURL.path.hasSuffix(".cursor/mcp.json"))
        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        #expect(windsurfURL.path.hasSuffix(".codeium/windsurf/mcp_config.json"))
        let codexURL = SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: fakeHome)
        #expect(codexURL.path.hasSuffix(".codex/config.toml"))
    }

    @Test("SystemIntegrationService read-only detection reports Not Installed, Installed, Connected, and Path Outdated with zero writes")
    func readOnlyLiveClientStatusDetectionAllFourStates() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let activeBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let staleBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default

        // 1. Fresh home -> all 7 clients Not Installed, zero files created
        let initialStatuses = SystemIntegrationService.detectAllMCPClientStatuses(
            executablePath: activeBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(initialStatuses.count == SystemIntegrationService.MCPClientKind.allCases.count)
        for status in initialStatuses {
            #expect(status.state == .notInstalled)
            #expect(!fm.fileExists(atPath: status.configURL.path))
        }
        let homeItemsAfterPassive = try fm.contentsOfDirectory(atPath: fakeHome.path)
        #expect(homeItemsAfterPassive.isEmpty)

        // 2. Installed marker without gotoo entry -> .installed (Cursor folder)
        try fm.createDirectory(at: fakeHome.appendingPathComponent(".cursor", isDirectory: true), withIntermediateDirectories: true)
        let cursorInstalled = SystemIntegrationService.detectMCPClientStatus(
            for: .cursor,
            executablePath: activeBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(cursorInstalled.state == .installed)
        #expect(!fm.fileExists(atPath: cursorInstalled.configURL.path))

        // 3. Connected JSON client (Claude Desktop) & Path Outdated JSON client (Windsurf)
        let claudeURL = SystemIntegrationService.mcpConfigFileURL(for: .claudeDesktop, homeDirectory: fakeHome)
        try fm.createDirectory(at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(
            SystemIntegrationService.mcpConfigSnippet(for: .claudeDesktop, executablePath: activeBinary).utf8
        ).write(to: claudeURL)

        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        try fm.createDirectory(at: windsurfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(
            SystemIntegrationService.mcpConfigSnippet(for: .windsurf, executablePath: staleBinary).utf8
        ).write(to: windsurfURL)

        // 4. Connected & Path Outdated Codex TOML
        let codexURL = SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: fakeHome)
        try fm.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(
            SystemIntegrationService.mcpConfigSnippet(for: .codex, executablePath: staleBinary).utf8
        ).write(to: codexURL)

        let claudeStatus = SystemIntegrationService.detectMCPClientStatus(
            for: .claudeDesktop,
            executablePath: activeBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(claudeStatus.state == .connected)
        #expect(claudeStatus.configuredCommand == activeBinary)

        let windsurfStatus = SystemIntegrationService.detectMCPClientStatus(
            for: .windsurf,
            executablePath: activeBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(windsurfStatus.state == .pathOutdated)
        #expect(windsurfStatus.configuredCommand == staleBinary)

        let codexOutdated = SystemIntegrationService.detectMCPClientStatus(
            for: .codex,
            executablePath: activeBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(codexOutdated.state == .pathOutdated)
        #expect(codexOutdated.configuredCommand == staleBinary)
    }

    @Test("SystemIntegrationService atomic JSON merge, Update Path, and Uninstall preserve unrelated keys/servers and create backups")
    func consentedJSONMergeUpdatePathAndUninstallWithBackup() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let oldBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        try FileManager.default.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let originalJSON = """
            {
              "theme": "dark",
              "mcpServers": {
                "filesystem": {
                  "command": "/usr/local/bin/mcp-fs",
                  "args": ["--root", "/tmp"]
                }
              }
            }
            """
        try Data(originalJSON.utf8).write(to: cursorURL)

        // Install
        let installResult = try SystemIntegrationService.installMCPClient(
            .cursor,
            executablePath: oldBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(installResult.updatedStatus.state == .connected)
        let installBackup = try #require(installResult.backupURL)
        #expect(FileManager.default.fileExists(atPath: installBackup.path))
        #expect(try String(contentsOf: installBackup, encoding: .utf8) == originalJSON)

        let afterInstallObj = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: cursorURL)) as? [String: Any]
        )
        #expect(afterInstallObj["theme"] as? String == "dark")
        let afterInstallServers = try #require(afterInstallObj["mcpServers"] as? [String: Any])
        #expect(afterInstallServers["filesystem"] != nil)
        let installedGotoo = try #require(afterInstallServers["gotoo"] as? [String: Any])
        #expect(installedGotoo["command"] as? String == oldBinary)
        #expect(installedGotoo["args"] as? [String] == ["--mcp-stdio"])
        #expect(installedGotoo["type"] as? String == "stdio")

        // Update Path
        let updateResult = try SystemIntegrationService.updateMCPClientPath(
            .cursor,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(updateResult.updatedStatus.state == .connected)
        #expect(updateResult.updatedStatus.configuredCommand == appBinary)
        #expect(updateResult.backupURL != nil)

        // Uninstall
        let uninstallResult = try SystemIntegrationService.uninstallMCPClient(
            .cursor,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(uninstallResult.updatedStatus.state == .installed)
        #expect(uninstallResult.backupURL != nil)

        let afterUninstallObj = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: cursorURL)) as? [String: Any]
        )
        #expect(afterUninstallObj["theme"] as? String == "dark")
        let afterUninstallServers = try #require(afterUninstallObj["mcpServers"] as? [String: Any])
        #expect(afterUninstallServers["gotoo"] == nil)
        #expect(afterUninstallServers["filesystem"] != nil)
    }

    @Test("SystemIntegrationService comment-preserving Codex TOML merge, Update Path, and Uninstall preserve comments and sibling servers")
    func consentedCodexTOMLMergeUpdatePathAndUninstallPreservesComments() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let oldBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let codexURL = SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: fakeHome)
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let originalTOML = """
            # Codex global configuration
            model = "o3"

            # Keep sibling filesystem MCP server
            [mcp_servers.filesystem]
            command = "/usr/local/bin/mcp-fs"
            args = ["--readonly"]
            """
        try Data(originalTOML.utf8).write(to: codexURL)

        // Install
        let installResult = try SystemIntegrationService.installMCPClient(
            .codex,
            executablePath: oldBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(installResult.updatedStatus.state == .connected)
        let installBackup = try #require(installResult.backupURL)
        #expect(FileManager.default.fileExists(atPath: installBackup.path))

        let afterInstallTOML = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(afterInstallTOML.contains("# Codex global configuration"))
        #expect(afterInstallTOML.contains("# Keep sibling filesystem MCP server"))
        #expect(afterInstallTOML.contains("model = \"o3\""))
        let installedCards = AIAgentWorkspaceInspectorService.parseMCPServersTOML(
            afterInstallTOML,
            clientId: SystemIntegrationService.MCPClientKind.codex.rawValue,
            clientDisplayName: SystemIntegrationService.MCPClientKind.codex.displayName,
            scope: "global",
            configPath: codexURL.path
        )
        #expect(installedCards.count == 2)
        #expect(installedCards.first(where: { $0.name == "filesystem" })?.command == "/usr/local/bin/mcp-fs")
        let gotooInstalled = try #require(installedCards.first(where: { $0.name == "gotoo" }))
        #expect(gotooInstalled.command == oldBinary)
        #expect(gotooInstalled.args == ["--mcp-stdio"])

        // Update Path
        let updateResult = try SystemIntegrationService.updateMCPClientPath(
            .codex,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(updateResult.updatedStatus.state == .connected)
        #expect(updateResult.updatedStatus.configuredCommand == appBinary)
        let afterUpdateTOML = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(afterUpdateTOML.contains("# Codex global configuration"))
        #expect(afterUpdateTOML.contains("# Keep sibling filesystem MCP server"))

        // Uninstall
        let uninstallResult = try SystemIntegrationService.uninstallMCPClient(
            .codex,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(uninstallResult.updatedStatus.state == .installed)
        let afterUninstallTOML = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(afterUninstallTOML.contains("# Codex global configuration"))
        #expect(afterUninstallTOML.contains("# Keep sibling filesystem MCP server"))
        #expect(afterUninstallTOML.contains("model = \"o3\""))
        let remainingCards = AIAgentWorkspaceInspectorService.parseMCPServersTOML(
            afterUninstallTOML,
            clientId: SystemIntegrationService.MCPClientKind.codex.rawValue,
            clientDisplayName: SystemIntegrationService.MCPClientKind.codex.displayName,
            scope: "global",
            configPath: codexURL.path
        )
        #expect(remainingCards.map(\.name) == ["filesystem"])
    }

    @Test("Preferences and Welcome MCP controls render live status and require confirmation before writing")
    @MainActor
    func preferencesAndWelcomeMCPControlsRequireConfirmation() async throws {
        let fakeHome = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: fakeHome)
            WindowSheetCoordinator.confirmHandlerForTesting = nil
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        try FileManager.default.createDirectory(
            at: fakeHome.appendingPathComponent(".cursor", isDirectory: true),
            withIntermediateDirectories: true
        )

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.mcpClientHomeDirectoryForTesting = fakeHome
        prefs.mcpClientExecutablePathForTesting = appBinary
        prefs.mcpClientApplicationsDirectoriesForTesting = []
        prefs.mcpClientCLISearchDirectoriesForTesting = []
        prefs.mcpProbeRunnerForTesting = {
            SystemIntegrationService.MCPProbeResult(
                passed: true,
                serverName: "gotoo-mcp",
                toolCount: 3,
                executablePath: appBinary,
                isOutsideApplications: false,
                detail: "gotoo-mcp · 3 tools"
            )
        }

        prefs.showPage(.ai)
        let aiTexts = prefs.renderedTextsInBodyForTesting
        for client in SystemIntegrationService.MCPClientKind.allCases {
            #expect(aiTexts.contains { $0.contains(client.displayName) })
        }

        // Cancelled confirmation must never write to disk
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        var capturedMessage = ""
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, message, _, _, _ in
            capturedMessage = message
            return false
        }
        await prefs.performMCPClientAction(client: .cursor, action: .install)
        #expect(capturedMessage.contains(".cursor/mcp.json"))
        #expect(!FileManager.default.fileExists(atPath: cursorURL.path))

        // Confirmed install writes config and updates status to Connected
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        await prefs.performMCPClientAction(client: .cursor, action: .install)
        #expect(FileManager.default.fileExists(atPath: cursorURL.path))
        let statusAfterInstall = SystemIntegrationService.detectMCPClientStatus(
            for: .cursor,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(statusAfterInstall.state == .connected)

        // Welcome window asynchronously detects MCP clients and supports confirmed Connect
        let codexDir = fakeHome.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let state = AppState(settingsURL: fakeHome.appendingPathComponent("settings.json"), monitorVolumes: false)
        let welcome = WelcomeWindowController(
            state: state,
            fullDiskAccessChecker: { true },
            openFullDiskAccessSettingsAction: { true },
            localRuntimeDetector: { [:] },
            mcpClientDetector: {
                SystemIntegrationService.detectAllMCPClientStatuses(
                    executablePath: appBinary,
                    homeDirectory: fakeHome,
                    applicationsDirectories: [],
                    cliSearchDirectories: []
                )
            },
            mcpClientInstaller: { client, action in
                try SystemIntegrationService.mutateMCPClientConfig(
                    client: client,
                    action: action,
                    executablePath: appBinary,
                    homeDirectory: fakeHome,
                    applicationsDirectories: [],
                    cliSearchDirectories: []
                )
            }
        )
        defer { welcome.close() }

        await welcome.waitForMCPClientDetectionForTesting()
        #expect(welcome.mcpClientBadgesForTesting[.cursor]?.semanticTone == .success)
        #expect(welcome.mcpClientBadgesForTesting[.codex]?.semanticTone == .accent)

        await welcome.triggerConnectMCPClientForTesting(.codex, action: .install)
        let codexStatus = SystemIntegrationService.detectMCPClientStatus(
            for: .codex,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(codexStatus.state == .connected)
        #expect(welcome.mcpClientBadgesForTesting[.codex]?.semanticTone == .success)
    }

    @Test("SystemIntegrationService.probeMCPStdioHandshake passes on valid JSON-RPC stdio and enforces timeout on hanging binary")
    func liveMCPStdioProbePassAndTimeout() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let goodScript = dir.appendingPathComponent("mock-mcp-pass.sh")
        let goodBody = """
            #!/bin/sh
            cat >/dev/null
            printf '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2024-11-05","serverInfo":{"name":"gotoo-mcp","version":"1.1.0"}}}\\n'
            printf '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"gotoo_search_semantic"},{"name":"gotoo_propose_file_plan"}]}}\\n'
            """
        try Data(goodBody.utf8).write(to: goodScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: goodScript.path)

        let passResult = await SystemIntegrationService.probeMCPStdioHandshake(executablePath: goodScript.path, timeout: 2.0)
        #expect(passResult.passed)
        #expect(passResult.serverName == "gotoo-mcp")
        #expect(passResult.toolCount == 2)
        #expect(passResult.isOutsideApplications)

        let hangScript = dir.appendingPathComponent("mock-mcp-hang.sh")
        let hangBody = """
            #!/bin/sh
            sleep 10
            """
        try Data(hangBody.utf8).write(to: hangScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hangScript.path)

        let start = Date()
        let timeoutResult = await SystemIntegrationService.probeMCPStdioHandshake(executablePath: hangScript.path, timeout: 0.4)
        let elapsed = Date().timeIntervalSince(start)
        #expect(!timeoutResult.passed)
        #expect(timeoutResult.detail.contains("Timed out"))
        #expect(elapsed < 2.0)
    }

    @Test("PreferencesWindowController renders Indexed Roots, .gotooignore, model discovery, live MCP probe, and last-root safeguard")
    @MainActor
    func preferencesAIAndServiceHubControls() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let originalSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(originalSettings)
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            WindowSheetCoordinator.informHandlerForTesting = nil
        }

        let customRoot = dir.appendingPathComponent("ClientWork", isDirectory: true)
        try FileManager.default.createDirectory(at: customRoot, withIntermediateDirectories: true)

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .localOpenAICompatible
            s.ai.indexedRoots = [customRoot.path]
        }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.mcpProbeRunnerForTesting = {
            SystemIntegrationService.MCPProbeResult(
                passed: true,
                serverName: "gotoo-mcp",
                toolCount: 3,
                executablePath: "/tmp/Gotoo",
                isOutsideApplications: true,
                detail: "gotoo-mcp · 3 tools"
            )
        }
        var openedIgnoreURL: URL?
        prefs.openURLHandlerForTesting = { url in
            openedIgnoreURL = url
        }

        prefs.showPage(.ai)
        let aiTexts = prefs.renderedTextsInBodyForTesting
        #expect(aiTexts.contains { $0.contains("ClientWork") })
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.ai.indexedRoots.addBtn", defaultValue: "Add Folder…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.ai.discoverModelsBtn", defaultValue: "Discover Models")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: ".gotooignore") == true)

        prefs.openGotooIgnore(forRootPath: customRoot.path)
        let expectedIgnore = customRoot.appendingPathComponent(".gotooignore").standardizedFileURL
        #expect(openedIgnoreURL == expectedIgnore)
        #expect(FileManager.default.fileExists(atPath: expectedIgnore.path))

        // Removing the last indexed root must ask for confirmation and preserve root when cancelled
        var confirmAsked = false
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            confirmAsked = true
            return false
        }
        prefs.removeIndexedRootPath(customRoot.path)
        try await Task.sleep(for: .milliseconds(50))
        #expect(confirmAsked)
        #expect(AppState.shared.settings.ai.indexedRoots.count == 1)

        // Service Hub renders MCP Help & Test MCP alongside live probe status; Open Spec lives on Plugins page
        prefs.showPage(.serviceHub)
        try await Task.sleep(for: .milliseconds(50))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.mcpHelp", defaultValue: "MCP Help")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.ai.testMcpBtn", defaultValue: "Test MCP")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec")) == nil)
        prefs.showPage(.plugins)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec")) == true)
    }
}
