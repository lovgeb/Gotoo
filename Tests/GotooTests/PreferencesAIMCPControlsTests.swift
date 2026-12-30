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

    @Test("SystemIntegrationService preserves 0600 permissions on config files and enforces 0600 on backups")
    func configAndBackupPreserveRestrictivePermissions() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default

        // 1. Newly created config defaults to 0600
        let claudeResult = try SystemIntegrationService.installMCPClient(
            .claudeCode,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        let newAttrs = try fm.attributesOfItem(atPath: claudeResult.configURL.path)
        let newMode = try #require(newAttrs[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(newMode == 0o600)

        // 2. Existing 0600 config with credentials preserves 0600 on both live file and backup
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        try fm.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let secretConfig = """
            {
              "mcpServers": {
                "private": {
                  "command": "/usr/local/bin/mcp-private",
                  "env": { "API_TOKEN": "top-secret-token" }
                }
              }
            }
            """
        try Data(secretConfig.utf8).write(to: cursorURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cursorURL.path)

        let cursorResult = try SystemIntegrationService.installMCPClient(
            .cursor,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        let liveAttrs = try fm.attributesOfItem(atPath: cursorURL.path)
        let liveMode = try #require(liveAttrs[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(liveMode == 0o600)

        let backupURL = try #require(cursorResult.backupURL)
        let backupAttrs = try fm.attributesOfItem(atPath: backupURL.path)
        let backupMode = try #require(backupAttrs[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(backupMode == 0o600)

        // 3. Existing 0644 config preserves 0644 on live file while enforcing 0600 on backup
        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        try fm.createDirectory(at: windsurfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"mcpServers\": {}}\n".utf8).write(to: windsurfURL)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: windsurfURL.path)

        let windsurfResult = try SystemIntegrationService.installMCPClient(
            .windsurf,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        let windsurfLiveMode = try #require(try fm.attributesOfItem(atPath: windsurfURL.path)[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(windsurfLiveMode == 0o644)
        let windsurfBackup = try #require(windsurfResult.backupURL)
        let windsurfBackupMode = try #require(try fm.attributesOfItem(atPath: windsurfBackup.path)[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(windsurfBackupMode == 0o600)
    }

    @Test("SystemIntegrationService fails closed on invalid UTF-8 TOML config without altering file")
    func invalidUTF8TOMLFailsClosedWithoutAlteringFile() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default
        let codexURL = SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: fakeHome)
        try fm.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let invalidBytes = Data([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28])
        try invalidBytes.write(to: codexURL)

        var thrownError: SystemIntegrationService.MCPConfigMutationError?
        do {
            _ = try SystemIntegrationService.installMCPClient(
                .codex,
                executablePath: appBinary,
                homeDirectory: fakeHome,
                applicationsDirectories: [],
                cliSearchDirectories: []
            )
        } catch let error as SystemIntegrationService.MCPConfigMutationError {
            thrownError = error
        }

        guard case .unreadableExistingConfig = thrownError else {
            Issue.record("Expected unreadableExistingConfig, got \(String(describing: thrownError))")
            return
        }
        #expect(try Data(contentsOf: codexURL) == invalidBytes)
        let codexDirItems = try fm.contentsOfDirectory(atPath: codexURL.deletingLastPathComponent().path)
        #expect(codexDirItems.filter { $0.contains(".gotoo-backup-") }.isEmpty)
    }

    @Test("SystemIntegrationService rejects symlink escapes outside homeDirectory and PrivacyGuard-sensitive targets")
    func symlinkEscapeAndPrivacyGuardSensitiveTargetsRejected() throws {
        let fakeHome = try makeTempDir()
        let outsideDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: fakeHome)
            try? FileManager.default.removeItem(at: outsideDir)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default

        // 1. Symlink escape outside homeDirectory -> invalidTargetPath
        let escapedFile = outsideDir.appendingPathComponent("escaped.json", isDirectory: false)
        let escapedOriginal = Data("{\"untouched\": true}\n".utf8)
        try escapedOriginal.write(to: escapedFile)

        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        try fm.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: cursorURL, withDestinationURL: escapedFile)

        var escapeError: SystemIntegrationService.MCPConfigMutationError?
        do {
            _ = try SystemIntegrationService.installMCPClient(
                .cursor,
                executablePath: appBinary,
                homeDirectory: fakeHome,
                applicationsDirectories: [],
                cliSearchDirectories: []
            )
        } catch let error as SystemIntegrationService.MCPConfigMutationError {
            escapeError = error
        }

        guard case .invalidTargetPath = escapeError else {
            Issue.record("Expected invalidTargetPath for symlink escape, got \(String(describing: escapeError))")
            return
        }
        #expect(try Data(contentsOf: escapedFile) == escapedOriginal)

        // 2. Symlink inside homeDirectory pointing to PrivacyGuard-sensitive .env -> sensitiveTargetPath
        let sensitiveFile = fakeHome.appendingPathComponent(".env", isDirectory: false)
        let sensitiveOriginal = Data("SECRET_KEY=do-not-touch\n".utf8)
        try sensitiveOriginal.write(to: sensitiveFile)

        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        try fm.createDirectory(at: windsurfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: windsurfURL, withDestinationURL: sensitiveFile)

        var sensitiveError: SystemIntegrationService.MCPConfigMutationError?
        do {
            _ = try SystemIntegrationService.installMCPClient(
                .windsurf,
                executablePath: appBinary,
                homeDirectory: fakeHome,
                applicationsDirectories: [],
                cliSearchDirectories: []
            )
        } catch let error as SystemIntegrationService.MCPConfigMutationError {
            sensitiveError = error
        }

        guard case .sensitiveTargetPath = sensitiveError else {
            Issue.record("Expected sensitiveTargetPath for PrivacyGuard target, got \(String(describing: sensitiveError))")
            return
        }
        #expect(try Data(contentsOf: sensitiveFile) == sensitiveOriginal)
    }

    @Test("SystemIntegrationService rejects oversized MCP config files (> 2 MiB) on mutation")
    func oversizedConfigFileRejectedOnMutation() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default
        let cursorURL = SystemIntegrationService.mcpConfigFileURL(for: .cursor, homeDirectory: fakeHome)
        try fm.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let oversizedLength = 2 * 1024 * 1024 + 1
        let oversizedData = Data(repeating: 0x20, count: oversizedLength)
        try oversizedData.write(to: cursorURL)

        var thrownError: SystemIntegrationService.MCPConfigMutationError?
        do {
            _ = try SystemIntegrationService.installMCPClient(
                .cursor,
                executablePath: appBinary,
                homeDirectory: fakeHome,
                applicationsDirectories: [],
                cliSearchDirectories: []
            )
        } catch let error as SystemIntegrationService.MCPConfigMutationError {
            thrownError = error
        }

        guard case .unreadableExistingConfig = thrownError else {
            Issue.record("Expected unreadableExistingConfig for oversized file, got \(String(describing: thrownError))")
            return
        }
        let attrs = try fm.attributesOfItem(atPath: cursorURL.path)
        let size = try #require(attrs[.size] as? NSNumber).intValue
        #expect(size == oversizedLength)
        let cursorDirItems = try fm.contentsOfDirectory(atPath: cursorURL.deletingLastPathComponent().path)
        #expect(cursorDirItems.filter { $0.contains(".gotoo-backup-") }.isEmpty)
    }

    @Test("SystemIntegrationService updates JSON servers container in place without duplicating into mcpServers")
    func jsonServersContainerUpdatePathPreservesKeyWithoutDuplicating() throws {
        let fakeHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let oldBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default
        let copilotURL = SystemIntegrationService.mcpConfigFileURL(for: .copilot, homeDirectory: fakeHome)
        try fm.createDirectory(at: copilotURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let originalJSON = """
            {
              "servers": {
                "filesystem": {
                  "command": "/usr/local/bin/mcp-fs",
                  "args": ["--readonly"]
                },
                "gotoo": {
                  "command": "\(oldBinary)",
                  "args": ["--mcp-stdio"]
                }
              }
            }
            """
        try Data(originalJSON.utf8).write(to: copilotURL)

        let detectedBefore = SystemIntegrationService.detectMCPClientStatus(
            for: .copilot,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(detectedBefore.state == .pathOutdated)

        let updateResult = try SystemIntegrationService.updateMCPClientPath(
            .copilot,
            executablePath: appBinary,
            homeDirectory: fakeHome,
            applicationsDirectories: [],
            cliSearchDirectories: []
        )
        #expect(updateResult.updatedStatus.state == .connected)
        #expect(updateResult.updatedStatus.configuredCommand == appBinary)

        let updatedObj = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: copilotURL)) as? [String: Any]
        )
        #expect(updatedObj["mcpServers"] == nil)
        let servers = try #require(updatedObj["servers"] as? [String: Any])
        #expect(servers["filesystem"] != nil)
        let gotoo = try #require(servers["gotoo"] as? [String: Any])
        #expect(gotoo["command"] as? String == appBinary)
        #expect(gotoo["args"] as? [String] == ["--mcp-stdio"])

        // Non-object `servers` container must fail closed with invalidJSONServersContainer
        let invalidContainerData = Data("{\"servers\": [\"not-an-object\"]}\n".utf8)
        #expect(throws: SystemIntegrationService.MCPConfigMutationError.invalidJSONServersContainer(copilotURL.path)) {
            _ = try SystemIntegrationService.mergeGotooIntoJSON(
                invalidContainerData,
                client: .copilot,
                executablePath: appBinary,
                configPath: copilotURL.path
            )
        }
        #expect(throws: SystemIntegrationService.MCPConfigMutationError.invalidJSONServersContainer(copilotURL.path)) {
            _ = try SystemIntegrationService.removeGotooFromJSON(
                invalidContainerData,
                configPath: copilotURL.path
            )
        }
    }

    @Test("SystemIntegrationService.escapeTOMLBasicString escapes all TOML 1.0 ASCII control characters")
    func tomlBasicStringEscapesControlCharacters() {
        let input = "a\\b\"c\u{0000}\u{0007}\u{0008}\t\n\u{000B}\u{000C}\r\u{001F}\u{007F}\r\n"
        let escaped = SystemIntegrationService.escapeTOMLBasicString(input)
        #expect(escaped == "a\\\\b\\\"c\\u0000\\u0007\\b\\t\\n\\u000B\\f\\r\\u001F\\u007F\\r\\n")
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

        // Uninstall must pass isDestructive: true to confirmation alert
        var capturedUninstallDestructive = false
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, isDestructive in
            capturedUninstallDestructive = isDestructive
            return false
        }
        await prefs.performMCPClientAction(client: .cursor, action: .uninstall)
        #expect(capturedUninstallDestructive)
        #expect(FileManager.default.fileExists(atPath: cursorURL.path))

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

    @MainActor
    private final class MockMCPAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message, priority))
        }
    }

    @MainActor
    private final class ImmediateMCPAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class NoOpWork: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return NoOpWork()
        }
    }

    @MainActor
    private func collectSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: collectSubviews(in: sub))
        }
        return result
    }

    @Test("Preferences MCP rows preserve left-to-right Tab order, restore focus by client, announce mutations, label badges, and reflow at 200% scale")
    @MainActor
    func preferencesMCPRowsAccessibilityFocusAnnouncementsAnd200PercentScale() async throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let prevScale = DesignTokens.activeTextScale
        let fakeHome = try makeTempDir()
        defer {
            AppState.shared.applyTextScale(prevScale)
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            try? FileManager.default.removeItem(at: fakeHome)
        }

        let appBinary = "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let staleBinary = "/Users/dev/Downloads/Gotoo.app/Contents/MacOS/Gotoo"
        let fm = FileManager.default

        // Seed Windsurf as .pathOutdated (two action buttons: Update Path + Uninstall)
        let windsurfURL = SystemIntegrationService.mcpConfigFileURL(for: .windsurf, homeDirectory: fakeHome)
        try fm.createDirectory(at: windsurfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(SystemIntegrationService.mcpConfigSnippet(for: .windsurf, executablePath: staleBinary).utf8).write(to: windsurfURL)

        // Seed Claude Desktop as .connected
        let claudeURL = SystemIntegrationService.mcpConfigFileURL(for: .claudeDesktop, homeDirectory: fakeHome)
        try fm.createDirectory(at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(SystemIntegrationService.mcpConfigSnippet(for: .claudeDesktop, executablePath: appBinary).utf8).write(to: claudeURL)

        // Seed Cursor as .installed
        try fm.createDirectory(at: fakeHome.appendingPathComponent(".cursor", isDirectory: true), withIntermediateDirectories: true)

        let poster = MockMCPAnnouncementPoster()
        let announcementService = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: ImmediateMCPAnnouncementScheduler(),
            isLowPriorityEnabled: { true }
        )

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }
        prefs.announcementService = announcementService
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
        let win = try #require(prefs.window)
        let detail = prefs.detailContainerForTesting

        // 1. Left-to-right Tab order on .pathOutdated row: Update Path before Uninstall
        let loop = GotooKeyViewLoop.focusableViews(in: detail)
        let updateID = MCPClientStatusRowView.settingsActionIdentifier(action: .updatePath, client: .windsurf)
        let uninstallID = MCPClientStatusRowView.settingsActionIdentifier(action: .uninstall, client: .windsurf)
        let updateIndex = try #require(loop.firstIndex(where: { $0.identifier == updateID }))
        let uninstallIndex = try #require(loop.firstIndex(where: { $0.identifier == uninstallID }))
        #expect(updateIndex < uninstallIndex)

        // 2. Client-scoped accessibilityLabel on every MCP status badge
        let mcpRowsAt100 = collectSubviews(in: detail).compactMap { $0 as? MCPClientStatusRowView }
        #expect(mcpRowsAt100.count == SystemIntegrationService.MCPClientKind.allCases.count)
        for row in mcpRowsAt100 {
            let badgeLabel = try #require(row.statusBadge.accessibilityLabel())
            #expect(badgeLabel.contains(row.client.displayName))
            #expect(badgeLabel.contains(row.statusBadge.text))
        }

        // 3. Non-overlapping, non-clipping frames at 100% and 200% text scale (no 132pt badge cap)
        for scale in [1.0, 2.0] {
            AppState.shared.applyTextScale(scale)
            prefs.applyTheme()
            prefs.showPage(.ai)
            let rows = collectSubviews(in: detail).compactMap { $0 as? MCPClientStatusRowView }
            #expect(rows.count == SystemIntegrationService.MCPClientKind.allCases.count)
            for row in rows {
                var rects: [NSRect] = [row.titleLabel.frame, row.statusBadge.frame]
                if let sub = row.subtitleLabel {
                    rects.append(sub.frame)
                }
                for btn in row.actionButtons where !btn.isHidden {
                    rects.append(btn.frame)
                }
                for rect in rects {
                    #expect(rect.minX >= -0.5)
                    #expect(rect.maxX <= row.bounds.width + 0.5)
                    #expect(rect.minY >= -1.0)
                    #expect(rect.maxY <= row.bounds.height + 1.0)
                }
                let expectedBadgeW = min(row.bounds.width - 28, ceil(row.statusBadge.intrinsicContentSize.width))
                #expect(row.statusBadge.frame.width >= expectedBadgeW - 1.0)
                for i in 0..<rects.count {
                    for j in (i + 1)..<rects.count {
                        #expect(!rects[i].intersects(rects[j]), "Overlap at \(scale)x in Settings row \(row.client): \(rects[i]) vs \(rects[j])")
                    }
                }
            }
        }
        AppState.shared.applyTextScale(1.0)
        prefs.applyTheme()
        prefs.showPage(.ai)

        // 4. Activating Update Path keeps focus on Windsurf's remaining Uninstall button and announces .medium
        let refreshedLoop = GotooKeyViewLoop.focusableViews(in: detail)
        let windsurfUpdateBtn = try #require(refreshedLoop.first(where: { $0.identifier == updateID }))
        #expect(win.makeFirstResponder(windsurfUpdateBtn))
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }

        await prefs.performMCPClientAction(client: .windsurf, action: .updatePath)
        let restoredResponder = try #require(win.firstResponder as? NSView)
        #expect(restoredResponder.identifier == uninstallID)
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message.contains("Windsurf") == true)

        // 5. Mutation failure announces .high priority
        let codexURL = SystemIntegrationService.mcpConfigFileURL(for: .codex, homeDirectory: fakeHome)
        try fm.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: codexURL)

        await prefs.performMCPClientAction(client: .codex, action: .install)
        #expect(poster.posted.last?.priority == .high)
        #expect(poster.posted.last?.message.contains("Codex") == true)
    }
}
