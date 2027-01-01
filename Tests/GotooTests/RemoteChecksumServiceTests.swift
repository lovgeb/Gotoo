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

    @Test("Builds safely shell-quoted SFTP batch checksum commands scoped to requested algorithms")
    func sftpBatchCommandBuildingAndInjectionRejection() {
        let safePaths = [
            "/srv/releases/my 'quoted' $(whoami) `id` file.dmg",
            "/srv/releases/second file.tar.gz",
        ]
        let cmdResult = RemoteChecksumService.buildSFTPBatchChecksumCommand(
            remotePaths: safePaths,
            algorithms: [.sha256]
        )
        switch cmdResult {
        case .success(let cmd):
            #expect(cmd.contains("GOTOO_ITEM:"))
            #expect(cmd.contains("GOTOO_SHA256:"))
            #expect(cmd.contains("GOTOO_ERR:NOT_FOUND"))
            #expect(cmd.contains("'\\''"))
            // Only the requested algorithm should be emitted
            #expect(!cmd.contains("GOTOO_MD5:"))
            #expect(!cmd.contains("GOTOO_SHA1:"))
            #expect(!cmd.contains("GOTOO_SHA384:"))
            #expect(!cmd.contains("GOTOO_SHA512:"))
            #expect(!cmd.contains("GOTOO_CRC32:"))
            #expect(!cmd.contains("python3"))
        case .failure(let err):
            Issue.record("Expected safe SFTP batch paths to succeed, got error: \(err.message)")
        }

        if case .success = RemoteChecksumService.buildSFTPBatchChecksumCommand(
            remotePaths: ["/tmp/ok.bin", "/tmp/bad\nrm -rf /"],
            algorithms: [.sha256]
        ) {
            Issue.record("Expected newline injection path in batch to be rejected")
        }

        if case .success = RemoteChecksumService.buildSFTPBatchChecksumCommand(
            remotePaths: ["/tmp/ok.bin", "/tmp/bad\0nul"],
            algorithms: [.sha256]
        ) {
            Issue.record("Expected NUL injection path in batch to be rejected")
        }

        if case .success = RemoteChecksumService.buildSFTPBatchChecksumCommand(
            remotePaths: [],
            algorithms: [.sha256]
        ) {
            Issue.record("Expected empty remotePaths to be rejected")
        }

        if case .success = RemoteChecksumService.buildSFTPBatchChecksumCommand(
            remotePaths: ["/tmp/ok.bin"],
            algorithms: []
        ) {
            Issue.record("Expected empty algorithms to be rejected")
        }
    }

    @Test("Parses SFTP batch checksum output per item without corrupting neighbors on NOT_FOUND or noise")
    func parsesSFTPBatchChecksumOutput() {
        let sha0 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let sha2 = "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
        let md5_2 = "5eb63bbbe01eeed093cb22bb8f5acdc3"
        let sha3 = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let stdout = """
            Welcome to SFTP server MOTD
            GOTOO_SHA256:\(sha0)
            GOTOO_ITEM:0
            GOTOO_SHA256:\(sha0.uppercased())
            GOTOO_ITEM:1
            GOTOO_ERR:NOT_FOUND
            GOTOO_ITEM:2
            GOTOO_SHA256:\(sha2)
            GOTOO_MD5:\(md5_2.uppercased())
            GOTOO_ITEM:99
            GOTOO_SHA256:\(sha0)
            GOTOO_ITEM:3
            GOTOO_SHA256:\(sha3)
            """
        let parsed = RemoteChecksumService.parseSFTPBatchChecksumOutput(stdout, expectedCount: 4)
        #expect(parsed.count == 4)
        #expect(parsed[0]?.notFound == false)
        #expect(parsed[0]?.digests[.sha256] == sha0)
        #expect(parsed[1]?.notFound == true)
        #expect(parsed[1]?.digests.isEmpty == true)
        #expect(parsed[2]?.notFound == false)
        #expect(parsed[2]?.digests[.sha256] == sha2)
        #expect(parsed[2]?.digests[.md5] == md5_2)
        #expect(parsed[3]?.notFound == false)
        #expect(parsed[3]?.digests[.sha256] == sha3)
        #expect(parsed[99] == nil)
    }

    @Test("Computes bounded adaptive SFTP checksum timeouts for small batches and multi-GB files")
    func adaptiveSFTPChecksumTimeoutBounds() {
        let smallSingle = RemoteChecksumService.adaptiveSFTPChecksumTimeout(fileCount: 1, totalByteCount: 1024, algorithmCount: 1)
        #expect(smallSingle == 30)

        let batchSmall = RemoteChecksumService.adaptiveSFTPChecksumTimeout(fileCount: 32, totalByteCount: 1024 * 1024, algorithmCount: 1)
        #expect(batchSmall > 30)
        #expect(batchSmall <= 300)

        let fourGiB = Int64(4) * 1024 * 1024 * 1024
        let multiGB = RemoteChecksumService.adaptiveSFTPChecksumTimeout(fileCount: 1, totalByteCount: fourGiB, algorithmCount: 1)
        #expect(multiGB > 120)
        #expect(multiGB <= 300)

        let hundredGiB = Int64(100) * 1024 * 1024 * 1024
        let capped = RemoteChecksumService.adaptiveSFTPChecksumTimeout(fileCount: 1, totalByteCount: hundredGiB, algorithmCount: 1)
        #expect(capped == 300)
    }

    @Test("Benchmarks 64 remote SFTP files: batch mode reduces SSH calls from 64 to 2 and hash commands from 384 to 64")
    func sftpBatchChecksumBenchmarkAndMissingPeerIsolation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-sftp-checksum-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let filesDir = tempDir.appendingPathComponent("files", isDirectory: true)
        let fakeBinDir = tempDir.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeBinDir, withIntermediateDirectories: true)

        let sshLog = tempDir.appendingPathComponent("ssh-calls.log")
        let hashLog = tempDir.appendingPathComponent("hash-cmds.log")

        func writeExecutable(_ content: String, at url: URL) throws {
            try content.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }

        let fakeTools: [(name: String, hex: String)] = [
            ("sha256sum", String(repeating: "a", count: 64)),
            ("md5sum", String(repeating: "b", count: 32)),
            ("sha1sum", String(repeating: "c", count: 40)),
            ("sha384sum", String(repeating: "d", count: 96)),
            ("sha512sum", String(repeating: "e", count: 128)),
            ("crc32", "deadbeef"),
        ]
        for tool in fakeTools {
            let script = """
                #!/bin/sh
                echo "\(tool.name)" >> "\(hashLog.path)"
                echo "\(tool.hex)  $2"
                """
            try writeExecutable(script, at: fakeBinDir.appendingPathComponent(tool.name))
        }

        let fakeSSH = tempDir.appendingPathComponent("fake-ssh.sh")
        let sshScript = """
            #!/bin/sh
            echo "SSH_CALL" >> "\(sshLog.path)"
            cmd=""
            for arg in "$@"; do
                cmd="$arg"
            done
            PATH="\(fakeBinDir.path):$PATH" /bin/sh -c "$cmd"
            """
        try writeExecutable(sshScript, at: fakeSSH)

        var items: [RemoteChecksumService.SFTPBatchChecksumItem] = []
        items.reserveCapacity(64)
        for i in 0..<64 {
            let name = String(format: "payload-%02d.bin", i)
            let fileURL = filesDir.appendingPathComponent(name)
            try Data("file-\(i)".utf8).write(to: fileURL)
            items.append(
                RemoteChecksumService.SFTPBatchChecksumItem(
                    remotePath: fileURL.path,
                    displayName: name,
                    byteCount: Int64("file-\(i)".utf8.count)
                )
            )
        }

        let config = ServerConnectionConfig(
            name: "Bench SFTP",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: filesDir.path
        )

        func lineCount(at url: URL) -> Int {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
            return text.split(separator: "\n", omittingEmptySubsequences: true).count
        }

        // Before: legacy single-file resolution with all 6 algorithms
        for item in items {
            let res = await RemoteChecksumService.resolveSFTPChecksumsUsingExecutable(
                config: config,
                remotePath: item.remotePath,
                displayName: item.displayName,
                byteCount: item.byteCount,
                algorithms: ChecksumAlgorithm.allCases,
                executableURL: fakeSSH
            )
            if case .resolved(let resolved) = res {
                #expect(resolved.digests.count == 6)
            } else {
                Issue.record("Expected legacy single-file SFTP resolution to succeed for \(item.displayName)")
            }
        }
        let beforeSSHCalls = lineCount(at: sshLog)
        let beforeHashCommands = lineCount(at: hashLog)
        #expect(beforeSSHCalls == 64)
        #expect(beforeHashCommands == 384)

        try? FileManager.default.removeItem(at: sshLog)
        try? FileManager.default.removeItem(at: hashLog)

        // After: batched resolution scoped to [.sha256]
        let batchResolutions = await RemoteChecksumService.resolveSFTPChecksumsBatchUsingExecutable(
            config: config,
            items: items,
            algorithms: [.sha256],
            executableURL: fakeSSH
        )
        let afterSSHCalls = lineCount(at: sshLog)
        let afterHashCommands = lineCount(at: hashLog)
        #expect(afterSSHCalls == 2)
        #expect(afterHashCommands == 64)
        #expect(batchResolutions.count == 64)
        for resolution in batchResolutions {
            if case .resolved(let resolved) = resolution {
                #expect(resolved.digests[.sha256] == String(repeating: "a", count: 64))
                #expect(resolved.digests[.md5] == nil)
            } else {
                Issue.record("Expected batched SFTP resolution to succeed")
            }
        }

        // Verify a missing peer fails only its own slot while valid peers succeed
        let missingPath = filesDir.appendingPathComponent("does-not-exist.bin").path
        let mixedItems = [
            items[0],
            RemoteChecksumService.SFTPBatchChecksumItem(remotePath: missingPath, displayName: "does-not-exist.bin"),
            items[1],
        ]
        let mixedResolutions = await RemoteChecksumService.resolveSFTPChecksumsBatchUsingExecutable(
            config: config,
            items: mixedItems,
            algorithms: [.sha256],
            executableURL: fakeSSH
        )
        #expect(mixedResolutions.count == 3)
        if case .resolved(let r0) = mixedResolutions[0] {
            #expect(r0.digests[.sha256] == String(repeating: "a", count: 64))
        } else {
            Issue.record("Expected item 0 to resolve cleanly")
        }
        if case .failed = mixedResolutions[1] {
            // Expected NOT_FOUND failure for missing peer only
        } else {
            Issue.record("Expected missing item 1 to fail without affecting neighbors")
        }
        if case .resolved(let r2) = mixedResolutions[2] {
            #expect(r2.digests[.sha256] == String(repeating: "a", count: 64))
        } else {
            Issue.record("Expected item 2 to resolve cleanly")
        }
    }

    @MainActor
    @Test("FileHashWindowController batches SFTP hashes for selectedAlgorithm and fetches missing algorithms on demand")
    func fileHashWindowControllerBatchesSFTPAndFetchesOnAlgorithmSwitch() async {
        let config = ServerConnectionConfig(
            name: "Batch SFTP",
            kind: .sftp,
            host: "files.example.com",
            port: 22,
            username: "tester",
            basePath: "/srv/releases"
        )
        let targets: [HashTarget] = (0..<40).map { idx in
            let name = String(format: "release-%02d.dmg", idx)
            let remotePath = "/srv/releases/\(name)"
            return HashTarget(
                id: "sftp-\(idx)",
                displayName: name,
                url: URL(string: "sftp://files.example.com\(remotePath)")!,
                byteCount: Int64(1024 + idx),
                location: .sftp(config: config, remotePath: remotePath, password: nil, tailscaleRoute: nil)
            )
        }

        let recordedCalls = OSAllocatedUnfairLock(initialState: [(count: Int, algorithms: [ChecksumAlgorithm])]())
        let sha256Hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let md5Hex = "d41d8cd98f00b204e9800998ecf8427e"

        let controller = FileHashWindowController(targets: targets)
        defer { controller.close() }

        controller.sftpBatchChecksumResolverForTesting = { chunkTargets, algorithms in
            recordedCalls.withLock { $0.append((count: chunkTargets.count, algorithms: algorithms)) }
            return chunkTargets.map { target in
                var digests: [ChecksumAlgorithm: String] = [:]
                if algorithms.contains(.sha256) {
                    digests[.sha256] = sha256Hex
                }
                if algorithms.contains(.md5) {
                    digests[.md5] = md5Hex
                }
                return .resolved(
                    RemoteChecksumService.RemoteChecksumResult(
                        fileName: target.displayName,
                        byteCount: target.byteCount,
                        digests: digests,
                        source: .server(protocolLabel: "SFTP")
                    )
                )
            }
        }
        controller.startBatchHashingForTesting()

        for _ in 0..<200 where controller.hasActiveHashTaskForTesting {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let initialCalls = recordedCalls.withLock { $0 }
        #expect(initialCalls.count == 2)
        #expect(initialCalls.map(\.count) == [32, 8])
        #expect(initialCalls.allSatisfy { $0.algorithms == [.sha256] })
        #expect(controller.batchRows.count == 40)
        #expect(controller.batchRows.allSatisfy { $0.hashResult?.sha256 == sha256Hex && $0.hashResult?.md5 == "" })

        // Switching to MD5 should fetch only [.md5] in 2 chunked batch calls and merge with existing SHA-256 digests
        controller.setAlgorithm(.md5)
        for _ in 0..<200 where controller.hasActiveHashTaskForTesting {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let afterSwitchCalls = recordedCalls.withLock { $0 }
        #expect(afterSwitchCalls.count == 4)
        #expect(afterSwitchCalls[2].count == 32 && afterSwitchCalls[2].algorithms == [.md5])
        #expect(afterSwitchCalls[3].count == 8 && afterSwitchCalls[3].algorithms == [.md5])
        #expect(controller.batchRows.allSatisfy { $0.hashResult?.sha256 == sha256Hex && $0.hashResult?.md5 == md5Hex })

        // Switching back to already-fetched SHA-256 should not trigger any new SSH calls
        controller.setAlgorithm(.sha256)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(recordedCalls.withLock { $0.count } == 4)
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
}
