import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Clipboard Payload and Multi-Backend Paste Routing Tests")
struct ClipboardPasteRoutingTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-paste-routing-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 8, height: 8)).fill()
        image.unlockFocus()
        return image
    }

    // MARK: - 1. ClipboardService Payload Resolution Priority

    @MainActor
    @Test("ClipboardService resolves file URLs before image data and plain UTF-8 text")
    func clipboardPayloadPriority() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let service = ClipboardService(pasteboard: pb)

        // Empty pasteboard
        pb.clearContents()
        #expect(service.readPayload() == .empty)
        #expect(service.hasPasteableContent == false)
        #expect(service.hasItems == false)

        // Empty string is treated as empty
        pb.clearContents()
        pb.setString("", forType: .string)
        #expect(service.readPayload() == .empty)
        #expect(service.hasPasteableContent == false)

        // Plain UTF-8 text
        pb.clearContents()
        pb.setString("Hello Gotoo 剪贴板", forType: .string)
        #expect(service.readPayload() == .plainText("Hello Gotoo 剪贴板"))
        #expect(service.hasPasteableContent == true)
        #expect(service.hasItems == false)

        // Image takes priority over plain text
        let image = makeTestImage()
        let expectedPNG = try #require(ClipboardService.pngData(from: image))
        pb.clearContents()
        pb.setData(expectedPNG, forType: .png)
        pb.setString("fallback text", forType: .string)
        if case .imagePNG(let pngData) = service.readPayload() {
            #expect(pngData.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        } else {
            Issue.record("Expected .imagePNG payload when pasteboard has PNG data and text")
        }
        #expect(service.hasPasteableContent == true)

        // File URL takes priority over image and text
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("sample".utf8).write(to: fileURL)

        pb.clearContents()
        pb.writeObjects([fileURL as NSURL])
        pb.setData(expectedPNG, forType: .png)
        pb.setString("ignored text", forType: .string)
        if case .urls(let urls) = service.readPayload() {
            #expect(urls.map { $0.standardizedFileURL.path } == [fileURL.standardizedFileURL.path])
        } else {
            Issue.record("Expected .urls payload when pasteboard has file URL, image, and text")
        }
        #expect(service.hasPasteableContent == true)
        #expect(service.hasItems == true)
    }

    @MainActor
    @Test("ClipboardService preserves distinct RemoteLocationURL and CloudLocationURL identities in cut mode")
    func clipboardRemoteAndCloudCutIdentities() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let service = ClipboardService(pasteboard: pb)
        let srvID = UUID()
        let remoteA = RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/a.txt")
        let remoteB = RemoteLocationURL.make(serverID: srvID, remotePath: "/srv/b.txt")

        service.cut([remoteA, remoteB])
        #expect(service.mode == .cut)
        #expect(service.hasPasteableContent == true)
        #expect(service.readPayload() == .urls([remoteA, remoteB]))
        #expect(service.activeCutPaths.count == 2)
        #expect(service.activeCutPaths.contains(remoteA.absoluteString))
        #expect(service.activeCutPaths.contains(remoteB.absoluteString))
    }

    // MARK: - 2. PasteRoutingService Multi-Backend Routing

    @Test("PasteRoutingService routes local, remote, cloud, archive, and media payloads accurately")
    func pasteRoutingAcrossBackends() {
        let srvA = UUID()
        let srvB = UUID()
        let cloudA = UUID()
        let cloudB = UUID()
        let localDir = URL(fileURLWithPath: "/tmp/local-dest", isDirectory: true)
        let localFile = URL(fileURLWithPath: "/tmp/local-src/report.pdf")
        let remoteAFile = RemoteLocationURL.make(serverID: srvA, remotePath: "/data/a.txt")
        let remoteBFile = RemoteLocationURL.make(serverID: srvB, remotePath: "/data/b.txt")
        let cloudAFile = CloudLocationURL.make(provider: .googleDrive, accountID: cloudA, remoteID: "file-1")
        let cloudBFile = CloudLocationURL.make(provider: .googleDrive, accountID: cloudB, remoteID: "file-2")
        let archiveURL = URL(fileURLWithPath: "/tmp/sample.zip")

        // Archive destination is always read-only blocked
        #expect(
            PasteRoutingService.plan(
                payload: .urls([localFile]),
                destination: .archive(archiveURL: archiveURL, internalPath: ""),
                mode: .copy
            ) == .blocked(.readOnlyArchive)
        )
        #expect(
            PasteRoutingService.plan(
                payload: .plainText("hello"),
                destination: .archive(archiveURL: archiveURL, internalPath: "sub"),
                mode: .copy
            ) == .blocked(.readOnlyArchive)
        )

        // Unsupported remote protocol (SMB) is blocked
        #expect(
            PasteRoutingService.plan(
                payload: .urls([localFile]),
                destination: .remote(serverID: srvA, kind: .smb, remotePath: "/share"),
                mode: .copy
            ) == .blocked(.unsupportedRemoteProtocol(.smb))
        )

        // Local -> SFTP/WebDAV/FTP upload
        for kind in [ServerProtocolKind.sftp, .webdav, .ftp] {
            let plan = PasteRoutingService.plan(
                payload: .urls([localFile]),
                destination: .remote(serverID: srvA, kind: kind, remotePath: "/uploads"),
                mode: .cut
            )
            #expect(
                plan
                    == .execute([
                        .uploadLocalToRemote(
                            urls: [localFile],
                            serverID: srvA,
                            remotePath: "/uploads",
                            deleteSourceOnSuccess: true
                        ),
                    ])
            )
        }

        // Remote -> Local download (copy vs cut)
        let remoteSourceA = RemotePasteSource(url: remoteAFile, serverID: srvA, remotePath: "/data/a.txt")
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteAFile]),
                destination: .local(directory: localDir),
                mode: .copy
            )
                == .execute([
                    .downloadRemoteToLocal(sources: [remoteSourceA], destination: localDir, deleteSourceOnSuccess: false),
                ])
        )
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteAFile]),
                destination: .local(directory: localDir),
                mode: .cut
            )
                == .execute([
                    .downloadRemoteToLocal(sources: [remoteSourceA], destination: localDir, deleteSourceOnSuccess: true),
                ])
        )

        // Same-server remote cut -> direct move; same-server copy -> staged copy
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteAFile]),
                destination: .remote(serverID: srvA, kind: .sftp, remotePath: "/target"),
                mode: .cut
            )
                == .execute([
                    .moveSameServerRemote(sources: [remoteSourceA], serverID: srvA, destinationRemotePath: "/target"),
                ])
        )
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteAFile]),
                destination: .remote(serverID: srvA, kind: .webdav, remotePath: "/target"),
                mode: .copy
            )
                == .execute([
                    .stagedCopyRemoteToRemote(
                        sources: [remoteSourceA],
                        destinationServerID: srvA,
                        destinationRemotePath: "/target",
                        deleteSourceOnSuccess: false
                    ),
                ])
        )

        // Cross-server remote cut -> staged transfer with deleteSourceOnSuccess
        let remoteSourceB = RemotePasteSource(url: remoteBFile, serverID: srvB, remotePath: "/data/b.txt")
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteBFile]),
                destination: .remote(serverID: srvA, kind: .ftp, remotePath: "/incoming"),
                mode: .cut
            )
                == .execute([
                    .stagedCopyRemoteToRemote(
                        sources: [remoteSourceB],
                        destinationServerID: srvA,
                        destinationRemotePath: "/incoming",
                        deleteSourceOnSuccess: true
                    ),
                ])
        )

        // Cloud -> same-account cloud copy and move
        #expect(
            PasteRoutingService.plan(
                payload: .urls([cloudAFile]),
                destination: .cloud(accountID: cloudA, folderID: "folder-2"),
                mode: .copy
            )
                == .execute([
                    .copySameAccountCloud(urls: [cloudAFile], accountID: cloudA, folderID: "folder-2"),
                ])
        )
        #expect(
            PasteRoutingService.plan(
                payload: .urls([cloudAFile]),
                destination: .cloud(accountID: cloudA, folderID: "folder-2"),
                mode: .cut
            )
                == .execute([
                    .moveSameAccountCloud(urls: [cloudAFile], accountID: cloudA, folderID: "folder-2"),
                ])
        )

        // Cross-account cloud & cross-backend remote <-> cloud
        let cloudSourceB = CloudPasteSource(url: cloudBFile, provider: .googleDrive, accountID: cloudB, remoteID: "file-2")
        #expect(
            PasteRoutingService.plan(
                payload: .urls([cloudBFile]),
                destination: .cloud(accountID: cloudA, folderID: "folder-2"),
                mode: .copy
            )
                == .execute([
                    .stagedCloudToCloud(
                        sources: [cloudSourceB],
                        destinationAccountID: cloudA,
                        destinationFolderID: "folder-2",
                        deleteSourceOnSuccess: false
                    ),
                ])
        )
        #expect(
            PasteRoutingService.plan(
                payload: .urls([remoteAFile]),
                destination: .cloud(accountID: cloudA, folderID: "folder-2"),
                mode: .copy
            )
                == .execute([
                    .stagedRemoteToCloud(
                        sources: [remoteSourceA],
                        destinationAccountID: cloudA,
                        destinationFolderID: "folder-2",
                        deleteSourceOnSuccess: false
                    ),
                ])
        )

        // Clipboard image & text media routing across local, remote, and cloud
        let textPayload = ClipboardPayload.plainText("snippet")
        #expect(
            PasteRoutingService.plan(payload: textPayload, destination: .local(directory: localDir), mode: .copy)
                == .execute([.materializeMediaToLocal(payload: textPayload, destination: localDir)])
        )
        #expect(
            PasteRoutingService.plan(
                payload: textPayload,
                destination: .remote(serverID: srvA, kind: .sftp, remotePath: "/notes"),
                mode: .copy
            )
                == .execute([.materializeAndUploadMediaToRemote(payload: textPayload, serverID: srvA, remotePath: "/notes")])
        )
        #expect(
            PasteRoutingService.plan(
                payload: textPayload,
                destination: .cloud(accountID: cloudA, folderID: "root"),
                mode: .copy
            )
                == .execute([.materializeAndUploadMediaToCloud(payload: textPayload, accountID: cloudA, folderID: "root")])
        )
    }

    // MARK: - 3. Clipboard Media Materialization & Collision Safety

    @Test("PasteRoutingService materializes PNG and UTF-8 text files with collision-safe unique names")
    func materializeMediaCollisionSafety() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let firstPNG = try PasteRoutingService.materializeMedia(.imagePNG(pngBytes), in: dir, date: fixedDate).get()
        let secondPNG = try PasteRoutingService.materializeMedia(.imagePNG(pngBytes), in: dir, date: fixedDate).get()
        #expect(firstPNG.pathExtension == "png")
        #expect(secondPNG.pathExtension == "png")
        #expect(firstPNG != secondPNG)
        #expect(try Data(contentsOf: firstPNG) == pngBytes)
        #expect(try Data(contentsOf: secondPNG) == pngBytes)

        let firstTXT = try PasteRoutingService.materializeMedia(.plainText("line 1\n你好"), in: dir, date: fixedDate).get()
        let secondTXT = try PasteRoutingService.materializeMedia(.plainText("line 2"), in: dir, date: fixedDate).get()
        #expect(firstTXT.pathExtension == "txt")
        #expect(secondTXT.pathExtension == "txt")
        #expect(firstTXT != secondTXT)
        #expect(try String(contentsOf: firstTXT, encoding: .utf8) == "line 1\n你好")
        #expect(try String(contentsOf: secondTXT, encoding: .utf8) == "line 2")
    }

    // MARK: - 4. Temporary Staging Cleanup

    @Test("PasteRoutingService cleans up temporary staging directory on both success and thrown error")
    func temporaryStagingCleanup() async throws {
        struct SimulatedError: Error {}

        var capturedSuccessDir: URL?
        let result = try await PasteRoutingService.withTemporaryStagingDirectory(prefix: "GotooTestStage") { dir in
            capturedSuccessDir = dir
            let file = dir.appendingPathComponent("temp.bin")
            try Data("payload".utf8).write(to: file)
            #expect(FileManager.default.fileExists(atPath: file.path))
            return "ok"
        }
        #expect(result == "ok")
        let successDir = try #require(capturedSuccessDir)
        #expect(!FileManager.default.fileExists(atPath: successDir.path))

        var capturedErrorDir: URL?
        do {
            _ = try await PasteRoutingService.withTemporaryStagingDirectory(prefix: "GotooTestStageErr") { dir in
                capturedErrorDir = dir
                let file = dir.appendingPathComponent("temp.bin")
                try Data("payload".utf8).write(to: file)
                throw SimulatedError()
            }
            Issue.record("Expected SimulatedError to be thrown")
        } catch is SimulatedError {
            let errorDir = try #require(capturedErrorDir)
            #expect(!FileManager.default.fileExists(atPath: errorDir.path))
        }
    }

    // MARK: - 5. Cut-on-Failure Safety

    @MainActor
    @Test("Cut state is preserved on failure, cancellation, or mismatched selection and consumed only on full success")
    func cutOnFailureSafety() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let service = ClipboardService(pasteboard: pb)
        let srvID = UUID()
        let remoteA = RemoteLocationURL.make(serverID: srvID, remotePath: "/a.txt")
        let remoteB = RemoteLocationURL.make(serverID: srvID, remotePath: "/b.txt")
        service.cut([remoteA, remoteB])
        let expected = service.activeCutPaths

        // Partial failure -> must NOT consume cut
        #expect(
            PasteRoutingService.shouldConsumeCut(
                completedCount: 1,
                totalCount: 2,
                failedCount: 1,
                wasCancelled: false,
                expectedCutPaths: expected,
                currentCutPaths: service.activeCutPaths
            ) == false
        )

        // Cancelled -> must NOT consume cut
        #expect(
            PasteRoutingService.shouldConsumeCut(
                completedCount: 2,
                totalCount: 2,
                failedCount: 0,
                wasCancelled: true,
                expectedCutPaths: expected,
                currentCutPaths: service.activeCutPaths
            ) == false
        )

        // Changed cut paths -> must NOT consume cut
        #expect(
            PasteRoutingService.shouldConsumeCut(
                completedCount: 2,
                totalCount: 2,
                failedCount: 0,
                wasCancelled: false,
                expectedCutPaths: expected,
                currentCutPaths: ["different"]
            ) == false
        )

        // Full success with matching cut paths -> consumes cut cleanly
        let shouldConsume = PasteRoutingService.shouldConsumeCut(
            completedCount: 2,
            totalCount: 2,
            failedCount: 0,
            wasCancelled: false,
            expectedCutPaths: expected,
            currentCutPaths: service.activeCutPaths
        )
        #expect(shouldConsume == true)
        if shouldConsume {
            service.consumeCut()
        }
        #expect(service.mode == .copy)
        #expect(service.activeCutPaths.isEmpty)
    }

    // MARK: - 6. Remote and Cloud Context Menu Copy/Cut/Paste & Shortcuts

    @MainActor
    @Test("FileContextMenu exposes Copy, Cut, and Paste with active shortcuts in remote and cloud menus")
    func remoteAndCloudContextMenuClipboardActions() throws {
        let menuBuilder = FileContextMenu()
        let copyTitle = GotooL10n.text("contextMenu.copy", defaultValue: "Copy")
        let cutTitle = GotooL10n.text("contextMenu.cut", defaultValue: "Cut")
        let pasteTitle = GotooL10n.text("contextMenu.paste", defaultValue: "Paste")
        let expectedCopyKey = AppState.shared.binding(for: .copy)
        let expectedCutKey = AppState.shared.binding(for: .cut)
        let expectedPasteKey = AppState.shared.binding(for: .paste)

        // Remote item menu with clipboard content
        let srvID = UUID()
        let remoteEntry = FileEntry(
            url: RemoteLocationURL.make(serverID: srvID, remotePath: "/notes.txt"),
            name: "notes.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteItemMenu = menuBuilder.buildMenu(
            for: [remoteEntry],
            directory: nil,
            hasClipboard: true,
            hasOtherPane: false,
            isRemoteDirectory: true,
            isCloudDirectory: false
        )
        let remoteCopy = try #require(remoteItemMenu.items.first(where: { $0.title == copyTitle }))
        let remoteCut = try #require(remoteItemMenu.items.first(where: { $0.title == cutTitle }))
        let remotePaste = try #require(remoteItemMenu.items.first(where: { $0.title == pasteTitle }))
        #expect(remoteCopy.isEnabled == true)
        #expect(remoteCut.isEnabled == true)
        #expect(remotePaste.isEnabled == true)
        #expect(remoteCopy.keyEquivalent == expectedCopyKey.keyEquivalent)
        #expect(remoteCut.keyEquivalent == expectedCutKey.keyEquivalent)
        #expect(remotePaste.keyEquivalent == expectedPasteKey.keyEquivalent)

        // Remote blank-area menu disables Paste when clipboard is empty, enables when non-empty
        let remoteBlankEmpty = menuBuilder.buildMenu(
            for: [],
            directory: nil,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            isCloudDirectory: false
        )
        let remoteBlankPasteDisabled = try #require(remoteBlankEmpty.items.first(where: { $0.title == pasteTitle }))
        #expect(remoteBlankPasteDisabled.isEnabled == false)

        // Cloud item menu with clipboard content
        let cloudID = UUID()
        let cloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "doc-1"),
            name: "Specs.pdf",
            isDirectory: false,
            isRemote: true,
            remoteID: "doc-1"
        )
        let cloudItemMenu = menuBuilder.buildMenu(
            for: [cloudEntry],
            directory: CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "root"),
            hasClipboard: true,
            hasOtherPane: false,
            isRemoteDirectory: false,
            isCloudDirectory: true
        )
        let cloudCopy = try #require(cloudItemMenu.items.first(where: { $0.title == copyTitle }))
        let cloudCut = try #require(cloudItemMenu.items.first(where: { $0.title == cutTitle }))
        let cloudPaste = try #require(cloudItemMenu.items.first(where: { $0.title == pasteTitle }))
        #expect(cloudCopy.isEnabled == true)
        #expect(cloudCut.isEnabled == true)
        #expect(cloudPaste.isEnabled == true)
        #expect(cloudCopy.keyEquivalent == expectedCopyKey.keyEquivalent)
        #expect(cloudCut.keyEquivalent == expectedCutKey.keyEquivalent)
        #expect(cloudPaste.keyEquivalent == expectedPasteKey.keyEquivalent)

        // Cloud blank-area menu enables Paste when clipboard has image/text
        let cloudBlankReady = menuBuilder.buildMenu(
            for: [],
            directory: CloudLocationURL.make(provider: .googleDrive, accountID: cloudID, remoteID: "root"),
            hasClipboard: true,
            hasOtherPane: false,
            isRemoteDirectory: false,
            isCloudDirectory: true
        )
        let cloudBlankPasteEnabled = try #require(cloudBlankReady.items.first(where: { $0.title == pasteTitle }))
        #expect(cloudBlankPasteEnabled.isEnabled == true)
    }
}
