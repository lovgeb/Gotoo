import AppKit
import Foundation
@testable import GotooCore
import os
import Testing

@Suite("Remote Checksum Service")
struct RemoteChecksumServiceTests {

    // MARK: - Hashability Predicates

    @Test("isHashableItem enables remote and cloud files while preserving isHashableLocalItem")
    func hashabilityPredicatesForLocalRemoteAndCloud() {
        let localFile = FileEntry(url: URL(fileURLWithPath: "/tmp/local.bin"), isDirectory: false)
        let localDir = FileEntry(url: URL(fileURLWithPath: "/tmp/folder"), isDirectory: true)
        let iCloudPlaceholder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/icloud.bin"),
            isDirectory: false,
            cloudSyncState: .cloudOnly
        )
        let sftpFile = FileEntry(
            url: URL(string: "sftp://files.example.com/releases/app.dmg")!,
            isDirectory: false,
            isRemote: true
        )
        let sftpDir = FileEntry(
            url: URL(string: "sftp://files.example.com/releases")!,
            isDirectory: true,
            isRemote: true
        )
        let ftpFile = FileEntry(
            url: URL(string: "ftps://ftp.example.com/pub/archive.tar.gz")!,
            isDirectory: false,
            isRemote: true
        )
        let webdavFile = FileEntry(
            url: URL(string: "webdavs://dav.example.com/docs/spec.pdf")!,
            isDirectory: false,
            isRemote: true
        )
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "file-123")
        let cloudFile = FileEntry(
            url: cloudURL,
            isDirectory: false,
            remoteID: "file-123",
            remoteMD5Checksum: "d41d8cd98f00b204e9800998ecf8427e"
        )
        let cloudDir = FileEntry(
            url: cloudURL,
            isDirectory: true,
            remoteID: "folder-123"
        )
        let googleDoc = FileEntry(
            url: cloudURL,
            isDirectory: false,
            remoteID: "doc-123",
            mimeType: "application/vnd.google-apps.document"
        )

        #expect(localFile.isHashableLocalItem)
        #expect(localFile.isHashableItem)
        #expect(localDir.isHashableLocalItem)
        #expect(localDir.isHashableItem)

        #expect(!iCloudPlaceholder.isHashableLocalItem)
        #expect(!iCloudPlaceholder.isHashableItem)

        #expect(!sftpFile.isHashableLocalItem)
        #expect(sftpFile.isHashableItem)
        #expect(!sftpDir.isHashableItem)

        #expect(!ftpFile.isHashableLocalItem)
        #expect(ftpFile.isHashableItem)

        #expect(!webdavFile.isHashableLocalItem)
        #expect(webdavFile.isHashableItem)

        #expect(!cloudFile.isHashableLocalItem)
        #expect(cloudFile.isHashableItem)
        #expect(cloudFile.remoteMD5Checksum == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(!cloudDir.isHashableItem)
        #expect(!googleDoc.isHashableItem)
    }

    // MARK: - SFTP Command Building & Parsing

    @Test("Builds safely shell-quoted SFTP checksum commands and rejects control-char injection")
    func sftpCommandBuildingAndInjectionRejection() {
        let safePath = "/srv/releases/my 'quoted' $(whoami) `id` file.dmg"
        let cmdResult = RemoteChecksumService.buildSFTPChecksumCommand(
            remotePath: safePath,
            algorithms: [.sha256, .md5, .crc32]
        )
        switch cmdResult {
        case .success(let cmd):
            #expect(cmd.contains("GOTOO_SHA256:"))
            #expect(cmd.contains("GOTOO_MD5:"))
            #expect(cmd.contains("GOTOO_CRC32:"))
            #expect(cmd.contains("GOTOO_ERR:NOT_FOUND"))
            // Single quotes must be escaped using '\'' so metacharacters are not expanded
            #expect(cmd.contains("'\\''"))
        case .failure(let err):
            Issue.record("Expected safe SFTP path to succeed, got error: \(err.message)")
        }

        let newlineInjection = RemoteChecksumService.buildSFTPChecksumCommand(
            remotePath: "/tmp/file\nrm -rf /",
            algorithms: [.sha256]
        )
        if case .success = newlineInjection {
            Issue.record("Expected newline injection path to be rejected")
        }

        let nulInjection = RemoteChecksumService.buildSFTPChecksumCommand(
            remotePath: "/tmp/file\0bad",
            algorithms: [.sha256]
        )
        if case .success = nulInjection {
            Issue.record("Expected NUL byte path to be rejected")
        }
    }

    @Test("Parses SFTP checksum sentinel output including uppercase hex and CRC32")
    func parsesSFTPChecksumOutput() {
        let sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let sha1 = "da39a3ee5e6b4b0d3255bfef95601890afd80709"
        let md5 = "d41d8cd98f00b204e9800998ecf8427e"
        let stdout = """
            GOTOO_MD5:\(md5.uppercased())
            GOTOO_SHA1:\(sha1)
            GOTOO_SHA256:\(sha256)
            GOTOO_CRC32:DEADBEEF
            """
        let parsed = RemoteChecksumService.parseSFTPChecksumOutput(stdout)
        #expect(parsed[.md5] == md5)
        #expect(parsed[.sha1] == sha1)
        #expect(parsed[.sha256] == sha256)
        #expect(parsed[.crc32] == "deadbeef")
        #expect(parsed[.sha512] == nil)
    }

    // MARK: - FTP / FTPS FEAT, Quote Commands, and Response Parsing

    @Test("Parses FTP FEAT capabilities and builds quote commands while rejecting CRLF injection")
    func ftpFeatCapabilitiesAndQuoteCommands() {
        let featTranscript = """
            < 211-Features:
            <  AUTH TLS
            <  HASH SHA-256*;SHA-1;MD5;CRC32
            <  XSHA256
            <  XMD5
            <  XCRC
            < 211 End
            """
        let caps = RemoteChecksumService.parseFTPFeatCapabilities(featTranscript)
        #expect(caps.contains(.hashSHA256))
        #expect(caps.contains(.hashSHA1))
        #expect(caps.contains(.hashMD5))
        #expect(caps.contains(.hashCRC32))
        #expect(caps.contains(.xsha256))
        #expect(caps.contains(.xmd5))
        #expect(caps.contains(.xcrc))

        let cmdsResult = RemoteChecksumService.buildFTPChecksumQuoteCommands(
            remotePath: "/pub/release.iso",
            capabilities: caps,
            requestedAlgorithms: [.sha256, .md5, .crc32]
        )
        switch cmdsResult {
        case .success(let cmds):
            #expect(cmds.contains("*OPTS HASH SHA-256"))
            #expect(cmds.contains("*HASH /pub/release.iso"))
            #expect(cmds.contains("*OPTS HASH MD5"))
            #expect(cmds.contains("*OPTS HASH CRC32"))
        case .failure(let err):
            Issue.record("Expected FTP quote commands to build cleanly: \(err.message)")
        }

        let crlfInjection = RemoteChecksumService.buildFTPChecksumQuoteCommands(
            remotePath: "/pub/file.bin\r\nDELE /important.db",
            capabilities: caps,
            requestedAlgorithms: [.sha256]
        )
        if case .success = crlfInjection {
            Issue.record("Expected CRLF injection in FTP path to be rejected")
        }
    }

    @Test("Parses FTP HASH and X* checksum responses from curl verbose transcript")
    func parsesFTPChecksumResponses() {
        let sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let md5 = "d41d8cd98f00b204e9800998ecf8427e"
        let transcript = """
            > OPTS HASH SHA-256
            < 200 SHA-256
            > HASH /pub/empty.bin
            < 213 SHA-256 0-0 \(sha256.uppercased()) /pub/empty.bin
            > XMD5 /pub/empty.bin
            < 250 \(md5)
            > XCRC /pub/empty.bin
            < 250 DEADBEEF
            """
        let parsed = RemoteChecksumService.parseFTPChecksumResponses(transcript)
        #expect(parsed[.sha256] == sha256)
        #expect(parsed[.md5] == md5)
        #expect(parsed[.crc32] == "deadbeef")
    }

    // MARK: - WebDAV Header Parsing

    @Test("Parses WebDAV OC-Checksum, Digest, Repr-Digest, and strong ETag while ignoring weak or multipart ETags")
    func parsesWebDAVChecksumHeaders() {
        let sha256Hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let sha256B64 = "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
        let md5Hex = "d41d8cd98f00b204e9800998ecf8427e"
        let sha1Hex = "da39a3ee5e6b4b0d3255bfef95601890afd80709"

        let ocHeaders: [AnyHashable: Any] = [
            "OC-Checksum": "SHA256:\(sha256Hex.uppercased()) MD5:\(md5Hex)",
            "ETag": "W/\"\(md5Hex)\"",
        ]
        let ocParsed = RemoteChecksumService.parseWebDAVChecksumHeaders(ocHeaders)
        #expect(ocParsed[.sha256] == sha256Hex)
        #expect(ocParsed[.md5] == md5Hex)

        let digestHeaders: [AnyHashable: Any] = [
            "Digest": "SHA-256=\(sha256B64)",
            "Repr-Digest": "sha-256=:\(sha256B64):",
        ]
        let digestParsed = RemoteChecksumService.parseWebDAVChecksumHeaders(digestHeaders)
        #expect(digestParsed[.sha256] == sha256Hex)

        let strongETagHeaders: [AnyHashable: Any] = [
            "ETag": "\"\(md5Hex)\""
        ]
        let strongParsed = RemoteChecksumService.parseWebDAVChecksumHeaders(strongETagHeaders)
        #expect(strongParsed[.md5] == md5Hex)

        let weakAndMultipartHeaders: [AnyHashable: Any] = [
            "ETag": "\"\(md5Hex)-4\""
        ]
        let multipartParsed = RemoteChecksumService.parseWebDAVChecksumHeaders(weakAndMultipartHeaders)
        #expect(multipartParsed.isEmpty)

        let weakHeaders: [AnyHashable: Any] = [
            "ETag": "W/\"\(md5Hex)\"",
            "OC-Checksum": "SHA1:\(sha1Hex)",
        ]
        let weakParsed = RemoteChecksumService.parseWebDAVChecksumHeaders(weakHeaders)
        #expect(weakParsed[.sha1] == sha1Hex)
        #expect(weakParsed[.md5] == nil)
    }

    // MARK: - Cloud Metadata Resolution

    @Test("Resolves cloud checksums from metadata without downloading file contents")
    func resolvesCloudChecksumFromMetadata() async {
        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work Drive",
            customClientID: "cid-1"
        )
        let md5 = "d41d8cd98f00b204e9800998ecf8427e"
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "file-abc")

        let targetWithMD5 = HashTarget(
            displayName: "backup.tar.gz",
            url: cloudURL,
            byteCount: 1024,
            location: .cloud(
                account: account,
                remoteID: "file-abc",
                mimeType: "application/gzip",
                cachedMD5: md5,
                materializedLocalURL: nil
            )
        )
        let resolved = await RemoteChecksumService.resolveChecksums(for: targetWithMD5)
        if case .resolved(let result) = resolved {
            #expect(result.digests[.md5] == md5)
            #expect(result.digests[.sha256] == nil)
            #expect(result.source == .server(protocolLabel: account.provider.displayName))
            #expect(result.unavailableReason != nil)
        } else {
            Issue.record("Expected cloud metadata MD5 to resolve without download")
        }

        let targetWithoutMD5 = HashTarget(
            displayName: "unknown.bin",
            url: cloudURL,
            byteCount: 1024,
            location: .cloud(
                account: account,
                remoteID: "file-xyz",
                mimeType: nil,
                cachedMD5: nil,
                materializedLocalURL: nil
            )
        )
        let unsupported = await RemoteChecksumService.resolveChecksums(for: targetWithoutMD5)
        if case .serverUnsupported(let reason) = unsupported {
            #expect(!reason.isEmpty)
        } else {
            Issue.record("Expected cloud file without metadata digest to report serverUnsupported")
        }
    }

    // MARK: - Context Menu & Hash Window UI Transitions

    @MainActor
    @Test("Context menu enables Calculate Hash for remote SFTP and cloud files")
    func contextMenuEnablesCalcHashForRemoteAndCloudFiles() {
        let calcHashTitle = GotooL10n.text("contextMenu.calcHash", defaultValue: "Calculate Hash (MD5 / SHA / CRC32)…")
        let ctx = FileContextMenu()

        func findCalcHashItem(in menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == calcHashTitle { return item }
                if let sub = item.submenu, let found = findCalcHashItem(in: sub) { return found }
            }
            return nil
        }

        let sftpFile = FileEntry(
            url: URL(string: "sftp://files.example.com/archive.zip")!,
            isDirectory: false,
            isRemote: true
        )
        let sftpDir = FileEntry(
            url: URL(string: "sftp://files.example.com/releases")!,
            isDirectory: true,
            isRemote: true
        )
        let remoteFileMenu = ctx.buildMenu(
            for: [sftpFile],
            directory: URL(string: "sftp://files.example.com/"),
            hasClipboard: false,
            hasOtherPane: false,
            isRemote: true
        )
        #expect(findCalcHashItem(in: remoteFileMenu)?.isEnabled == true)

        let remoteDirMenu = ctx.buildMenu(
            for: [sftpDir],
            directory: URL(string: "sftp://files.example.com/"),
            hasClipboard: false,
            hasOtherPane: false,
            isRemote: true
        )
        #expect(findCalcHashItem(in: remoteDirMenu)?.isEnabled == false)

        let accountID = UUID()
        let cloudFile = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "item-1"),
            isDirectory: false,
            remoteID: "item-1",
            remoteMD5Checksum: "d41d8cd98f00b204e9800998ecf8427e"
        )
        let cloudDirURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root")
        let cloudMenu = ctx.buildMenu(
            for: [cloudFile],
            directory: cloudDirURL,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDir: true
        )
        #expect(findCalcHashItem(in: cloudMenu)?.isEnabled == true)
    }

    @MainActor
    @Test("FileHashWindowController shows server-resolved partial digests and reveals streaming fallback")
    func hashWindowControllerRemoteStateTransitions() {
        let account = CloudDriveAccount(provider: .googleDrive, displayName: "Drive")
        let target = HashTarget(
            displayName: "video.mp4",
            url: CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "vid-1"),
            byteCount: 2048,
            location: .cloud(
                account: account,
                remoteID: "vid-1",
                mimeType: "video/mp4",
                cachedMD5: "d41d8cd98f00b204e9800998ecf8427e",
                materializedLocalURL: nil
            )
        )
        let controller = FileHashWindowController(target: target)
        defer { controller.close() }

        let partial = RemoteChecksumService.RemoteChecksumResult(
            fileName: "video.mp4",
            byteCount: 2048,
            digests: [.md5: "d41d8cd98f00b204e9800998ecf8427e"],
            source: .server(protocolLabel: "Google Drive"),
            unavailableReason: "Only MD5 is available"
        )
        controller.applyRemoteResolutionForTesting(.resolved(partial))
        #expect(controller.remoteResultForTesting?.digests[.md5] == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(controller.streamFallbackBtnForTesting.isHidden == false)

        controller.applyRemoteResolutionForTesting(.serverUnsupported(reason: "Unsupported"))
        #expect(controller.streamFallbackBtnForTesting.isHidden == false)

        let full = RemoteChecksumService.RemoteChecksumResult(
            fileName: "video.mp4",
            byteCount: 2048,
            digests: [
                .md5: "d41d8cd98f00b204e9800998ecf8427e",
                .sha1: "da39a3ee5e6b4b0d3255bfef95601890afd80709",
                .sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                .sha384: "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
                .sha512: "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
                .crc32: "00000000",
            ],
            source: .streamedFallback
        )
        controller.applyRemoteResolutionForTesting(.resolved(full))
        #expect(controller.remoteResultForTesting?.isComplete == true)
        #expect(controller.streamFallbackBtnForTesting.isHidden == true)
    }

    // MARK: - FolderSyncService Remote Digest Reuse & Fallback

    private final class MockRemoteSyncEndpoint: SyncEndpoint, @unchecked Sendable {
        let displayName: String
        let displayPath: String
        var localRootURL: URL? { nil }
        private let snapshots: [String: SyncFileSnapshot]
        private let payloads: [String: Data]
        private let remoteSHA256ByPath: [String: String]
        private let readTempCountLock = OSAllocatedUnfairLock(initialState: 0)
        private let remoteChecksumCountLock = OSAllocatedUnfairLock(initialState: 0)

        var readTempCount: Int { readTempCountLock.withLock { $0 } }
        var remoteChecksumCount: Int { remoteChecksumCountLock.withLock { $0 } }

        init(
            displayName: String,
            snapshots: [String: SyncFileSnapshot],
            payloads: [String: Data],
            remoteSHA256ByPath: [String: String]
        ) {
            self.displayName = displayName
            self.displayPath = "sftp://mock/\(displayName)"
            self.snapshots = snapshots
            self.payloads = payloads
            self.remoteSHA256ByPath = remoteSHA256ByPath
        }

        func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
            _ = (options, isCancelled)
            return snapshots
        }

        func remoteChecksum(
            relativePath: String,
            snapshot: SyncFileSnapshot?,
            algorithm: ChecksumAlgorithm,
            isCancelled: @escaping @Sendable () -> Bool
        ) async -> String? {
            _ = (snapshot, isCancelled)
            remoteChecksumCountLock.withLock { $0 += 1 }
            guard algorithm == .sha256 else { return nil }
            return remoteSHA256ByPath[relativePath]
        }

        func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
            _ = (snapshot, isCancelled)
            readTempCountLock.withLock { $0 += 1 }
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-mock-sync-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent(URL(fileURLWithPath: relativePath).lastPathComponent)
            try (payloads[relativePath] ?? Data()).write(to: fileURL)
            return fileURL
        }

        func writeFromLocalFile(_ localURL: URL, relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
            _ = (localURL, relativePath, snapshot, isCancelled)
        }

        func writeFromLocalFile(
            _ localURL: URL,
            relativePath: String,
            snapshot: SyncFileSnapshot?,
            directoryCache: SyncDirectoryCache?,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws {
            _ = (localURL, relativePath, snapshot, directoryCache, isCancelled)
        }

        func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
            _ = (relativePath, snapshot, isCancelled)
        }
    }

    @Test("FolderSyncService reuses remote SHA-256 digests without downloading temp files and falls back when unavailable")
    func folderSyncReusesRemoteDigestBeforeTempDownload() async throws {
        let sameDate = Date(timeIntervalSince1970: 1_700_000_000)
        let dataA = Data("hello world".utf8)
        let dataB = Data("hello earth".utf8)
        let shaA = "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
        let shaB = "6f1ed002ab5595859014ebf0951522d96f1ed002ab5595859014ebf0951522d9"

        let snapshot = SyncFileSnapshot(size: Int64(dataA.count), modified: sameDate)
        let leftWithRemote = MockRemoteSyncEndpoint(
            displayName: "Left",
            snapshots: ["doc.txt": snapshot],
            payloads: ["doc.txt": dataA],
            remoteSHA256ByPath: ["doc.txt": shaA]
        )
        let rightWithRemote = MockRemoteSyncEndpoint(
            displayName: "Right",
            snapshots: ["doc.txt": snapshot],
            payloads: ["doc.txt": dataB],
            remoteSHA256ByPath: ["doc.txt": shaB]
        )

        let options = FolderSyncOptions(
            mode: .updateRight,
            compareContentByHash: true,
            useGlobalSkipRules: false
        )

        let plan = try await FolderSyncService.scanPlan(left: leftWithRemote, right: rightWithRemote, options: options)
        #expect(leftWithRemote.remoteChecksumCount == 1)
        #expect(rightWithRemote.remoteChecksumCount == 1)
        #expect(leftWithRemote.readTempCount == 0)
        #expect(rightWithRemote.readTempCount == 0)
        #expect(plan.items.count == 1)
        #expect(plan.items[0].action == .copyToRight)

        // When remote checksum is unavailable, FolderSyncService must fall back to readToLocalTempFile
        let leftFallback = MockRemoteSyncEndpoint(
            displayName: "LeftFallback",
            snapshots: ["doc.txt": snapshot],
            payloads: ["doc.txt": dataA],
            remoteSHA256ByPath: [:]
        )
        let rightFallback = MockRemoteSyncEndpoint(
            displayName: "RightFallback",
            snapshots: ["doc.txt": snapshot],
            payloads: ["doc.txt": dataB],
            remoteSHA256ByPath: [:]
        )
        let fallbackPlan = try await FolderSyncService.scanPlan(left: leftFallback, right: rightFallback, options: options)
        #expect(leftFallback.remoteChecksumCount == 1)
        #expect(rightFallback.remoteChecksumCount == 1)
        #expect(leftFallback.readTempCount == 1)
        #expect(rightFallback.readTempCount == 1)
        #expect(fallbackPlan.items.count == 1)
        #expect(fallbackPlan.items[0].action == .copyToRight)
    }
}
