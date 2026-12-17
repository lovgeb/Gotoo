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
            let data = try #require(snippet.data(using: .utf8))
            let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let servers = try #require(obj["mcpServers"] as? [String: Any])
            let gotoo = try #require(servers["gotoo"] as? [String: Any])
            #expect(gotoo["command"] as? String == appBinary)
            #expect(gotoo["args"] as? [String] == ["--mcp-stdio"])
            if client == .cursor {
                #expect(gotoo["type"] as? String == "stdio")
            }

            let configURL = SystemIntegrationService.mcpConfigFileURL(for: client, homeDirectory: fakeHome)
            #expect(!FileManager.default.fileExists(atPath: configURL.path))

            let revealTarget = SystemIntegrationService.revealTargetURLForMCPConfig(for: client, homeDirectory: fakeHome)
            #expect(revealTarget == fakeHome.standardizedFileURL)
            // Must never create third-party config files or directories
            #expect(!FileManager.default.fileExists(atPath: configURL.path))
        }

        let claudeURL = SystemIntegrationService.mcpConfigFileURL(for: .claudeDesktop, homeDirectory: fakeHome)
        #expect(claudeURL.path.hasSuffix("Library/Application Support/Claude/claude_desktop_config.json"))
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        #expect(cursorURL.path.hasSuffix(".cursor/mcp.json"))
        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        #expect(windsurfURL.path.hasSuffix(".codeium/windsurf/mcp_config.json"))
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
