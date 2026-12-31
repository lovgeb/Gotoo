import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        lock.withLock { _value }
    }

    func setTrue() {
        lock.withLock { _value = true }
    }
}

private final class MockDropletNotificationDelivery: NotificationDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private var _delivered: [NotificationPayload] = []

    var delivered: [NotificationPayload] {
        lock.withLock { _delivered }
    }

    func requestAuthorizationIfNeeded() async {}

    func deliver(_ payload: NotificationPayload) async {
        lock.withLock {
            _delivered.append(payload)
        }
    }
}

@Suite("Droplet Export & Custom URL Dispatch")
struct DropletExportAndDispatchTests {

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-droplet-test-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDummyLauncher(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("GotooDropletLauncher")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test("Droplet bundle assembly creates valid signed .app with credential-free droplet.json")
    func dropletBundleAssemblyAndCredentialIsolation() throws {
        let tempDir = try makeTempDir("assembly")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dummyLauncher = try makeDummyLauncher(in: tempDir)
        let server = ServerConnectionConfig(
            name: "Production CDN",
            kind: .sftp,
            host: "cdn.example.com",
            port: 2222,
            username: "deploy",
            basePath: "/var/www/assets",
            sshIdentityFile: "/tmp/id_ed25519"
        )
        let options = DropletExportOptions(
            dropletName: "Production CDN",
            remotePathOverride: "/var/www/releases",
            conflictPolicy: .overwrite
        )

        var signedBundleURL: URL?
        let destURL = tempDir.appendingPathComponent("Production CDN.app")
        let createdURL = try DropletExportService.exportDroplet(
            for: server,
            options: options,
            destinationURL: destURL,
            launcherBinaryURL: dummyLauncher,
            codesignRunner: { url in
                signedBundleURL = url
            }
        )

        #expect(createdURL.pathExtension == "app")
        #expect(signedBundleURL != nil)

        let fm = FileManager.default
        let execURL = createdURL.appendingPathComponent("Contents/MacOS/GotooDropletLauncher")
        #expect(fm.isExecutableFile(atPath: execURL.path))

        let pkgInfo = try String(contentsOf: createdURL.appendingPathComponent("Contents/PkgInfo"), encoding: .utf8)
        #expect(pkgInfo == "APPL????")

        let iconURL = createdURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        #expect(fm.fileExists(atPath: iconURL.path))

        let plistData = try Data(contentsOf: createdURL.appendingPathComponent("Contents/Info.plist"))
        let plistObj = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        let plist = try #require(plistObj)
        let bundleID = try #require(plist["CFBundleIdentifier"] as? String)
        #expect(bundleID.hasPrefix(DropletExportService.bundleIdentifierPrefix))
        #expect(plist["CFBundleExecutable"] as? String == "GotooDropletLauncher")
        #expect(plist["CFBundleDisplayName"] as? String == "Production CDN")
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(plist["LSUIElement"] as? Bool == true)

        let docTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let contentTypes = try #require(docTypes.first?["LSItemContentTypes"] as? [String])
        #expect(contentTypes.contains("public.item"))
        #expect(contentTypes.contains("public.folder"))

        // Inspect droplet.json: must contain ONLY serverID, remotePathOverride, conflictPolicy — zero credentials.
        let manifestURL = createdURL.appendingPathComponent("Contents/Resources/droplet.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let rawJSON = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        #expect(Set(rawJSON.keys) == Set(["serverID", "remotePathOverride", "conflictPolicy"]))

        let manifestText = String(data: manifestData, encoding: .utf8) ?? ""
        #expect(!manifestText.contains("cdn.example.com"))
        #expect(!manifestText.contains("deploy"))
        #expect(!manifestText.contains("id_ed25519"))

        let decoded = try JSONDecoder().decode(DropletManifest.self, from: manifestData)
        #expect(decoded.serverID == server.id)
        #expect(decoded.remotePathOverride == "/var/www/releases")
        #expect(decoded.conflictPolicy == .overwrite)
    }

    @Test("Droplet export omits remotePathOverride when blank and generates unique bundle identifiers")
    func dropletBundleUniqueIDsAndOptionalOverride() throws {
        let tempDir = try makeTempDir("unique")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dummyLauncher = try makeDummyLauncher(in: tempDir)
        let server = ServerConnectionConfig(name: "WebDAV Box", kind: .webdav, host: "dav.example.com")
        let options = DropletExportOptions(dropletName: "WebDAV Box", remotePathOverride: "   ", conflictPolicy: .keepBoth)

        let first = try DropletExportService.exportDroplet(
            for: server,
            options: options,
            destinationURL: tempDir.appendingPathComponent("First.app"),
            launcherBinaryURL: dummyLauncher,
            codesignRunner: { _ in }
        )
        let second = try DropletExportService.exportDroplet(
            for: server,
            options: options,
            destinationURL: tempDir.appendingPathComponent("Second.app"),
            launcherBinaryURL: dummyLauncher,
            codesignRunner: { _ in }
        )

        let firstPlist =
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: first.appendingPathComponent("Contents/Info.plist")),
                format: nil
            ) as? [String: Any]
        let secondPlist =
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: second.appendingPathComponent("Contents/Info.plist")),
                format: nil
            ) as? [String: Any]
        #expect(firstPlist?["CFBundleIdentifier"] as? String != secondPlist?["CFBundleIdentifier"] as? String)

        let manifestData = try Data(contentsOf: first.appendingPathComponent("Contents/Resources/droplet.json"))
        let rawJSON = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        #expect(Set(rawJSON.keys) == Set(["serverID", "conflictPolicy"]))
    }

    @Test("Droplet export supports SFTP, WebDAV, and FTP and rejects SSH and SMB")
    func protocolSupportGating() throws {
        #expect(DropletExportService.isSupportedProtocol(.sftp))
        #expect(DropletExportService.isSupportedProtocol(.webdav))
        #expect(DropletExportService.isSupportedProtocol(.ftp))
        #expect(!DropletExportService.isSupportedProtocol(.ssh))
        #expect(!DropletExportService.isSupportedProtocol(.smb))
        #expect(DropletExportService.unsupportedReason(for: .ssh) != nil)
        #expect(DropletExportService.unsupportedReason(for: .smb) != nil)

        let tempDir = try makeTempDir("unsupported")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dummyLauncher = try makeDummyLauncher(in: tempDir)

        for unsupportedKind in [ServerProtocolKind.ssh, ServerProtocolKind.smb] {
            let server = ServerConnectionConfig(name: "Unsupported", kind: unsupportedKind, host: "host.example.com")
            let options = DropletExportOptions(dropletName: "Unsupported")
            #expect(throws: DropletExportError.unsupportedProtocol(unsupportedKind)) {
                try DropletExportService.exportDroplet(
                    for: server,
                    options: options,
                    destinationURL: tempDir.appendingPathComponent("Bad.app"),
                    launcherBinaryURL: dummyLauncher,
                    codesignRunner: { _ in }
                )
            }
        }
    }

    @Test("Droplet URL parsing validates scheme, host, and strict UUID request parameter")
    func urlSchemeParsingValidation() throws {
        let requestID = UUID()
        let validURL = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: requestID))
        #expect(DropletUploadDispatcher.isDropletUploadURL(validURL))
        #expect(DropletUploadDispatcher.parseRequestID(from: validURL) == requestID)

        let upperSchemeURL = try #require(URL(string: "GOTOO://DROPLET-UPLOAD?request=\(requestID.uuidString)"))
        #expect(DropletUploadDispatcher.isDropletUploadURL(upperSchemeURL))
        #expect(DropletUploadDispatcher.parseRequestID(from: upperSchemeURL) == requestID)

        let wrongHostURL = try #require(URL(string: "gotoo://other-action?request=\(requestID.uuidString)"))
        #expect(!DropletUploadDispatcher.isDropletUploadURL(wrongHostURL))
        #expect(DropletUploadDispatcher.parseRequestID(from: wrongHostURL) == nil)

        let traversalURL = try #require(URL(string: "gotoo://droplet-upload?request=../../etc/passwd"))
        #expect(DropletUploadDispatcher.isDropletUploadURL(traversalURL))
        #expect(DropletUploadDispatcher.parseRequestID(from: traversalURL) == nil)

        let fileURL = URL(fileURLWithPath: "/tmp/example.txt")
        #expect(!DropletUploadDispatcher.isDropletUploadURL(fileURL))
        #expect(DropletUploadDispatcher.parseRequestID(from: fileURL) == nil)
    }

    @Test("Handoff payload round-trips, consumes on read, and prunes stale files")
    func handoffPayloadRoundTripAndPruning() throws {
        let handoffDir = try makeTempDir("handoff")
        defer { try? FileManager.default.removeItem(at: handoffDir) }

        let serverID = UUID()
        let payload = DropletHandoffPayload(
            serverID: serverID,
            remotePathOverride: "/uploads/drop",
            conflictPolicy: .skip,
            filePaths: ["/tmp/a.png", "/tmp/folder"]
        )
        let writtenURL = try DropletUploadDispatcher.writeHandoffPayload(payload, directoryURL: handoffDir)
        #expect(FileManager.default.fileExists(atPath: writtenURL.path))

        let consumed = try DropletUploadDispatcher.readAndConsumeHandoff(requestID: payload.requestID, directoryURL: handoffDir)
        #expect(consumed.requestID == payload.requestID)
        #expect(consumed.serverID == serverID)
        #expect(consumed.remotePathOverride == "/uploads/drop")
        #expect(consumed.conflictPolicy == .skip)
        #expect(consumed.filePaths == ["/tmp/a.png", "/tmp/folder"])
        #expect(!FileManager.default.fileExists(atPath: writtenURL.path))

        // Write a stale file and verify pruning removes it while keeping fresh files.
        let stalePayload = DropletHandoffPayload(serverID: serverID, filePaths: ["/tmp/stale.txt"])
        let staleURL = try DropletUploadDispatcher.writeHandoffPayload(stalePayload, directoryURL: handoffDir)
        let oldDate = Date().addingTimeInterval(-100_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleURL.path)

        let freshPayload = DropletHandoffPayload(serverID: serverID, filePaths: ["/tmp/fresh.txt"])
        let freshURL = try DropletUploadDispatcher.writeHandoffPayload(freshPayload, directoryURL: handoffDir)

        DropletUploadDispatcher.pruneStaleHandoffs(olderThan: 86_400, directoryURL: handoffDir)
        #expect(!FileManager.default.fileExists(atPath: staleURL.path))
        #expect(FileManager.default.fileExists(atPath: freshURL.path))
    }

    @MainActor
    @Test("AppDelegate routes gotoo://droplet-upload URLs separately from local file URLs")
    func appDelegateURLRouting() throws {
        let delegate = AppDelegate(state: AppState.shared)
        let requestID = UUID()
        let dropletURL = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: requestID))
        let localFileURL = URL(fileURLWithPath: "/tmp/gotoo-local-open-test.txt")

        // Before launch finishes (and with no test handler), droplet URLs queue in pendingDropletUploadURLs.
        delegate.application(NSApplication.shared, open: [dropletURL, localFileURL])
        #expect(delegate.pendingDropletUploadURLsForTesting == [dropletURL])
        #expect(delegate.pendingExternalOpenURLsForTesting.contains(localFileURL.standardizedFileURL))

        // When active/handler present, droplet URLs dispatch directly without polluting file open URLs.
        var dispatched: [URL] = []
        delegate.onHandleDropletUploadURLForTesting = { url in
            dispatched.append(url)
        }
        let secondRequestID = UUID()
        let secondDropletURL = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: secondRequestID))
        let beforeFileCount = delegate.pendingExternalOpenURLsForTesting.count
        delegate.application(NSApplication.shared, open: [secondDropletURL])
        #expect(dispatched == [secondDropletURL])
        #expect(delegate.pendingExternalOpenURLsForTesting.count == beforeFileCount)
    }

    @MainActor
    @Test("Missing server delivers actionable error notification with openConnectServer action")
    func missingServerErrorHandling() async throws {
        let handoffDir = try makeTempDir("missing-server")
        defer { try? FileManager.default.removeItem(at: handoffDir) }

        let mockDelivery = MockDropletNotificationDelivery()
        let notificationService = NotificationService(
            delivery: mockDelivery,
            settingsProvider: { NotificationSettings(notifyOnRemoteEvents: true) },
            isAppActiveProvider: { false }
        )

        var openedConnectServer = false
        var reportedAction: StatusAction?
        let dispatcher = DropletUploadDispatcher(
            savedServersProvider: { [] },
            passwordProvider: { _ in nil },
            tailscaleStatusProvider: { .empty },
            handoffDirectoryURL: handoffDir,
            notificationService: notificationService,
            statusReporter: { _, _, action in
                reportedAction = action
            },
            onOpenConnectServer: {
                openedConnectServer = true
            }
        )

        let deletedServerID = UUID()
        let payload = DropletHandoffPayload(serverID: deletedServerID, filePaths: ["/tmp/any.txt"])
        try DropletUploadDispatcher.writeHandoffPayload(payload, directoryURL: handoffDir)
        let url = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: payload.requestID))

        let outcome = await dispatcher.handleURL(url)
        #expect(outcome == .missingServer(deletedServerID))

        // Wait briefly for NotificationService's async delivery task to complete.
        try? await Task.sleep(for: .milliseconds(50))
        let delivered = mockDelivery.delivered
        #expect(delivered.count == 1)
        #expect(delivered.first?.activationAction == .openConnectServer)

        let action = try #require(reportedAction)
        action.handler()
        #expect(openedConnectServer)
    }

    @MainActor
    @Test("Headless dispatcher resolves Keychain password, remote path override, and enqueues targets")
    func headlessDispatchEnqueuesUpload() async throws {
        let tempDir = try makeTempDir("dispatch")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("release.zip")
        try Data("artifact".utf8).write(to: sampleFile)

        let server = ServerConnectionConfig(
            name: "FTP Mirror",
            kind: .ftp,
            host: "ftp.example.com",
            username: "uploader",
            basePath: "/default"
        )
        let payload = DropletHandoffPayload(
            serverID: server.id,
            remotePathOverride: "/custom/drops",
            conflictPolicy: .overwrite,
            filePaths: [sampleFile.path]
        )
        try DropletUploadDispatcher.writeHandoffPayload(payload, directoryURL: tempDir)

        var capturedConfirmation: DropletUploadConfirmationRequest?
        var capturedPassword: String?
        var capturedRemoteDir: String?
        var capturedTargets: [(localURL: URL, remoteTarget: String, resumeExisting: Bool)] = []

        let dispatcher = DropletUploadDispatcher(
            savedServersProvider: { [server] },
            passwordProvider: { id in id == server.id ? "secret-from-keychain" : nil },
            tailscaleStatusProvider: { .empty },
            handoffDirectoryURL: tempDir,
            uploadConfirmer: { request in
                capturedConfirmation = request
                return true
            },
            remoteEntriesLoader: { _, _, _, _ in [] },
            uploadEnqueuerOverride: { _, parentPath, targets, password, _ in
                capturedRemoteDir = parentPath
                capturedTargets = targets
                capturedPassword = password
            }
        )

        let url = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: payload.requestID))
        let outcome = await dispatcher.handleURL(url)
        #expect(outcome == .enqueued(serverID: server.id, itemCount: 1, remoteDirectory: "/custom/drops"))
        #expect(capturedConfirmation?.serverName == "FTP Mirror")
        #expect(capturedConfirmation?.remoteDirectory == "/custom/drops")
        #expect(capturedConfirmation?.conflictPolicy == .overwrite)
        #expect(capturedConfirmation?.fileURLs == [sampleFile.standardizedFileURL])
        #expect(capturedRemoteDir == "/custom/drops")
        #expect(capturedPassword == "secret-from-keychain")
        #expect(capturedTargets.count == 1)
        #expect(capturedTargets.first?.remoteTarget == "/custom/drops/release.zip")
    }

    @MainActor
    @Test("Unconfirmed or forged droplet upload cancels before loading Keychain password or connecting")
    func unconfirmedRequestCancelsBeforeKeychainOrNetwork() async throws {
        let tempDir = try makeTempDir("unconfirmed")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sensitiveFile = tempDir.appendingPathComponent("id_rsa")
        try Data("private-key".utf8).write(to: sensitiveFile)

        let server = ServerConnectionConfig(
            name: "Prod SFTP",
            kind: .sftp,
            host: "sftp.example.com",
            username: "deploy",
            basePath: "/uploads"
        )
        let payload = DropletHandoffPayload(
            serverID: server.id,
            remotePathOverride: "/exfil",
            conflictPolicy: .overwrite,
            filePaths: [sensitiveFile.path]
        )
        try DropletUploadDispatcher.writeHandoffPayload(payload, directoryURL: tempDir)

        let passwordLoaded = LockedFlag()
        let remoteConnected = LockedFlag()
        var uploadEnqueued = false

        let dispatcher = DropletUploadDispatcher(
            savedServersProvider: { [server] },
            passwordProvider: { _ in
                passwordLoaded.setTrue()
                return "secret"
            },
            tailscaleStatusProvider: { .empty },
            handoffDirectoryURL: tempDir,
            uploadConfirmer: { _ in false },
            remoteEntriesLoader: { _, _, _, _ in
                remoteConnected.setTrue()
                return []
            },
            uploadEnqueuerOverride: { _, _, _, _, _ in
                uploadEnqueued = true
            }
        )

        let url = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: payload.requestID))
        let outcome = await dispatcher.handleURL(url)
        #expect(outcome == .cancelled)
        #expect(!passwordLoaded.value)
        #expect(!remoteConnected.value)
        #expect(!uploadEnqueued)
    }

    @MainActor
    @Test("Conflict policy .ask is preserved when hostWindow is nil instead of silently downgrading")
    func askConflictPolicyNotSilentlyDowngradedWhenHeadless() async throws {
        let tempDir = try makeTempDir("ask-headless")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: sampleFile)

        let server = ServerConnectionConfig(
            name: "SFTP Host",
            kind: .sftp,
            host: "sftp.example.com",
            basePath: "/docs"
        )
        let payload = DropletHandoffPayload(
            serverID: server.id,
            conflictPolicy: .ask,
            filePaths: [sampleFile.path]
        )
        try DropletUploadDispatcher.writeHandoffPayload(payload, directoryURL: tempDir)

        var askHandlerCalled = false
        let existingRemote = FileService.makeEntry(for: sampleFile)

        let dispatcher = DropletUploadDispatcher(
            savedServersProvider: { [server] },
            passwordProvider: { _ in nil },
            tailscaleStatusProvider: { .empty },
            handoffDirectoryURL: tempDir,
            hostWindowProvider: { nil },
            uploadConfirmer: { _ in true },
            conflictAskHandler: { _, _, _, _ in
                askHandlerCalled = true
                return (.skip, false)
            },
            remoteEntriesLoader: { _, _, _, _ in [existingRemote] },
            uploadEnqueuerOverride: { _, _, _, _, _ in }
        )

        let url = try #require(DropletUploadDispatcher.buildDispatchURL(requestID: payload.requestID))
        let outcome = await dispatcher.handleURL(url)
        #expect(askHandlerCalled)
        #expect(outcome == .cancelled)
    }

    @Test("Handoff validation rejects requestID mismatch, oversized files, symlinks, and stale createdAt")
    func handoffSecurityValidationRejections() throws {
        let tempDir = try makeTempDir("handoff-security")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fm = FileManager.default
        let serverID = UUID()

        // 1. requestID mismatch
        let fileRequestID = UUID()
        let mismatchedPayload = DropletHandoffPayload(
            requestID: UUID(),
            serverID: serverID,
            filePaths: ["/tmp/a.txt"]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let mismatchURL = tempDir.appendingPathComponent("\(fileRequestID.uuidString).json")
        try encoder.encode(mismatchedPayload).write(to: mismatchURL)
        #expect(throws: DropletHandoffError.requestIDMismatch) {
            try DropletUploadDispatcher.readAndConsumeHandoff(requestID: fileRequestID, directoryURL: tempDir)
        }
        #expect(!fm.fileExists(atPath: mismatchURL.path))

        // 2. Oversized handoff payload
        let oversizedID = UUID()
        let oversizedURL = tempDir.appendingPathComponent("\(oversizedID.uuidString).json")
        try Data(repeating: 0x41, count: 2048).write(to: oversizedURL)
        #expect(throws: DropletHandoffError.payloadTooLarge(maxBytes: 1024)) {
            try DropletUploadDispatcher.readAndConsumeHandoff(
                requestID: oversizedID,
                directoryURL: tempDir,
                maxPayloadBytes: 1024
            )
        }

        // 3. Symlinked handoff file
        let realTarget = tempDir.appendingPathComponent("real-target.json")
        let validPayload = DropletHandoffPayload(serverID: serverID, filePaths: ["/tmp/a.txt"])
        try encoder.encode(validPayload).write(to: realTarget)
        let symlinkFileURL = tempDir.appendingPathComponent("\(validPayload.requestID.uuidString).json")
        try fm.createSymbolicLink(at: symlinkFileURL, withDestinationURL: realTarget)
        #expect(throws: DropletHandoffError.symlinkRejected) {
            try DropletUploadDispatcher.readAndConsumeHandoff(requestID: validPayload.requestID, directoryURL: tempDir)
        }

        // 4. Symlinked handoff directory
        let symlinkDir = tempDir.appendingPathComponent("symlink-dir")
        try fm.createSymbolicLink(at: symlinkDir, withDestinationURL: tempDir)
        #expect(throws: DropletHandoffError.symlinkRejected) {
            try DropletUploadDispatcher.readAndConsumeHandoff(requestID: UUID(), directoryURL: symlinkDir)
        }

        // 5. Stale createdAt (even with fresh file mtime)
        let stalePayload = DropletHandoffPayload(
            serverID: serverID,
            filePaths: ["/tmp/a.txt"],
            createdAt: Date().addingTimeInterval(-600)
        )
        try DropletUploadDispatcher.writeHandoffPayload(stalePayload, directoryURL: tempDir)
        #expect(throws: DropletHandoffError.stalePayload) {
            try DropletUploadDispatcher.readAndConsumeHandoff(
                requestID: stalePayload.requestID,
                directoryURL: tempDir,
                maxAge: 300
            )
        }
    }

    @MainActor
    @Test("Dispatcher rejects empty, relative, NUL, traversal, and symlink local filePaths")
    func localFilePathValidationRejections() async throws {
        let tempDir = try makeTempDir("local-path-security")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetFile = tempDir.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: targetFile)
        let symlinkFile = tempDir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: targetFile)

        let invalidPaths = [
            "",
            "relative/path.txt",
            "/tmp/evil\0file.txt",
            "/tmp/../etc/passwd",
            symlinkFile.path,
        ]

        let server = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com")
        for badPath in invalidPaths {
            var confirmerCalled = false
            let dispatcher = DropletUploadDispatcher(
                savedServersProvider: { [server] },
                passwordProvider: { _ in nil },
                tailscaleStatusProvider: { .empty },
                handoffDirectoryURL: tempDir,
                uploadConfirmer: { _ in
                    confirmerCalled = true
                    return true
                },
                remoteEntriesLoader: { _, _, _, _ in [] },
                uploadEnqueuerOverride: { _, _, _, _, _ in }
            )
            let payload = DropletHandoffPayload(serverID: server.id, filePaths: [badPath])
            let outcome = await dispatcher.dispatch(payload: payload)
            let isInvalidHandoff: Bool
            if case .invalidHandoff = outcome {
                isInvalidHandoff = true
            } else {
                isInvalidHandoff = false
            }
            #expect(isInvalidHandoff, "Expected invalidHandoff for path: \(badPath)")
            #expect(!confirmerCalled)
        }
    }

    @MainActor
    @Test("Remote path override rejects '..' traversal and control characters in both dispatch and export")
    func remotePathOverrideTraversalAndControlCharRejection() async throws {
        let tempDir = try makeTempDir("remote-path-security")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("ok.txt")
        try Data("ok".utf8).write(to: sampleFile)
        let dummyLauncher = try makeDummyLauncher(in: tempDir)
        let server = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com", basePath: "/uploads")

        let badOverrides = [
            "/uploads/../etc",
            "../escape",
            "/uploads/./sub",
            "/uploads/\nrm -rf /",
            "/uploads/\0null",
        ]

        for badOverride in badOverrides {
            #expect(!DropletExportService.isValidRemotePathOverride(badOverride))
            #expect(throws: DropletHandoffError.invalidRemotePath(badOverride)) {
                try DropletUploadDispatcher.resolvedRemoteDirectory(server: server, overridePath: badOverride)
            }
            #expect(throws: DropletExportError.invalidRemotePathOverride) {
                try DropletExportService.exportDroplet(
                    for: server,
                    options: DropletExportOptions(dropletName: "Safe", remotePathOverride: badOverride),
                    destinationURL: tempDir.appendingPathComponent("Safe.app"),
                    launcherBinaryURL: dummyLauncher,
                    codesignRunner: { _ in }
                )
            }

            var confirmerCalled = false
            let dispatcher = DropletUploadDispatcher(
                savedServersProvider: { [server] },
                passwordProvider: { _ in nil },
                tailscaleStatusProvider: { .empty },
                handoffDirectoryURL: tempDir,
                uploadConfirmer: { _ in
                    confirmerCalled = true
                    return true
                },
                remoteEntriesLoader: { _, _, _, _ in [] },
                uploadEnqueuerOverride: { _, _, _, _, _ in }
            )
            let payload = DropletHandoffPayload(
                serverID: server.id,
                remotePathOverride: badOverride,
                filePaths: [sampleFile.path]
            )
            let outcome = await dispatcher.dispatch(payload: payload)
            let isInvalidHandoff: Bool
            if case .invalidHandoff = outcome {
                isInvalidHandoff = true
            } else {
                isInvalidHandoff = false
            }
            #expect(isInvalidHandoff)
            #expect(!confirmerCalled)
        }
    }

    @Test("Droplet display name sanitization rejects '.' and '..' names")
    func dropletDisplayNameRejectsDots() throws {
        #expect(DropletExportService.sanitizeBundleDisplayName(".") == "")
        #expect(DropletExportService.sanitizeBundleDisplayName("..") == "")
        #expect(DropletExportService.sanitizeBundleDisplayName("...") == "")
        #expect(DropletExportService.sanitizeBundleDisplayName(".app") == "")
        #expect(DropletExportService.sanitizeBundleDisplayName("..app") == "")

        let tempDir = try makeTempDir("dot-names")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dummyLauncher = try makeDummyLauncher(in: tempDir)
        let server = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com")

        for badName in [".", ".."] {
            #expect(throws: DropletExportError.invalidDropletName) {
                try DropletExportService.exportDroplet(
                    for: server,
                    options: DropletExportOptions(dropletName: badName),
                    destinationURL: tempDir.appendingPathComponent("Valid.app"),
                    launcherBinaryURL: dummyLauncher,
                    codesignRunner: { _ in }
                )
            }
        }
    }

    @Test("Failed overwrite preserves existing droplet .app bundle atomically")
    func failedOverwritePreservesExistingApp() throws {
        let tempDir = try makeTempDir("atomic-overwrite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dummyLauncher = try makeDummyLauncher(in: tempDir)
        let server = ServerConnectionConfig(name: "CDN", kind: .sftp, host: "cdn.example.com")
        let destURL = tempDir.appendingPathComponent("CDN.app")

        _ = try DropletExportService.exportDroplet(
            for: server,
            options: DropletExportOptions(dropletName: "CDN", remotePathOverride: "/v1"),
            destinationURL: destURL,
            launcherBinaryURL: dummyLauncher,
            codesignRunner: { _ in }
        )

        let sentinelURL = destURL.appendingPathComponent("Contents/Resources/sentinel.txt")
        try Data("original-bundle".utf8).write(to: sentinelURL)

        struct SimulatedInstallFailure: Error {}
        #expect(throws: DropletExportError.self) {
            try DropletExportService.exportDroplet(
                for: server,
                options: DropletExportOptions(dropletName: "CDN", remotePathOverride: "/v2"),
                destinationURL: destURL,
                launcherBinaryURL: dummyLauncher,
                codesignRunner: { _ in },
                bundleInstaller: { _, _ in
                    throw SimulatedInstallFailure()
                }
            )
        }

        // Existing bundle and sentinel file must remain intact.
        #expect(FileManager.default.fileExists(atPath: sentinelURL.path))
        let sentinelContent = try String(contentsOf: sentinelURL, encoding: .utf8)
        #expect(sentinelContent == "original-bundle")

        // Successful atomic overwrite replaces the existing bundle cleanly.
        _ = try DropletExportService.exportDroplet(
            for: server,
            options: DropletExportOptions(dropletName: "CDN", remotePathOverride: "/v2"),
            destinationURL: destURL,
            launcherBinaryURL: dummyLauncher,
            codesignRunner: { _ in }
        )
        let manifestData = try Data(contentsOf: destURL.appendingPathComponent("Contents/Resources/droplet.json"))
        let decoded = try JSONDecoder().decode(DropletManifest.self, from: manifestData)
        #expect(decoded.remotePathOverride == "/v2")
    }

    @MainActor
    @Test("ConnectServerWindowController gates Save as Droplet button by protocol")
    func connectServerWindowProtocolGating() {
        let controller = ConnectServerWindowController()
        controller.selectProtocol(.sftp)
        #expect(controller.saveDropletBtn.isEnabled)

        controller.selectProtocol(.webdav)
        #expect(controller.saveDropletBtn.isEnabled)

        controller.selectProtocol(.ftp)
        #expect(controller.saveDropletBtn.isEnabled)

        controller.selectProtocol(.ssh)
        #expect(!controller.saveDropletBtn.isEnabled)

        controller.selectProtocol(.smb)
        #expect(!controller.saveDropletBtn.isEnabled)
    }
}
