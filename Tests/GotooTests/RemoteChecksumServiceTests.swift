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
            isRemoteDirectory: true
        )
        #expect(findCalcHashItem(in: remoteFileMenu)?.isEnabled == true)

        let remoteDirMenu = ctx.buildMenu(
            for: [sftpDir],
            directory: URL(string: "sftp://files.example.com/"),
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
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
            isCloudDirectory: true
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

    // MARK: - FTP FEAT Capability Cache, Batch Quotes & Benchmarks

    private static func makeTestFTPConfig(
        host: String = "ftp.example.com",
        port: Int = 21,
        username: String = "alice",
        useTLS: Bool = false,
        allowInsecureTLS: Bool = false
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "TestFTP",
            kind: .ftp,
            host: host,
            port: port,
            username: username,
            useTLS: useTLS,
            allowInsecureTLS: allowInsecureTLS
        )
    }

    private static func deterministicSHA256(index: Int, salt: String = "a") -> String {
        let prefix = String(format: "%08x", index)
        let repeated = String(repeating: salt, count: 56)
        return prefix + repeated
    }

    private static func makeSupportedHashMockRunner(
        sha256ByPath: [String: String],
        featTranscript: String = "< 211-Features:\n<  HASH SHA-256*\n< 211 End\n",
        recordedCommands: OSAllocatedUnfairLock<[[String]]>
    ) -> RemoteChecksumService.FTPQuoteRunner {
        { _, quoteCommands, _, _, _ in
            recordedCommands.withLock { $0.append(quoteCommands) }
            if quoteCommands == ["*FEAT"] {
                return .success(
                    FTPService.FTPQuoteTranscriptResult(
                        stdout: "",
                        stderr: featTranscript,
                        exitCode: 0,
                        timedOut: false,
                        cancelled: false
                    )
                )
            }
            var lines: [String] = []
            var activeAlgo = "SHA-256"
            for rawCmd in quoteCommands {
                let cmd = rawCmd.hasPrefix("*") ? String(rawCmd.dropFirst()) : rawCmd
                lines.append("> \(cmd)")
                if cmd.hasPrefix("OPTS HASH ") {
                    activeAlgo = String(cmd.dropFirst("OPTS HASH ".count))
                    lines.append("< 200 \(activeAlgo)")
                } else if cmd.hasPrefix("HASH ") {
                    let path = String(cmd.dropFirst("HASH ".count))
                    if let digest = sha256ByPath[path] {
                        lines.append("< 213 \(activeAlgo) 0-128 \(digest) \(path)")
                    } else {
                        lines.append("< 550 \(path): No such file")
                    }
                }
            }
            return .success(
                FTPService.FTPQuoteTranscriptResult(
                    stdout: "",
                    stderr: lines.joined(separator: "\n"),
                    exitCode: 0,
                    timedOut: false,
                    cancelled: false
                )
            )
        }
    }

    @Test("FTP FEAT cache handles hits, TTL expiry, and bounded eviction by full server key")
    func ftpFeatCacheHitsTTLExpiryAndEviction() async {
        let nowLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = RemoteChecksumService.FTPFeatCapabilityCache(
            maxEntries: 2,
            ttl: 300,
            now: { nowLock.withLock { $0 } }
        )
        let recorded = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        let configA = Self.makeTestFTPConfig(host: "ftp-a.example.com", port: 21, username: "alice", useTLS: true, allowInsecureTLS: false)
        let configB = Self.makeTestFTPConfig(host: "ftp-a.example.com", port: 21, username: "alice", useTLS: true, allowInsecureTLS: true)
        let configC = Self.makeTestFTPConfig(host: "ftp-b.example.com", port: 2121, username: "bob", useTLS: false, allowInsecureTLS: false)
        let digest = Self.deterministicSHA256(index: 1)
        let runner = Self.makeSupportedHashMockRunner(sha256ByPath: ["/pub/a.bin": digest], recordedCommands: recorded)

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(runner) {
                // First call for configA probes FEAT + runs HASH
                let first = await RemoteChecksumService.resolveFTPChecksums(
                    config: configA,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                if case .resolved(let res) = first {
                    #expect(res.digests[.sha256] == digest)
                } else {
                    Issue.record("Expected first FTP checksum call to resolve")
                }

                // Second call within TTL hits FEAT cache (no extra FEAT probe)
                nowLock.withLock { $0 = $0.addingTimeInterval(299) }
                _ = await RemoteChecksumService.resolveFTPChecksums(
                    config: configA,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                let featCountBeforeExpiry = recorded.withLock { cmds in
                    cmds.filter { $0 == ["*FEAT"] }.count
                }
                #expect(featCountBeforeExpiry == 1)

                // Advancing past 5-minute TTL expires entry and re-probes FEAT
                nowLock.withLock { $0 = $0.addingTimeInterval(2) }
                _ = await RemoteChecksumService.resolveFTPChecksums(
                    config: configA,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                let featCountAfterExpiry = recorded.withLock { cmds in
                    cmds.filter { $0 == ["*FEAT"] }.count
                }
                #expect(featCountAfterExpiry == 2)

                // Distinct allowInsecureTLS and distinct host/port create separate cache keys and enforce maxEntries = 2
                nowLock.withLock { $0 = $0.addingTimeInterval(1) }
                _ = await RemoteChecksumService.resolveFTPChecksums(
                    config: configB,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                nowLock.withLock { $0 = $0.addingTimeInterval(1) }
                _ = await RemoteChecksumService.resolveFTPChecksums(
                    config: configC,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                let countAfterEviction = await cache.cachedEntryCount()
                #expect(countAfterEviction == 2)

                // configA was evicted as oldest, so calling it again re-probes FEAT
                _ = await RemoteChecksumService.resolveFTPChecksums(
                    config: configA,
                    remotePath: "/pub/a.bin",
                    displayName: "a.bin",
                    algorithms: [.sha256]
                )
                let featCountAfterEviction = recorded.withLock { cmds in
                    cmds.filter { $0 == ["*FEAT"] }.count
                }
                #expect(featCountAfterEviction == 5)
            }
        }
    }

    @Test("FTP FEAT negative caching skips redundant probes for unsupported servers and does not cache transient errors")
    func ftpFeatNegativeCachingAndTransientErrors() async {
        let nowLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let cache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300, now: { nowLock.withLock { $0 } })
        let config = Self.makeTestFTPConfig(host: "legacy-ftp.example.com")
        let callCount = OSAllocatedUnfairLock(initialState: 0)

        let unsupportedRunner: RemoteChecksumService.FTPQuoteRunner = { _, _, _, _, _ in
            callCount.withLock { $0 += 1 }
            return .success(
                FTPService.FTPQuoteTranscriptResult(
                    stdout: "",
                    stderr: "< 211-Features:\n<  UTF8\n<  SIZE\n< 211 End\n",
                    exitCode: 0,
                    timedOut: false,
                    cancelled: false
                )
            )
        }

        let items = (1...50).map { idx in
            RemoteChecksumService.FTPBatchChecksumItem(
                remotePath: "/pub/file_\(idx).bin",
                displayName: "file_\(idx).bin"
            )
        }

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(unsupportedRunner) {
                // Cold cache: 50 files on unsupported server -> 1 FEAT probe
                let coldResolutions = await RemoteChecksumService.resolveFTPChecksumsBatch(
                    config: config,
                    items: items,
                    algorithms: [.sha256]
                )
                #expect(coldResolutions.count == 50)
                #expect(
                    coldResolutions.allSatisfy {
                        if case .serverUnsupported = $0 { return true }
                        return false
                    }
                )
                #expect(callCount.withLock { $0 } == 1)

                // Warm cache: 50 files on unsupported server -> 0 FEAT probes
                let warmResolutions = await RemoteChecksumService.resolveFTPChecksumsBatch(
                    config: config,
                    items: items,
                    algorithms: [.sha256]
                )
                #expect(warmResolutions.count == 50)
                #expect(callCount.withLock { $0 } == 1)
            }
        }

        // Transient failures (transport error, timeout, cancellation) must never be cached
        let retryCache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300)
        let attemptLock = OSAllocatedUnfairLock(initialState: 0)
        let transientConfig = Self.makeTestFTPConfig(host: "flaky-ftp.example.com")
        let digest = Self.deterministicSHA256(index: 7)

        let flakyRunner: RemoteChecksumService.FTPQuoteRunner = { _, quoteCommands, _, _, _ in
            let attempt = attemptLock.withLock { val -> Int in
                val += 1
                return val
            }
            if quoteCommands == ["*FEAT"] {
                switch attempt {
                case 1:
                    return .failure(FileOpError(message: "Connection refused"))
                case 2:
                    return .success(
                        FTPService.FTPQuoteTranscriptResult(
                            stdout: "",
                            stderr: "",
                            exitCode: 28,
                            timedOut: true,
                            cancelled: false
                        )
                    )
                case 3:
                    return .success(
                        FTPService.FTPQuoteTranscriptResult(
                            stdout: "",
                            stderr: "",
                            exitCode: 0,
                            timedOut: false,
                            cancelled: true
                        )
                    )
                default:
                    return .success(
                        FTPService.FTPQuoteTranscriptResult(
                            stdout: "",
                            stderr: "< 211-Features:\n<  HASH SHA-256*\n< 211 End\n",
                            exitCode: 0,
                            timedOut: false,
                            cancelled: false
                        )
                    )
                }
            }
            return .success(
                FTPService.FTPQuoteTranscriptResult(
                    stdout: "",
                    stderr: "> OPTS HASH SHA-256\n< 200 SHA-256\n> HASH /pub/ok.bin\n< 213 SHA-256 0-10 \(digest) /pub/ok.bin\n",
                    exitCode: 0,
                    timedOut: false,
                    cancelled: false
                )
            )
        }

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(retryCache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(flakyRunner) {
                let errRes = await RemoteChecksumService.resolveFTPChecksums(
                    config: transientConfig,
                    remotePath: "/pub/ok.bin",
                    displayName: "ok.bin",
                    algorithms: [.sha256]
                )
                if case .failed = errRes {
                    // Expected transport failure
                } else {
                    Issue.record("Expected transport failure on attempt 1")
                }

                let timeoutRes = await RemoteChecksumService.resolveFTPChecksums(
                    config: transientConfig,
                    remotePath: "/pub/ok.bin",
                    displayName: "ok.bin",
                    algorithms: [.sha256]
                )
                if case .failed = timeoutRes {
                    // Expected timeout failure
                } else {
                    Issue.record("Expected timeout failure on attempt 2")
                }

                let cancelRes = await RemoteChecksumService.resolveFTPChecksums(
                    config: transientConfig,
                    remotePath: "/pub/ok.bin",
                    displayName: "ok.bin",
                    algorithms: [.sha256]
                )
                #expect(cancelRes == .cancelled)

                let recovered = await RemoteChecksumService.resolveFTPChecksums(
                    config: transientConfig,
                    remotePath: "/pub/ok.bin",
                    displayName: "ok.bin",
                    algorithms: [.sha256]
                )
                if case .resolved(let res) = recovered {
                    #expect(res.digests[.sha256] == digest)
                } else {
                    Issue.record("Expected retry after transient FEAT failures to recover and resolve")
                }
            }
        }
    }

    @Test("FTP FEAT cache coalesces concurrent in-flight probes for the same server key")
    func ftpFeatInFlightProbeCoalescing() async {
        struct CoalesceGateState: Sendable {
            var featStarts = 0
            var gateContinuation: CheckedContinuation<Void, Never>?
            var startedContinuation: CheckedContinuation<Void, Never>?
        }

        let cache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300)
        let config = Self.makeTestFTPConfig(host: "coalesce.example.com")
        let gateState = OSAllocatedUnfairLock(initialState: CoalesceGateState())

        let runner: RemoteChecksumService.FTPQuoteRunner = { _, quoteCommands, _, _, _ in
            if quoteCommands == ["*FEAT"] {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let signal = gateState.withLock { state -> CheckedContinuation<Void, Never>? in
                        state.featStarts += 1
                        state.gateContinuation = cont
                        let current = state.startedContinuation
                        state.startedContinuation = nil
                        return current
                    }
                    signal?.resume()
                }
                return .success(
                    FTPService.FTPQuoteTranscriptResult(
                        stdout: "",
                        stderr: "< 211-Features:\n<  HASH SHA-256*\n< 211 End\n",
                        exitCode: 0,
                        timedOut: false,
                        cancelled: false
                    )
                )
            }
            let digest = Self.deterministicSHA256(index: 99)
            let path = quoteCommands.last.map { String($0.dropFirst("*HASH ".count)) } ?? "/pub/f.bin"
            return .success(
                FTPService.FTPQuoteTranscriptResult(
                    stdout: "",
                    stderr: "> OPTS HASH SHA-256\n< 200 SHA-256\n> HASH \(path)\n< 213 SHA-256 0-10 \(digest) \(path)\n",
                    exitCode: 0,
                    timedOut: false,
                    cancelled: false
                )
            )
        }

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(runner) {
                let results = await withTaskGroup(of: RemoteChecksumService.RemoteChecksumResolution.self) { group in
                    for idx in 1...8 {
                        group.addTask {
                            await RemoteChecksumService.resolveFTPChecksums(
                                config: config,
                                remotePath: "/pub/file_\(idx).bin",
                                displayName: "file_\(idx).bin",
                                algorithms: [.sha256]
                            )
                        }
                    }

                    // Wait until the single FEAT probe has entered the gate, then release it
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        let alreadyGated = gateState.withLock { state -> Bool in
                            if state.gateContinuation != nil {
                                return true
                            }
                            state.startedContinuation = cont
                            return false
                        }
                        if alreadyGated {
                            cont.resume()
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                    let release = gateState.withLock { state -> CheckedContinuation<Void, Never>? in
                        let current = state.gateContinuation
                        state.gateContinuation = nil
                        return current
                    }
                    release?.resume()

                    var collected: [RemoteChecksumService.RemoteChecksumResolution] = []
                    for await res in group {
                        collected.append(res)
                    }
                    return collected
                }

                #expect(gateState.withLock { $0.featStarts } == 1)
                #expect(results.count == 8)
                #expect(
                    results.allSatisfy {
                        if case .resolved = $0 { return true }
                        return false
                    }
                )
            }
        }
    }

    @Test("FTP batch quote builder groups by algorithm, emits OPTS HASH once per chunk, and chunks at defaultQuoteChunkSize")
    func ftpBatchQuoteBuilderAndChunking() throws {
        let caps: Set<RemoteChecksumService.FTPChecksumCapability> = [.hashSHA256, .xmd5]
        let fiftyPaths = (1...50).map { "/pub/file_\($0).bin" }
        let singleChunk = try RemoteChecksumService.buildFTPBatchChecksumQuoteCommandChunks(
            remotePaths: fiftyPaths,
            capabilities: caps,
            requestedAlgorithms: [.sha256]
        ).get()
        #expect(singleChunk.count == 1)
        #expect(singleChunk[0].first == "*OPTS HASH SHA-256")
        #expect(singleChunk[0].filter { $0 == "*OPTS HASH SHA-256" }.count == 1)
        #expect(singleChunk[0].count == 51)
        #expect(singleChunk[0].allSatisfy { $0.hasPrefix("*") })

        // 51 files splits into 2 chunks at FTPService.defaultQuoteChunkSize (50) and repeats OPTS HASH in chunk 2
        let fiftyOnePaths = (1...51).map { "/pub/file_\($0).bin" }
        let twoChunks = try RemoteChecksumService.buildFTPBatchChecksumQuoteCommandChunks(
            remotePaths: fiftyOnePaths,
            capabilities: caps,
            requestedAlgorithms: [.sha256]
        ).get()
        #expect(twoChunks.count == 2)
        #expect(twoChunks[0].first == "*OPTS HASH SHA-256")
        #expect(twoChunks[0].count == 51)
        #expect(twoChunks[1] == ["*OPTS HASH SHA-256", "*HASH /pub/file_51.bin"])

        // Multiple algorithms group by algorithm first (all SHA-256, then all XMD5)
        let multiAlgo = try RemoteChecksumService.buildFTPBatchChecksumQuoteCommandChunks(
            remotePaths: ["/pub/a.bin", "/pub/b.bin"],
            capabilities: caps,
            requestedAlgorithms: [.sha256, .md5]
        ).get()
        #expect(multiAlgo.count == 1)
        #expect(
            multiAlgo[0] == [
                "*OPTS HASH SHA-256",
                "*HASH /pub/a.bin",
                "*HASH /pub/b.bin",
                "*XMD5 /pub/a.bin",
                "*XMD5 /pub/b.bin",
            ]
        )

        // CRLF injection must be rejected
        if case .success = RemoteChecksumService.buildFTPBatchChecksumQuoteCommandChunks(
            remotePaths: ["/pub/ok.bin", "/pub/bad.bin\r\nDELE /secret.db"],
            capabilities: caps,
            requestedAlgorithms: [.sha256]
        ) {
            Issue.record("Expected CRLF injection in batch FTP paths to be rejected")
        }
    }

    @Test("parseFTPBatchChecksumResponses maps HASH and X* replies per path and clears tracking on 4xx/5xx errors")
    func parsesFTPBatchChecksumResponsesWithInterleavedErrors() {
        let shaA = Self.deterministicSHA256(index: 1, salt: "a")
        let shaB = Self.deterministicSHA256(index: 2, salt: "b")
        let strayHex = "ffffffffffffffffffffffffffffffff"
        let md5A = "d41d8cd98f00b204e9800998ecf8427e"
        let md5B = "0cc175b9c0f1b6a831c399e269772661"

        let transcript = """
            > CWD /pub
            < 250 CWD command successful
            > OPTS HASH SHA-256
            < 200 SHA-256
            > HASH /pub/a.bin
            < 213 SHA-256 0-128 \(shaA.uppercased()) /pub/a.bin
            > HASH /pub/missing.bin
            < 550 /pub/missing.bin: No such file or directory
            < 250 \(strayHex)
            > HASH /pub/sub folder/b file.bin
            < 213 SHA-256 0-256 \(shaB) /pub/sub folder/b file.bin
            > XMD5 /pub/a.bin
            < 250 \(md5A)
            > XMD5 /pub/missing.bin
            < 450 Temporarily unavailable
            < 250 \(strayHex)
            > XMD5 /pub/sub folder/b file.bin
            < 250 \(md5B)
            > XCRC /pub/a.bin
            < 250 DEADBEEF
            """

        let parsed = RemoteChecksumService.parseFTPBatchChecksumResponses(transcript)
        #expect(parsed["/pub/a.bin"]?[.sha256] == shaA)
        #expect(parsed["/pub/a.bin"]?[.md5] == md5A)
        #expect(parsed["/pub/a.bin"]?[.crc32] == "deadbeef")
        #expect(parsed["/pub/sub folder/b file.bin"]?[.sha256] == shaB)
        #expect(parsed["/pub/sub folder/b file.bin"]?[.md5] == md5B)
        #expect(parsed["/pub/missing.bin"] == nil)
    }

    @Test("Benchmark: FolderSyncService.scanPlan cuts 50 FTP file curl spawns from 100 to <= 2 cold and 1 warm")
    func benchmarkFolderSyncScanPlan50FTPFiles() async throws {
        let sameDate = Date(timeIntervalSince1970: 1_700_000_000)
        let config = Self.makeTestFTPConfig(host: "sync-bench.example.com")
        let cache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300)
        let recorded = OSAllocatedUnfairLock<[[String]]>(initialState: [])

        var leftSnapshots: [String: SyncFileSnapshot] = [:]
        var leftDigests: [String: String] = [:]
        var rightDigestsByPath: [String: String] = [:]
        var ftpEntries: [FileEntry] = []

        for idx in 1...50 {
            let name = String(format: "file_%02d.bin", idx)
            let remotePath = "/sync/\(name)"
            let leftSHA = Self.deterministicSHA256(index: idx, salt: "a")
            // Make every 10th file differ on the remote FTP server
            let rightSHA = (idx % 10 == 0) ? Self.deterministicSHA256(index: idx, salt: "b") : leftSHA

            leftSnapshots[name] = SyncFileSnapshot(size: 1024, modified: sameDate)
            leftDigests[name] = leftSHA
            rightDigestsByPath[remotePath] = rightSHA
            ftpEntries.append(
                FileEntry(
                    url: URL(string: "ftp://sync-bench.example.com\(remotePath)")!,
                    name: name,
                    isDirectory: false,
                    fileSize: 1024,
                    modificationDate: sameDate,
                    isRemote: true
                )
            )
        }

        let leftEndpoint = MockRemoteSyncEndpoint(
            displayName: "Left",
            snapshots: leftSnapshots,
            payloads: [:],
            remoteSHA256ByPath: leftDigests
        )
        let immutableFTPEntries = ftpEntries
        let downloadCount = OSAllocatedUnfairLock(initialState: 0)
        let ftpOps = FTPSyncOperations(
            listDirectory: { _, path, _, _ in
                path == "/sync" ? .success(immutableFTPEntries) : .success([])
            },
            downloadFile: { _, _, _, _, _, _ in
                downloadCount.withLock { $0 += 1 }
                return .failure(FileOpError(message: "Unexpected temp download"))
            },
            createDirectory: { _, _, _, _ in .success(()) },
            uploadFile: { _, _, _, _, _, _ in .success(()) },
            deleteFile: { _, _, _, _, _ in .success(()) }
        )
        let rightEndpoint = FTPSyncEndpoint(
            config: config,
            basePath: "/sync",
            password: "secret",
            operations: ftpOps
        )
        let options = FolderSyncOptions(
            mode: .updateRight,
            compareContentByHash: true,
            useGlobalSkipRules: false
        )
        let runner = Self.makeSupportedHashMockRunner(sha256ByPath: rightDigestsByPath, recordedCommands: recorded)

        try await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            try await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(runner) {
                // Cold cache: 1 FEAT + 1 batched HASH = 2 curl invocations (down from 100)
                let coldPlan = try await FolderSyncService.scanPlan(left: leftEndpoint, right: rightEndpoint, options: options)
                let coldCalls = recorded.withLock { $0.count }
                #expect(coldCalls <= 2)
                #expect(coldCalls == 2)
                #expect(downloadCount.withLock { $0 } == 0)
                #expect(coldPlan.items.count == 5)

                // Warm cache: 0 FEAT + 1 batched HASH = 1 curl invocation (down from 100)
                recorded.withLock { $0.removeAll() }
                let warmPlan = try await FolderSyncService.scanPlan(left: leftEndpoint, right: rightEndpoint, options: options)
                let warmCalls = recorded.withLock { $0.count }
                #expect(warmCalls == 1)
                #expect(downloadCount.withLock { $0 } == 0)
                #expect(warmPlan.items.count == 5)
            }
        }
    }

    @MainActor
    @Test("Benchmark: FileToolsSheets batch hashing cuts 50 FTP file curl spawns from 100 to <= 2 cold and 1 warm")
    func benchmarkFileToolsSheetsBatchHashing50FTPFiles() async {
        let config = Self.makeTestFTPConfig(host: "sheet-bench.example.com")
        let cache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300)
        let recorded = OSAllocatedUnfairLock<[[String]]>(initialState: [])

        var sha256ByPath: [String: String] = [:]
        var targets: [HashTarget] = []
        for idx in 1...50 {
            let name = String(format: "asset_%02d.bin", idx)
            let remotePath = "/assets/\(name)"
            sha256ByPath[remotePath] = Self.deterministicSHA256(index: idx, salt: "c")
            targets.append(
                HashTarget(
                    displayName: name,
                    url: URL(string: "ftp://sheet-bench.example.com\(remotePath)")!,
                    byteCount: 2048,
                    location: .ftp(config: config, remotePath: remotePath, password: "secret", tailscaleRoute: nil)
                )
            )
        }
        let runner = Self.makeSupportedHashMockRunner(sha256ByPath: sha256ByPath, recordedCommands: recorded)

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(runner) {
                // Cold cache: <= 2 curl invocations
                let coldController = FileHashWindowController(targets: targets)
                defer { coldController.close() }
                await coldController.waitForActiveHashTaskForTesting()

                let coldCalls = recorded.withLock { $0.count }
                #expect(coldCalls <= 2)
                #expect(coldCalls == 2)
                #expect(coldController.batchRowCountForTesting == 50)
                #expect(coldController.computedBatchRowCountForTesting == 50)
                #expect(coldController.batchRowSHA256ForTesting(named: "asset_01.bin") == sha256ByPath["/assets/asset_01.bin"])
                #expect(coldController.batchRowSHA256ForTesting(named: "asset_50.bin") == sha256ByPath["/assets/asset_50.bin"])

                // Warm cache: 1 curl invocation
                recorded.withLock { $0.removeAll() }
                let warmController = FileHashWindowController(targets: targets)
                defer { warmController.close() }
                await warmController.waitForActiveHashTaskForTesting()

                let warmCalls = recorded.withLock { $0.count }
                #expect(warmCalls == 1)
                #expect(warmController.computedBatchRowCountForTesting == 50)
            }
        }
    }

    @Test("Regression: resolveFTPChecksumsBatch never reverts to per-file FEAT or per-file curl sessions")
    func regressionResolveFTPChecksumsBatchDoesNotRevertToPerFileSessions() async {
        let config = Self.makeTestFTPConfig(host: "regression-ftp.example.com")
        let cache = RemoteChecksumService.FTPFeatCapabilityCache(ttl: 300)
        let recorded = OSAllocatedUnfairLock<[[String]]>(initialState: [])

        var sha256ByPath: [String: String] = [:]
        let items = (1...50).map { idx -> RemoteChecksumService.FTPBatchChecksumItem in
            let path = "/batch/item_\(idx).dat"
            sha256ByPath[path] = Self.deterministicSHA256(index: idx, salt: "d")
            return RemoteChecksumService.FTPBatchChecksumItem(remotePath: path, displayName: "item_\(idx).dat", byteCount: 512)
        }
        let runner = Self.makeSupportedHashMockRunner(sha256ByPath: sha256ByPath, recordedCommands: recorded)

        await RemoteChecksumService.$ftpFeatCacheForTesting.withValue(cache) {
            await RemoteChecksumService.$ftpQuoteRunnerForTesting.withValue(runner) {
                let results = await RemoteChecksumService.resolveFTPChecksumsBatch(
                    config: config,
                    items: items,
                    algorithms: [.sha256]
                )
                #expect(results.count == 50)
                let commands = recorded.withLock { $0 }
                let featCalls = commands.filter { $0 == ["*FEAT"] }.count
                let hashCalls = commands.filter { $0 != ["*FEAT"] }.count
                #expect(featCalls == 1)
                #expect(hashCalls == 1)
                #expect(commands.count == 2)
            }
        }
    }
}
