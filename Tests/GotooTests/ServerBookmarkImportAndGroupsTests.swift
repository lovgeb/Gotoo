import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Server Bookmark Groups, Importers & Grouped Sidebar")
struct ServerBookmarkImportAndGroupsTests {

    // MARK: - 1. Backward Compatibility & Serialization Security

    @Test("Legacy UserSettings JSON without groupPath decodes cleanly at top level and never stores passwords")
    func legacyUserSettingsDecodeAndNoPasswordLeak() throws {
        let legacyJSON = """
            {
              "savedServers": [
                {
                  "id": "11111111-1111-1111-1111-111111111111",
                  "name": "Legacy SFTP",
                  "kind": "SFTP",
                  "host": "legacy.example.com",
                  "port": 22,
                  "username": "deploy",
                  "basePath": "/srv/app",
                  "useTLS": true,
                  "allowInsecureTLS": false
                }
              ]
            }
            """
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.savedServers.count == 1)
        #expect(decoded.savedServers[0].name == "Legacy SFTP")
        #expect(decoded.savedServers[0].groupPath.isEmpty)

        // Encode settings with grouped server and verify groupPath round-trips with zero password keys
        var settings = UserSettings()
        settings.savedServers = [
            ServerConnectionConfig(
                name: "Prod Web",
                kind: .sftp,
                host: "prod.example.com",
                port: 2222,
                username: "ops",
                basePath: "/var/www",
                useTLS: true,
                allowInsecureTLS: false,
                groupPath: [" Production ", "EU", ""]
            )
        ]
        let encoded = try JSONEncoder().encode(settings)
        let encodedString = String(data: encoded, encoding: .utf8) ?? ""
        #expect(!encodedString.lowercased().contains("\"password\""))

        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(roundTripped.savedServers.count == 1)
        #expect(roundTripped.savedServers[0].groupPath == ["Production", "EU"])
    }

    // MARK: - 2. FileZilla sitemanager.xml Importer

    @Test("FileZilla XML preserves nested folders, decodes base64 passwords and RemoteDir, maps protocols, and skips unsupported S3")
    func fileZillaNestedFoldersAndProtocolMapping() throws {
        let secretB64 = Data("s3cr3t-pass".utf8).base64EncodedString()
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <FileZilla3 version="3.66.5">
              <Servers>
                <Folder expanded="1">Production
                  <Folder expanded="1">EU-West
                    <Server>
                      <Host>eu1.example.com</Host>
                      <Port>2222</Port>
                      <Protocol>1</Protocol>
                      <User>deploy</User>
                      <Pass encoding="base64">\(secretB64)</Pass>
                      <Name>EU App 01</Name>
                      <RemoteDir>1 0 3 var 3 www</RemoteDir>
                    </Server>
                    <Server>
                      <Host>s3.amazonaws.com</Host>
                      <Port>443</Port>
                      <Protocol>8</Protocol>
                      <User>AKIAEXAMPLE</User>
                      <Name>Prod Buckets</Name>
                    </Server>
                  </Folder>
                  <Server>
                    <Host>ftps.example.com</Host>
                    <Port>21</Port>
                    <Protocol>4</Protocol>
                    <User>ftpuser</User>
                    <Name>FTPS Edge</Name>
                  </Server>
                </Folder>
                <Server>
                  <Host>dav.example.com</Host>
                  <Port>443</Port>
                  <Protocol>6</Protocol>
                  <User>davuser</User>
                  <Name>Top WebDAV</Name>
                  <RemoteDir>/files</RemoteDir>
                </Server>
              </Servers>
            </FileZilla3>
            """

        let result = try ServerBookmarkImporter.parseFileZillaXML(Data(xml.utf8))
        #expect(result.sourceFormat == .fileZilla)
        #expect(result.candidates.count == 3)
        #expect(result.skipped.count == 1)
        #expect(result.skipped[0].name == "Prod Buckets")
        #expect(result.skipped[0].protocolName == "Amazon S3")
        #expect(result.skipped[0].groupPath == ["Production", "EU-West"])

        let eu = try #require(result.candidates.first(where: { $0.config.name == "EU App 01" }))
        #expect(eu.config.kind == .sftp)
        #expect(eu.config.host == "eu1.example.com")
        #expect(eu.config.port == 2222)
        #expect(eu.config.username == "deploy")
        #expect(eu.config.basePath == "/var/www")
        #expect(eu.config.groupPath == ["Production", "EU-West"])
        #expect(eu.config.allowInsecureTLS == false)
        #expect(eu.password == "s3cr3t-pass")

        let ftps = try #require(result.candidates.first(where: { $0.config.name == "FTPS Edge" }))
        #expect(ftps.config.kind == .ftp)
        #expect(ftps.config.useTLS == true)
        #expect(ftps.config.groupPath == ["Production"])
        #expect(ftps.config.allowInsecureTLS == false)

        let dav = try #require(result.candidates.first(where: { $0.config.name == "Top WebDAV" }))
        #expect(dav.config.kind == .webdav)
        #expect(dav.config.useTLS == true)
        #expect(dav.config.basePath == "/files")
        #expect(dav.config.groupPath.isEmpty)
        #expect(dav.config.allowInsecureTLS == false)
    }

    // MARK: - 3. Cyberduck .duck File & Directory Importer

    @Test("Cyberduck .duck files and nested directories preserve groupPath and skip unsupported cloud protocols")
    func cyberduckDirectoryAndSingleDuckImport() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-duck-test-\(UUID().uuidString)", isDirectory: true)
        let subDir = tmpDir.appendingPathComponent("Clients/Acme", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sftpDuck: [String: Any] = [
            "Protocol": "sftp",
            "Hostname": "acme.example.com",
            "Port": "22",
            "Username": "alice",
            "Nickname": "Acme SFTP",
            "Path": "/uploads",
        ]
        let s3Duck: [String: Any] = [
            "Protocol": "s3",
            "Hostname": "s3.amazonaws.com",
            "Nickname": "Acme S3",
        ]

        let sftpData = try PropertyListSerialization.data(fromPropertyList: sftpDuck, format: .xml, options: 0)
        let s3Data = try PropertyListSerialization.data(fromPropertyList: s3Duck, format: .xml, options: 0)
        try sftpData.write(to: subDir.appendingPathComponent("acme.duck"))
        try s3Data.write(to: subDir.appendingPathComponent("s3.duck"))

        let result = try ServerBookmarkImporter.importFromURL(tmpDir)
        #expect(result.sourceFormat == .cyberduck)
        #expect(result.candidates.count == 1)
        #expect(result.skipped.count == 1)

        let imported = result.candidates[0]
        #expect(imported.config.name == "Acme SFTP")
        #expect(imported.config.kind == .sftp)
        #expect(imported.config.host == "acme.example.com")
        #expect(imported.config.username == "alice")
        #expect(imported.config.basePath == "/uploads")
        #expect(imported.config.groupPath == ["Clients", "Acme"])
        #expect(imported.config.allowInsecureTLS == false)

        #expect(result.skipped[0].name == "Acme S3")
        #expect(result.skipped[0].protocolName == "s3")
    }

    // MARK: - 4. Transmit & ForkLift Exports

    @Test("Transmit plist export and ForkLift JSON export preserve nested groups and skip unsupported protocols")
    func transmitAndForkLiftExports() throws {
        let transmitPlist: [String: Any] = [
            "collections": [
                [
                    "name": "Staging",
                    "favorites": [
                        [
                            "nickname": "Staging WebDAV",
                            "protocol": "WebDAV HTTPS",
                            "server": "dav.staging.example.com",
                            "port": 443,
                            "username": "stage",
                            "initialPath": "/webdav",
                        ],
                        [
                            "nickname": "B2 Archive",
                            "protocol": "Backblaze B2",
                            "server": "api.backblazeb2.com",
                        ],
                    ],
                ]
            ]
        ]
        let transmitData = try PropertyListSerialization.data(fromPropertyList: transmitPlist, format: .xml, options: 0)
        let transmitResult = try ServerBookmarkImporter.parseTransmitExport(transmitData)
        #expect(transmitResult.sourceFormat == .transmit)
        #expect(transmitResult.candidates.count == 1)
        #expect(transmitResult.skipped.count == 1)
        #expect(transmitResult.candidates[0].config.kind == .webdav)
        #expect(transmitResult.candidates[0].config.useTLS == true)
        #expect(transmitResult.candidates[0].config.groupPath == ["Staging"])
        #expect(transmitResult.candidates[0].config.allowInsecureTLS == false)

        let forkLiftJSON = """
            {
              "favorites": [
                {
                  "name": "Office",
                  "children": [
                    {
                      "name": "NAS Share",
                      "protocol": "smb",
                      "host": "nas.office.local",
                      "port": 445,
                      "username": "media",
                      "remotePath": "/Shared"
                    },
                    {
                      "name": "Cloud Bucket",
                      "protocol": "s3",
                      "host": "s3.us-east-1.amazonaws.com"
                    }
                  ]
                }
              ]
            }
            """
        let forkLiftResult = try ServerBookmarkImporter.parseForkLiftExport(Data(forkLiftJSON.utf8))
        #expect(forkLiftResult.sourceFormat == .forkLift)
        #expect(forkLiftResult.candidates.count == 1)
        #expect(forkLiftResult.skipped.count == 1)
        #expect(forkLiftResult.candidates[0].config.kind == .smb)
        #expect(forkLiftResult.candidates[0].config.groupPath == ["Office"])
        #expect(forkLiftResult.candidates[0].config.allowInsecureTLS == false)
    }

    // MARK: - 5. ~/.ssh/config Promotion

    @Test("SSHConfigParser entries convert to grouped SSH ServerConnectionConfig candidates")
    func sshConfigPromotion() {
        let sshContent = """
            Host prod-api
                HostName 10.0.1.20
                User ubuntu
                Port 2202
                ProxyJump bastion.example.com
            """
        let entries = SSHConfigParser.parse(content: sshContent)
        let parsed = ServerBookmarkImporter.candidatesFromSSHConfig(entries: entries, targetGroupPath: ["SSH", "Prod"])
        #expect(parsed.sourceFormat == .sshConfig)
        #expect(parsed.candidates.count == 1)
        let cfg = parsed.candidates[0].config
        #expect(cfg.name == "prod-api")
        #expect(cfg.kind == .ssh)
        #expect(cfg.host == "10.0.1.20")
        #expect(cfg.port == 2202)
        #expect(cfg.username == "ubuntu")
        #expect(cfg.proxyJump == "bastion.example.com")
        #expect(cfg.groupPath == ["SSH", "Prod"])
        #expect(cfg.allowInsecureTLS == false)
    }

    // MARK: - 6. Duplicate Policies & Opt-In Passwords

    @Test("Duplicate handling supports skip, overwrite, keepBoth, and explicit password opt-in")
    func duplicatePoliciesAndPasswordOptIn() {
        let candidate = ImportedServerCandidate(
            config: ServerConnectionConfig(
                name: "Prod API",
                kind: .sftp,
                host: "api.example.com",
                port: 22,
                username: "deploy",
                basePath: "/srv",
                allowInsecureTLS: true,
                groupPath: ["Prod"]
            ),
            password: "top-secret-password",
            sourceFormat: .fileZilla
        )
        #expect(candidate.config.allowInsecureTLS == false)

        // First import without password opt-in
        let first = ServerBookmarkImporter.applyImport(
            existing: [],
            candidates: [candidate],
            policy: .skip,
            savePasswords: false
        )
        #expect(first.addedCount == 1)
        #expect(first.mergedServers.count == 1)
        #expect(first.passwordsToSave.isEmpty)
        #expect(first.mergedServers[0].allowInsecureTLS == false)

        // Second import with .skip creates zero duplicates
        let secondSkip = ServerBookmarkImporter.applyImport(
            existing: first.mergedServers,
            candidates: [candidate],
            policy: .skip,
            savePasswords: true
        )
        #expect(secondSkip.addedCount == 0)
        #expect(secondSkip.skippedDuplicateCount == 1)
        #expect(secondSkip.mergedServers.count == 1)
        #expect(secondSkip.passwordsToSave.isEmpty)

        // Overwrite preserves stable UUID and saves password when opted in
        let existingID = first.mergedServers[0].id
        var updatedCandidate = candidate
        updatedCandidate.config.name = "Prod API Renamed"
        let overwrite = ServerBookmarkImporter.applyImport(
            existing: first.mergedServers,
            candidates: [updatedCandidate],
            policy: .overwrite,
            savePasswords: true
        )
        #expect(overwrite.overwrittenCount == 1)
        #expect(overwrite.mergedServers.count == 1)
        #expect(overwrite.mergedServers[0].id == existingID)
        #expect(overwrite.mergedServers[0].name == "Prod API Renamed")
        #expect(overwrite.passwordsToSave.count == 1)
        #expect(overwrite.passwordsToSave[0].serverID == existingID)

        // Keep both creates a second entry with disambiguated name
        let keepBoth = ServerBookmarkImporter.applyImport(
            existing: first.mergedServers,
            candidates: [candidate],
            policy: .keepBoth,
            savePasswords: false
        )
        #expect(keepBoth.addedCount == 1)
        #expect(keepBoth.mergedServers.count == 2)
        #expect(keepBoth.mergedServers[1].name == "Prod API (2)")
    }

    // MARK: - 7. Grouped Sidebar Tree, Expandability & Compact Rail

    @Test("AppState.buildGroupedServerSidebarNodes creates nested .serverGroup trees and SidebarView expands them")
    @MainActor
    func groupedSidebarNodesAndExpansion() {
        let s1 = ServerConnectionConfig(name: "EU Web", kind: .sftp, host: "eu.example.com", groupPath: ["Prod", "EU"])
        let s2 = ServerConnectionConfig(name: "US Web", kind: .sftp, host: "us.example.com", groupPath: ["Prod", "US"])
        let s3 = ServerConnectionConfig(name: "Standalone", kind: .webdav, host: "dav.example.com")

        let items: [(server: ServerConnectionConfig, node: SidebarNode)] = [s1, s2, s3].map { srv in
            (
                server: srv,
                node: SidebarNode(id: "srv-\(srv.id.uuidString)", kind: .server, title: srv.name, iconName: "server.rack", serverID: srv.id)
            )
        }

        let built = AppState.buildGroupedServerSidebarNodes(items: items)
        #expect(built.count == 2)
        let prodGroup = built[0]
        #expect(prodGroup.kind == .serverGroup)
        #expect(prodGroup.title == "Prod")
        #expect(prodGroup.subtitle == "2")
        #expect(prodGroup.children.count == 2)
        #expect(prodGroup.children[0].kind == .serverGroup)
        #expect(prodGroup.children[0].title == "EU")
        #expect(prodGroup.children[0].children.count == 1)
        #expect(prodGroup.children[0].children[0].title == "EU Web")
        #expect(built[1].kind == .server)
        #expect(built[1].title == "Standalone")

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 480))
        let remoteSection = SidebarNode(id: "sec-srv", kind: .section, title: "Remote Locations", children: built)
        #expect(sidebar.outlineView(NSOutlineView(), isItemExpandable: remoteSection) == true)
        #expect(sidebar.outlineView(NSOutlineView(), isItemExpandable: prodGroup) == true)
        #expect(sidebar.outlineView(NSOutlineView(), isItemExpandable: built[1]) == false)

        // Compact rail mode should remain functional with nested .serverGroup nodes
        sidebar.setCompactRail(true)
        #expect(sidebar.isCompactRail == true)
    }

    // MARK: - 8. ConnectServerWindowController Grouped PopUp

    @Test("ConnectServerWindowController renders grouped headers in savedPopUp")
    @MainActor
    func connectServerGroupedPopUp() {
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }
        AppState.shared.updateSettings {
            $0.savedServers = [
                ServerConnectionConfig(name: "EU App", kind: .sftp, host: "eu.example.com", groupPath: ["Prod", "EU"]),
                ServerConnectionConfig(name: "Loose Host", kind: .webdav, host: "dav.example.com"),
            ]
        }

        let controller = ConnectServerWindowController()
        controller.reloadSaved()
        let titles = controller.savedPopUpItemsForTesting
        let disabled = controller.savedPopUpDisabledIndicesForTesting

        #expect(titles.contains("── Prod / EU ──"))
        #expect(titles.contains("    EU App (SFTP)"))
        #expect(!disabled.isEmpty)
    }
}
