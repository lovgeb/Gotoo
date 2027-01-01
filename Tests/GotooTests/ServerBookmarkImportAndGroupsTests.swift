import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Server Bookmark Groups, Importers & Grouped Sidebar", .serialized)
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

    // MARK: - 9. Outcome Formatting, Status Reporting & Sheet State

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message: message, priority: priority))
        }
    }

    @MainActor
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    @MainActor
    private final class ManualTestScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
        }
    }

    @MainActor
    private func makeAnnouncementHarness() -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
        scheduler: ManualTestScheduler
    ) {
        let clock = VirtualClock()
        let poster = MockAnnouncementPoster()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )
        return (service, poster, scheduler)
    }

    @Test("BookmarkImportOutcomeFormatter builds plain-language summaries for mixed and all-skipped outcomes")
    func outcomeFormatterCoversMixedAndZeroChangeOutcomes() {
        let mixed = BookmarkImportPlanResult(
            mergedServers: [],
            passwordsToSave: [],
            addedCount: 2,
            overwrittenCount: 1,
            skippedDuplicateCount: 3
        )
        let mixedSummary = BookmarkImportOutcomeFormatter.summary(for: mixed)
        #expect(mixedSummary == "Server bookmarks imported: 2 added, 1 overwritten, 3 duplicates skipped")
        #expect(BookmarkImportOutcomeFormatter.statusSeverity(for: mixed) == .success)
        #expect(BookmarkImportOutcomeFormatter.hasChanges(in: mixed) == true)
        #expect(!mixedSummary.contains("BookmarkImportPlanResult"))
        #expect(!mixedSummary.contains("BookmarkDuplicatePolicy"))

        let singleAdded = BookmarkImportPlanResult(
            mergedServers: [],
            passwordsToSave: [],
            addedCount: 1,
            overwrittenCount: 0,
            skippedDuplicateCount: 0
        )
        #expect(BookmarkImportOutcomeFormatter.summary(for: singleAdded) == "Server bookmarks imported: 1 added")
        #expect(BookmarkImportOutcomeFormatter.statusSeverity(for: singleAdded) == .success)

        let singleSkipped = BookmarkImportPlanResult(
            mergedServers: [],
            passwordsToSave: [],
            addedCount: 0,
            overwrittenCount: 0,
            skippedDuplicateCount: 1
        )
        #expect(BookmarkImportOutcomeFormatter.summary(for: singleSkipped) == "No servers added — 1 duplicate skipped")
        #expect(BookmarkImportOutcomeFormatter.statusSeverity(for: singleSkipped) == .info)
        #expect(BookmarkImportOutcomeFormatter.hasChanges(in: singleSkipped) == false)

        let multiSkipped = BookmarkImportPlanResult(
            mergedServers: [],
            passwordsToSave: [],
            addedCount: 0,
            overwrittenCount: 0,
            skippedDuplicateCount: 4
        )
        #expect(BookmarkImportOutcomeFormatter.summary(for: multiSkipped) == "No servers added — 4 duplicates skipped")
        #expect(BookmarkImportOutcomeFormatter.statusSeverity(for: multiSkipped) == .info)

        let emptyPlan = BookmarkImportPlanResult(
            mergedServers: [],
            passwordsToSave: [],
            addedCount: 0,
            overwrittenCount: 0,
            skippedDuplicateCount: 0
        )
        #expect(BookmarkImportOutcomeFormatter.summary(for: emptyPlan) == "No servers imported")
        #expect(BookmarkImportOutcomeFormatter.statusSeverity(for: emptyPlan) == .info)
    }

    @Test("AppState.importServers posts .success for changes and .info when all selected servers are skipped")
    @MainActor
    func appStateImportServersPostsSuccessAndInfoStatus() {
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }
        AppState.shared.updateSettings { $0.savedServers = [] }

        let candidate = ImportedServerCandidate(
            config: ServerConnectionConfig(
                name: "Stage SFTP",
                kind: .sftp,
                host: "stage.example.com",
                port: 22,
                username: "deploy",
                basePath: "/srv"
            ),
            password: nil,
            sourceFormat: .fileZilla
        )

        let firstPlan = AppState.shared.importServers(
            [candidate],
            duplicatePolicy: .skip,
            savePasswords: false
        )
        #expect(firstPlan.addedCount == 1)
        #expect(AppState.shared.statusSeverity == .success)
        #expect(AppState.shared.statusCategory == .remoteServer)
        #expect(AppState.shared.statusMessage == BookmarkImportOutcomeFormatter.summary(for: firstPlan))

        let secondPlan = AppState.shared.importServers(
            [candidate],
            duplicatePolicy: .skip,
            savePasswords: false
        )
        #expect(secondPlan.addedCount == 0)
        #expect(secondPlan.skippedDuplicateCount == 1)
        #expect(AppState.shared.statusSeverity == .info)
        #expect(AppState.shared.statusCategory == .remoteServer)
        #expect(AppState.shared.statusMessage == BookmarkImportOutcomeFormatter.summary(for: secondPlan))
    }

    @Test("ConnectServerWindowController and PreferencesWindowController report bookmark import outcomes")
    @MainActor
    func hostControllersReportBookmarkImportOutcomes() throws {
        _ = NSApplication.shared
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }

        let importedServer = ServerConnectionConfig(name: "Imported Host", kind: .sftp, host: "imp.example.com")
        AppState.shared.updateSettings { $0.savedServers = [importedServer] }

        let plan = BookmarkImportPlanResult(
            mergedServers: [importedServer],
            passwordsToSave: [],
            addedCount: 1,
            overwrittenCount: 0,
            skippedDuplicateCount: 1
        )
        let expectedSummary = BookmarkImportOutcomeFormatter.summary(for: plan)

        let connectController = ConnectServerWindowController()
        defer { connectController.close() }
        connectController.handleBookmarkImportCompleted(plan)
        #expect(connectController.isStatusHiddenForTesting == false)
        #expect(connectController.statusTextForTesting == expectedSummary)
        let hasImportedEntry = connectController.savedPopUpItemsForTesting.contains { $0.contains("Imported Host") }
        #expect(hasImportedEntry)

        let harness = makeAnnouncementHarness()
        let prefsController = PreferencesWindowController()
        defer { prefsController.close() }
        prefsController.announcementService = harness.service
        prefsController.handleBookmarkImportCompleted(plan)
        harness.scheduler.advance(by: 0.3)
        let announced = try #require(harness.poster.posted.last)
        #expect(announced.message == expectedSummary)
        #expect(announced.priority == .medium)
    }

    @Test("BookmarkImportWindowController resets auto-filled SSH Config prefix on file switch while preserving user edits")
    @MainActor
    func sshConfigAutoFillResetsOnNonSSHSourceAndPreservesUserEdit() {
        _ = NSApplication.shared
        let harness = makeAnnouncementHarness()
        let controller = BookmarkImportWindowController(announcementService: harness.service)
        defer { controller.close() }

        let sshCandidate = ImportedServerCandidate(
            config: ServerConnectionConfig(name: "bastion", kind: .ssh, host: "10.0.0.10"),
            sourceFormat: .sshConfig
        )
        let fileZillaCandidate = ImportedServerCandidate(
            config: ServerConnectionConfig(name: "Web Prod", kind: .sftp, host: "web.example.com"),
            sourceFormat: .fileZilla
        )

        let sshResult = BookmarkImportParseResult(sourceFormat: .sshConfig, candidates: [sshCandidate])
        let fileZillaResult = BookmarkImportParseResult(sourceFormat: .fileZilla, candidates: [fileZillaCandidate])

        // Loading SSH config auto-fills "SSH Config" when field is empty.
        controller.applyParseResultForTesting(sshResult)
        #expect(controller.targetGroupFieldForTesting.stringValue == "SSH Config")

        // Switching to a non-SSH source clears the auto-filled prefix.
        controller.applyParseResultForTesting(fileZillaResult)
        #expect(controller.targetGroupFieldForTesting.stringValue.isEmpty)

        // Loading SSH config again auto-fills "SSH Config", then user edits it manually.
        controller.applyParseResultForTesting(sshResult)
        #expect(controller.targetGroupFieldForTesting.stringValue == "SSH Config")
        controller.simulateTargetGroupUserEditForTesting("Prod / Imported")

        // Switching to a non-SSH source preserves the user-typed prefix.
        controller.applyParseResultForTesting(fileZillaResult)
        #expect(controller.targetGroupFieldForTesting.stringValue == "Prod / Imported")
    }

    @Test("BookmarkImportWindowController displays parse warnings with full tooltip, announcement, and scaled layout")
    @MainActor
    func warningsDisplayedWithTooltipAnnouncementAndScaledLayout() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-import-warnings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <FileZilla3 version="3.66.5">
              <Servers>
                <Server>
                  <Host>enc1.example.com</Host>
                  <Port>22</Port>
                  <Protocol>1</Protocol>
                  <User>deploy</User>
                  <Pass encoding="crypt" pubkey="abc">encrypted1</Pass>
                  <Name>Encrypted One</Name>
                </Server>
                <Server>
                  <Host>enc2.example.com</Host>
                  <Port>22</Port>
                  <Protocol>1</Protocol>
                  <User>deploy</User>
                  <Pass encoding="crypt" pubkey="def">encrypted2</Pass>
                  <Name>Encrypted Two</Name>
                </Server>
                <Server>
                  <Host>s3.amazonaws.com</Host>
                  <Port>443</Port>
                  <Protocol>8</Protocol>
                  <User>AKIAEXAMPLE</User>
                  <Name>Unsupported Bucket</Name>
                </Server>
              </Servers>
            </FileZilla3>
            """
        let xmlURL = dir.appendingPathComponent("sitemanager.xml")
        try xml.write(to: xmlURL, atomically: true, encoding: .utf8)

        let harness = makeAnnouncementHarness()
        let controller = BookmarkImportWindowController(announcementService: harness.service)
        defer { controller.close() }

        controller.loadFromURL(xmlURL)
        let parsed = try #require(controller.currentResult)
        #expect(parsed.warnings.count == 2)
        #expect(parsed.skipped.count == 1)

        #expect(controller.warningLabelForTesting.isHidden == false)
        #expect(controller.warningLabelForTesting.stringValue.contains("Encrypted One"))
        #expect(controller.warningLabelForTesting.toolTip == parsed.warnings.joined(separator: "\n"))

        harness.scheduler.advance(by: 0.3)
        let announcement = try #require(harness.poster.posted.last)
        #expect(announcement.message.contains("Encrypted One"))
        #expect(announcement.message.contains("Encrypted Two"))
        #expect(announcement.message.contains("Unsupported Bucket"))

        // Verify warning and skipped labels scale cleanly at 200% without clipping or overlap.
        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        let expectedRowHeight = DesignTokens.scaledDimension(18)
        #expect(controller.warningLabelForTesting.frame.height == expectedRowHeight)
        #expect(controller.skippedLabelForTesting.frame.height == expectedRowHeight)
        #expect(controller.warningLabelForTesting.frame.maxY < controller.skippedLabelForTesting.frame.minY)
        let tableScrollView = try #require(controller.tableViewForTesting.enclosingScrollView)
        #expect(controller.skippedLabelForTesting.frame.maxY < tableScrollView.frame.minY)
    }

    @Test("BookmarkImportWindowController Escape key and cancelOperation cancel pending announcements and close window")
    @MainActor
    func escapeCancelsPendingAnnouncementsAndClosesWindow() {
        _ = NSApplication.shared
        let harness = makeAnnouncementHarness()
        let controller = BookmarkImportWindowController(announcementService: harness.service)
        defer { controller.close() }

        #expect(controller.cancelBtnForTesting.keyEquivalent == "\u{1b}")

        controller.showWindow(nil)
        let candidate = ImportedServerCandidate(
            config: ServerConnectionConfig(name: "Edge SFTP", kind: .sftp, host: "edge.example.com"),
            sourceFormat: .fileZilla
        )
        controller.applyParseResultForTesting(
            BookmarkImportParseResult(sourceFormat: .fileZilla, candidates: [candidate])
        )

        // Cancel before debounce fires: pending .bookmarkImport announcement must be dropped and window closed.
        controller.cancelOperation(nil)
        #expect(controller.window?.isVisible == false)

        harness.scheduler.advance(by: 0.5)
        #expect(harness.poster.posted.isEmpty)
    }

    // MARK: - 10. Read-Only Installed Bookmark Source Detection

    @Test("detectInstalledBookmarkSources resolves FileZilla, Cyberduck, and ~/.ssh/config and degrades cleanly on empty/missing paths")
    func detectInstalledBookmarkSourcesPathResolutionAndGracefulDegradation() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-detect-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        // Empty home directory detects nothing
        #expect(ServerBookmarkImporter.detectInstalledBookmarkSources(homeDirectory: fakeHome).isEmpty)

        // Create FileZilla sitemanager.xml
        let fzDir = fakeHome.appendingPathComponent(".config/filezilla", isDirectory: true)
        try FileManager.default.createDirectory(at: fzDir, withIntermediateDirectories: true)
        let fzURL = fzDir.appendingPathComponent("sitemanager.xml")
        try Data("<FileZilla3><Servers></Servers></FileZilla3>".utf8).write(to: fzURL)

        // Create Cyberduck Bookmarks directory with two .duck files (one nested)
        let duckRoot = fakeHome.appendingPathComponent("Library/Application Support/Cyberduck/Bookmarks", isDirectory: true)
        let duckNested = duckRoot.appendingPathComponent("Team", isDirectory: true)
        try FileManager.default.createDirectory(at: duckNested, withIntermediateDirectories: true)
        try Data("placeholder".utf8).write(to: duckRoot.appendingPathComponent("one.duck"))
        try Data("placeholder".utf8).write(to: duckNested.appendingPathComponent("two.duck"))
        try Data("ignore".utf8).write(to: duckRoot.appendingPathComponent("notes.txt"))

        // Create ~/.ssh/config
        let sshDir = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        let sshURL = sshDir.appendingPathComponent("config")
        try Data("Host prod\n  HostName prod.example.com\n".utf8).write(to: sshURL)

        let detected = ServerBookmarkImporter.detectInstalledBookmarkSources(homeDirectory: fakeHome)
        #expect(detected.count == 3)

        let fz = try #require(detected.first(where: { $0.format == .fileZilla }))
        #expect(fz.url == fzURL.standardizedFileURL)
        #expect(fz.displayPath == "~/.config/filezilla/sitemanager.xml")

        let duck = try #require(detected.first(where: { $0.format == .cyberduck }))
        #expect(duck.url == duckRoot.standardizedFileURL)
        #expect(duck.displayPath == "~/Library/Application Support/Cyberduck/Bookmarks")
        #expect(duck.estimatedItemCount == 2)

        let ssh = try #require(detected.first(where: { $0.format == .sshConfig }))
        #expect(ssh.url == sshURL.standardizedFileURL)
        #expect(ssh.displayPath == "~/.ssh/config")

        // Empty Cyberduck directory without .duck files should be skipped
        let emptyDuckHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-detect-empty-duck-\(UUID().uuidString)", isDirectory: true)
        let emptyDuckDir = emptyDuckHome.appendingPathComponent("Library/Application Support/Cyberduck/Bookmarks", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDuckDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDuckHome) }
        #expect(ServerBookmarkImporter.detectInstalledBookmarkSources(homeDirectory: emptyDuckHome).isEmpty)
    }

    // MARK: - 10. Command Palette Indexing & MainWindowController Routing

    @Test("CommandPaletteView indexes all 5 ServerProtocolKind cases with protocol, host, and group subtitles and exposes Import Server Bookmarks")
    @MainActor
    func commandPaletteSavedServerCommandsAllProtocolsAndSubtitles() throws {
        let webdav = ServerConnectionConfig(
            name: "Docs DAV",
            kind: .webdav,
            host: "dav.example.com",
            port: 443,
            username: "alice",
            groupPath: ["Work", "Docs"]
        )
        let sftp = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            port: 2222,
            username: "deploy",
            groupPath: ["Production", "EU"]
        )
        let ssh = ServerConnectionConfig(
            name: "Bastion SSH",
            kind: .ssh,
            host: "bastion.example.com",
            port: 22,
            username: "ops",
            groupPath: ["Infra"]
        )
        let smb = ServerConnectionConfig(
            name: "Office NAS",
            kind: .smb,
            host: "nas.local",
            port: 445,
            username: "media",
            groupPath: ["Studio"]
        )
        let ftp = ServerConnectionConfig(
            name: "Legacy FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "pub",
            groupPath: ["Archive"]
        )

        let commands = CommandPaletteView.savedServerCommands(for: [webdav, sftp, ssh, smb, ftp])

        // WebDAV, SMB, FTP => 1 browse command each; SFTP => 1 browse + 1 SSH; SSH => 1 SSH only => 6 total
        #expect(commands.count == 6)

        func command(forAction action: String) -> CommandPaletteView.Command? {
            commands.first(where: {
                if case .action(let key) = $0.payload {
                    return key == action
                }
                return false
            })
        }

        let davCmd = try #require(command(forAction: "connectSavedServer:\(webdav.id.uuidString)"))
        #expect(davCmd.subtitle.contains("WebDAV"))
        #expect(davCmd.subtitle.contains("alice@dav.example.com:443"))
        #expect(davCmd.subtitle.contains("Work / Docs"))

        let sftpBrowseCmd = try #require(command(forAction: "connectSavedServer:\(sftp.id.uuidString)"))
        #expect(sftpBrowseCmd.subtitle.contains("SFTP"))
        #expect(sftpBrowseCmd.subtitle.contains("deploy@sftp.example.com:2222"))
        #expect(sftpBrowseCmd.subtitle.contains("Production / EU"))

        let sftpSSHCmd = try #require(command(forAction: "sshSavedServer:\(sftp.id.uuidString)"))
        #expect(sftpSSHCmd.subtitle.contains("SFTP"))
        #expect(sftpSSHCmd.subtitle.contains("Production / EU"))

        #expect(command(forAction: "connectSavedServer:\(ssh.id.uuidString)") == nil)
        let sshCmd = try #require(command(forAction: "sshSavedServer:\(ssh.id.uuidString)"))
        #expect(sshCmd.subtitle.contains("SSH"))
        #expect(sshCmd.subtitle.contains("bastion.example.com:22"))
        #expect(sshCmd.subtitle.contains("Infra"))

        let smbCmd = try #require(command(forAction: "connectSavedServer:\(smb.id.uuidString)"))
        #expect(smbCmd.subtitle.contains("SMB"))
        #expect(smbCmd.subtitle.contains("nas.local:445"))
        #expect(smbCmd.subtitle.contains("Studio"))

        let ftpCmd = try #require(command(forAction: "connectSavedServer:\(ftp.id.uuidString)"))
        #expect(ftpCmd.subtitle.contains("FTP"))
        #expect(ftpCmd.subtitle.contains("ftp.example.com:21"))
        #expect(ftpCmd.subtitle.contains("Archive"))

        // Verify Import Server Bookmarks command appears in CommandPaletteView
        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: "Import Server Bookmarks", activeDirectory: nil)
        defer { palette.dismiss(restoreFocus: false) }
        let importTitle = GotooL10n.text(
            "commandPalette.action.importServerBookmarks.title",
            defaultValue: "Import Server Bookmarks…"
        )
        #expect(palette.filteredTitlesForTesting.contains(importTitle))
    }

    @Test("MainWindowController routes palette importServerBookmarks, connectSavedServer, and sshSavedServer actions")
    @MainActor
    func mainWindowControllerRoutesPaletteBookmarkImportAndSavedServers() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-mwc-palette-route-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let state = AppState(settingsURL: tmpDir.appendingPathComponent("settings.json"), monitorVolumes: false)
        let webdav = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com")
        let sftp = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com")
        let smb = ServerConnectionConfig(name: "SMB", kind: .smb, host: "smb.example.com")
        let ftp = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com")
        let ssh = ServerConnectionConfig(name: "SSH", kind: .ssh, host: "ssh.example.com")
        state.updateSettings { settings in
            settings.savedServers = [webdav, sftp, smb, ftp, ssh]
        }

        let controller = MainWindowController(state: state)
        defer {
            controller.bookmarkImportWindowForTesting?.close()
            controller.close()
        }

        var connectedServerIDs: [UUID] = []
        controller.connectSavedServerOverrideForTesting = { id in
            connectedServerIDs.append(id)
        }

        var openedSSHTargets: [UUID] = []
        controller.embeddedSSHLauncherOverrideForTesting = { target, _ in
            if case .savedServer(let cfg) = target {
                openedSSHTargets.append(cfg.id)
            }
            return true
        }

        // 1. Browse actions route to connectSavedServer(id:) for WebDAV, SFTP, SMB, FTP
        for srv in [webdav, sftp, smb, ftp] {
            controller.executePaletteCommand(
                CommandPaletteView.Command(
                    title: srv.name,
                    subtitle: srv.host,
                    icon: "server.rack",
                    shortcut: "",
                    payload: .action("connectSavedServer:\(srv.id.uuidString)")
                )
            )
        }
        #expect(connectedServerIDs == [webdav.id, sftp.id, smb.id, ftp.id])

        // 2. SSH actions route to openEmbeddedSSHSession(target:) for SSH and SFTP
        for srv in [ssh, sftp] {
            controller.executePaletteCommand(
                CommandPaletteView.Command(
                    title: srv.name,
                    subtitle: srv.host,
                    icon: "terminal",
                    shortcut: "",
                    payload: .action("sshSavedServer:\(srv.id.uuidString)")
                )
            )
        }
        #expect(openedSSHTargets == [ssh.id, sftp.id])

        // 3. Import Server Bookmarks opens BookmarkImportWindowController
        #expect(controller.bookmarkImportWindowForTesting == nil)
        controller.executePaletteCommand(
            CommandPaletteView.Command(
                title: "Import Server Bookmarks…",
                subtitle: "Import",
                icon: "square.and.arrow.down",
                shortcut: "",
                payload: .action("importServerBookmarks")
            )
        )
        #expect(controller.bookmarkImportWindowForTesting != nil)
    }

    // MARK: - 11. Remote Web URL Mapping, Validation & Backward Compatibility

    @Test("Legacy JSON decodes nil webURL/webRootPath and valid Web URL configs round-trip cleanly")
    func legacyAndRoundTripWebURLSerialization() throws {
        let legacyJSON = """
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "name": "Legacy Box",
              "kind": "SFTP",
              "host": "legacy.example.com",
              "port": 22,
              "username": "ops",
              "basePath": "/var/www"
            }
            """
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.webURL == nil)
        #expect(decoded.webRootPath == nil)
        #expect(decoded.hasValidWebURL == false)

        let configured = ServerConnectionConfig(
            name: "CDN Box",
            kind: .sftp,
            host: "cdn.example.com",
            basePath: "/srv/site",
            webURL: "HTTPS://cdn.example.com/static/",
            webRootPath: "/var/www/public/"
        )
        #expect(configured.webURL == "https://cdn.example.com/static/")
        #expect(configured.webRootPath == "/var/www/public")
        #expect(configured.hasValidWebURL == true)

        let data = try JSONEncoder().encode(configured)
        let roundTripped = try JSONDecoder().decode(ServerConnectionConfig.self, from: data)
        #expect(roundTripped.webURL == "https://cdn.example.com/static/")
        #expect(roundTripped.webRootPath == "/var/www/public")
    }

    @Test("normalizedWebURL rejects unsafe schemes and malformed inputs while accepting http/https")
    func webURLNormalizationAndUnsafeSchemeRejection() {
        #expect(ServerConnectionConfig.normalizedWebURL("https://example.com") == "https://example.com")
        #expect(ServerConnectionConfig.normalizedWebURL("  HTTP://localhost:8080/files  ") == "http://localhost:8080/files")
        #expect(ServerConnectionConfig.normalizedWebURL("") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("   ") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("javascript:alert(1)") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("file:///etc/passwd") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("data:text/html,<h1>x</h1>") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("ftp://example.com/pub") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("https://") == nil)
        #expect(ServerConnectionConfig.normalizedWebURL("not a url") == nil)
    }

    @Test("mappedWebURL enforces segment boundaries, encodes special characters, and formats multi-selection batches")
    func webURLPrefixMappingSegmentBoundariesAndEncoding() throws {
        let server = ServerConnectionConfig(
            name: "Web Prod",
            kind: .sftp,
            host: "web.example.com",
            basePath: "/srv/ignored",
            webURL: "https://cdn.example.com/site/",
            webRootPath: "/var/www"
        )

        let fileURL = try #require(
            server.mappedWebURL(forRemotePath: "/var/www/assets/hero image #1?v=2 café.png", isDirectory: false)
        )
        #expect(fileURL.scheme == "https")
        #expect(fileURL.host == "cdn.example.com")
        #expect(fileURL.query == nil)
        #expect(fileURL.fragment == nil)
        #expect(fileURL.absoluteString == "https://cdn.example.com/site/assets/hero%20image%20%231%3Fv=2%20caf%C3%A9.png")

        let dirURL = try #require(server.mappedWebURL(forRemotePath: "/var/www/docs", isDirectory: true))
        #expect(dirURL.absoluteString == "https://cdn.example.com/site/docs/")

        let rootURL = try #require(server.mappedWebURL(forRemotePath: "/var/www", isDirectory: true))
        #expect(rootURL.absoluteString == "https://cdn.example.com/site/")

        // Partial prefix collision and outside-root paths must return nil
        #expect(server.mappedWebURL(forRemotePath: "/var/www-staging/index.html", isDirectory: false) == nil)
        #expect(server.mappedWebURL(forRemotePath: "/etc/passwd", isDirectory: false) == nil)
        #expect(server.mappedWebURL(forRemotePath: "/var/www/../../etc/passwd", isDirectory: false) == nil)

        // Fallback to basePath when webRootPath is nil
        let baseFallback = ServerConnectionConfig(
            name: "Base Fallback",
            kind: .sftp,
            host: "web.example.com",
            basePath: "/srv/public",
            webURL: "https://example.com"
        )
        #expect(
            baseFallback.mappedWebURL(forRemotePath: "/srv/public/index.html", isDirectory: false)?.absoluteString
                == "https://example.com/index.html"
        )
        #expect(baseFallback.mappedWebURL(forRemotePath: "/srv/public-old/index.html", isDirectory: false) == nil)

        // Multi-selection batch formatting via FileService
        let inRoot1 = FileEntry(
            url: URL(string: "sftp://web.example.com/var/www/a.txt")!,
            name: "a.txt",
            isDirectory: false,
            isRemote: true
        )
        let outOfRoot = FileEntry(
            url: URL(string: "sftp://web.example.com/var/www-staging/secret.txt")!,
            name: "secret.txt",
            isDirectory: false,
            isRemote: true
        )
        let inRoot2 = FileEntry(
            url: RemoteLocationURL.make(serverID: server.id, remotePath: "/var/www/dir"),
            name: "dir",
            isDirectory: true,
            isRemote: true
        )
        let batch = FileService.copyWebURLString(for: [inRoot1, outOfRoot, inRoot2], server: server)
        #expect(batch == "https://cdn.example.com/site/a.txt\nhttps://cdn.example.com/site/dir/")
    }

    @Test("Cyberduck, Transmit, and ForkLift importers preserve valid Web URLs and ignore unsafe schemes")
    func bookmarkImportersPreserveAndSanitizeWebURLs() throws {
        let cyberduckValid: [String: Any] = [
            "Protocol": "sftp",
            "Hostname": "duck.example.com",
            "Port": "22",
            "Username": "deploy",
            "Nickname": "Duck Web",
            "Path": "/var/www",
            "Web URL": "https://duck.example.com/public",
        ]
        let cyberduckUnsafe: [String: Any] = [
            "Protocol": "sftp",
            "Hostname": "duck2.example.com",
            "Port": "22",
            "Username": "deploy",
            "Nickname": "Duck Unsafe",
            "Path": "/var/www",
            "Web URL": "javascript:alert(1)",
        ]

        let validData = try PropertyListSerialization.data(fromPropertyList: cyberduckValid, format: .xml, options: 0)
        let validParsed = try ServerBookmarkImporter.parseCyberduckDuck(validData)
        #expect(validParsed.candidates.count == 1)
        #expect(validParsed.candidates[0].config.webURL == "https://duck.example.com/public")

        let unsafeData = try PropertyListSerialization.data(fromPropertyList: cyberduckUnsafe, format: .xml, options: 0)
        let unsafeParsed = try ServerBookmarkImporter.parseCyberduckDuck(unsafeData)
        #expect(unsafeParsed.candidates.count == 1)
        #expect(unsafeParsed.skipped.isEmpty)
        #expect(unsafeParsed.candidates[0].config.webURL == nil)

        let transmitPlist: [String: Any] = [
            "favorites": [
                [
                    "nickname": "Transmit Site",
                    "protocol": "sftp",
                    "server": "tx.example.com",
                    "port": 22,
                    "username": "web",
                    "initialPath": "/var/www",
                    "rootURL": "https://tx.example.com/",
                    "webRootPath": "/var/www/html",
                ],
                [
                    "nickname": "Transmit Unsafe",
                    "protocol": "sftp",
                    "server": "tx2.example.com",
                    "port": 22,
                    "username": "web",
                    "rootURL": "file:///etc/passwd",
                ],
            ]
        ]
        let txData = try PropertyListSerialization.data(fromPropertyList: transmitPlist, format: .xml, options: 0)
        let txParsed = try ServerBookmarkImporter.parseTransmitExport(txData)
        #expect(txParsed.candidates.count == 2)
        #expect(txParsed.candidates[0].config.webURL == "https://tx.example.com/")
        #expect(txParsed.candidates[0].config.webRootPath == "/var/www/html")
        #expect(txParsed.candidates[1].config.webURL == nil)
    }

    @Test("ConnectServerWindowController validates Web URL scheme and persists Web URL fields")
    @MainActor
    func connectServerWebURLValidationAndPersistence() {
        let originalServers = AppState.shared.settings.savedServers
        defer {
            AppState.shared.updateSettings { $0.savedServers = originalServers }
        }
        AppState.shared.updateSettings { $0.savedServers = [] }

        let controller = ConnectServerWindowController()
        controller.selectProtocol(.sftp)
        controller.setNameInputForTesting("Web Host")
        controller.setHostInputForTesting("web.example.com")
        controller.setPathInputForTesting("/var/www")
        controller.setWebURLInputForTesting("javascript:alert(1)")
        controller.triggerSaveServerForTesting()

        #expect(controller.lastValidationError != nil)
        #expect(controller.statusLabel.isHidden == false)
        #expect(AppState.shared.settings.savedServers.isEmpty)

        controller.setWebURLInputForTesting("https://cdn.example.com/files")
        controller.setWebRootPathInputForTesting("/var/www/public")
        controller.triggerSaveServerForTesting()

        #expect(controller.lastValidationError == nil)
        #expect(AppState.shared.settings.savedServers.count == 1)
        #expect(AppState.shared.settings.savedServers[0].webURL == "https://cdn.example.com/files")
        #expect(AppState.shared.settings.savedServers[0].webRootPath == "/var/www/public")

        controller.resetFormFields()
        #expect(controller.currentWebURLInputForTesting.isEmpty)
        #expect(controller.currentWebRootPathInputForTesting.isEmpty)

        controller.selectSavedIndexForTesting(1)
        #expect(controller.currentWebURLInputForTesting == "https://cdn.example.com/files")
        #expect(controller.currentWebRootPathInputForTesting == "/var/www/public")
    }

    @Test("FileContextMenu shows Copy Web URL and Open Web URL only when remote Web URL mapping is available")
    @MainActor
    func remoteContextMenuWebURLVisibilityAndActions() throws {
        let entry = FileEntry(
            url: URL(string: "sftp://web.example.com/var/www/index.html")!,
            name: "index.html",
            isDirectory: false,
            isRemote: true
        )
        let helper = FileContextMenu()
        var actions: [String] = []
        helper.onAction = { action in
            switch action {
            case .copyWebURL:
                actions.append("copyWebURL")
            case .openWebURL:
                actions.append("openWebURL")
            default:
                break
            }
        }

        let copyPathTitle = GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path")
        let copyWebTitle = GotooL10n.text("contextMenu.copyWebURL", defaultValue: "Copy Web URL")
        let openWebTitle = GotooL10n.text("contextMenu.openWebURL", defaultValue: "Open Web URL")

        let menuWithoutMapping = helper.buildMenu(
            for: [entry],
            directory: URL(string: "sftp://web.example.com/var/www"),
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            remoteServerKind: .sftp,
            hasWebURLMapping: false
        )
        let subWithout = try #require(menuWithoutMapping.items.first(where: { $0.title == copyPathTitle })?.submenu)
        #expect(subWithout.items.contains(where: { $0.title == copyWebTitle }) == false)
        #expect(subWithout.items.contains(where: { $0.title == openWebTitle }) == false)

        let menuWithMapping = helper.buildMenu(
            for: [entry],
            directory: URL(string: "sftp://web.example.com/var/www"),
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            remoteServerKind: .sftp,
            hasWebURLMapping: true
        )
        let subWith = try #require(menuWithMapping.items.first(where: { $0.title == copyPathTitle })?.submenu)
        let copyItem = try #require(subWith.items.first(where: { $0.title == copyWebTitle }))
        let openItem = try #require(subWith.items.first(where: { $0.title == openWebTitle }))

        if let target = copyItem.target as? NSObject, let sel = copyItem.action {
            _ = target.perform(sel)
        }
        if let target = openItem.target as? NSObject, let sel = openItem.action {
            _ = target.perform(sel)
        }
        #expect(actions == ["copyWebURL", "openWebURL"])
    }
}
