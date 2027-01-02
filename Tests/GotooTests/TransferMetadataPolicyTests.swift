import Foundation
import Testing
@testable import GotooCore

@Suite("TransferMetadataPolicy")
struct TransferMetadataPolicyTests {

    private func makeTempDir(_ prefix: String = "gotoo-meta-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Octal Validation & Normalization

    @Test("parseOctalMode and normalizeOctalMode handle valid and invalid octal strings")
    func octalValidationAndNormalization() {
        #expect(TransferMetadataPolicy.parseOctalMode("644") == 0o644)
        #expect(TransferMetadataPolicy.parseOctalMode("0644") == 0o644)
        #expect(TransferMetadataPolicy.parseOctalMode("0755") == 0o755)
        #expect(TransferMetadataPolicy.parseOctalMode("4755") == 0o4755)
        #expect(TransferMetadataPolicy.parseOctalMode("0000") == 0o0000)
        #expect(TransferMetadataPolicy.parseOctalMode("7777") == 0o7777)

        #expect(TransferMetadataPolicy.normalizeOctalMode("644") == "0644")
        #expect(TransferMetadataPolicy.normalizeOctalMode(" 0755 ") == "0755")
        #expect(TransferMetadataPolicy.normalizeOctalMode("4755") == "4755")
        #expect(TransferMetadataPolicy.normalizeOctalMode("") == nil)
        #expect(TransferMetadataPolicy.normalizeOctalMode("   ") == nil)

        #expect(TransferMetadataPolicy.parseOctalMode("0888") == nil)
        #expect(TransferMetadataPolicy.parseOctalMode("999") == nil)
        #expect(TransferMetadataPolicy.parseOctalMode("-644") == nil)
        #expect(TransferMetadataPolicy.parseOctalMode("0644; rm -rf /") == nil)
        #expect(TransferMetadataPolicy.parseOctalMode("10000") == nil)
        #expect(TransferMetadataPolicy.parseOctalMode("64") == nil)

        #expect(TransferMetadataPolicy.isValidOptionalOctalInput("") == true)
        #expect(TransferMetadataPolicy.isValidOptionalOctalInput("   ") == true)
        #expect(TransferMetadataPolicy.isValidOptionalOctalInput("0644") == true)
        #expect(TransferMetadataPolicy.isValidOptionalOctalInput("0888") == false)
        #expect(TransferMetadataPolicy.isValidOptionalOctalInput("abc") == false)
    }

    // MARK: - Settings & ServerConfig Codable / Policy Resolution

    @Test("UserSettings decodes legacy JSON with preserve defaults enabled and round-trips custom modes")
    func userSettingsLegacyDecodeAndRoundTrip() throws {
        let legacyJSON = Data("{}".utf8)
        let decodedLegacy = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decodedLegacy.preserveTransferTimestamps == true)
        #expect(decodedLegacy.preserveTransferPermissions == true)
        #expect(decodedLegacy.defaultUploadFileMode == nil)
        #expect(decodedLegacy.defaultUploadFolderMode == nil)
        #expect(decodedLegacy.transferMetadataPolicy == .default)

        var custom = UserSettings()
        custom.preserveTransferTimestamps = false
        custom.preserveTransferPermissions = true
        custom.defaultUploadFileMode = "0640"
        custom.defaultUploadFolderMode = "0750"

        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(roundTripped.preserveTransferTimestamps == false)
        #expect(roundTripped.preserveTransferPermissions == true)
        #expect(roundTripped.defaultUploadFileMode == "0640")
        #expect(roundTripped.defaultUploadFolderMode == "0750")
    }

    @Test("ServerConnectionConfig decodes legacy JSON as inherit and resolves effective policy")
    func serverConfigLegacyDecodeAndResolution() throws {
        let legacyJSON = Data(
            """
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Legacy SFTP",
              "kind": "sftp",
              "host": "example.com",
              "port": 22,
              "username": "alice",
              "basePath": "/",
              "useTLS": false
            }
            """.utf8
        )
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: legacyJSON)
        #expect(decoded.transferMetadataOverrideMode == .inherit)
        #expect(decoded.preserveTimestampsOverride == nil)
        #expect(decoded.preservePermissionsOverride == nil)
        #expect(decoded.uploadFileModeOverride == nil)
        #expect(decoded.uploadFolderModeOverride == nil)

        let globalPolicy = TransferMetadataPolicy(
            preserveTimestamps: true,
            preservePermissions: false,
            defaultUploadFileMode: "0644",
            defaultUploadFolderMode: "0755"
        )
        #expect(decoded.effectiveTransferMetadataPolicy(global: globalPolicy) == globalPolicy)

        let customConfig = ServerConnectionConfig(
            name: "Custom SFTP",
            kind: .sftp,
            host: "example.com",
            port: 22,
            username: "alice",
            transferMetadataOverrideMode: .custom,
            preserveTimestampsOverride: false,
            preservePermissionsOverride: true,
            uploadFileModeOverride: "0600",
            uploadFolderModeOverride: "0700"
        )
        let effective = customConfig.effectiveTransferMetadataPolicy(global: globalPolicy)
        #expect(effective.preserveTimestamps == false)
        #expect(effective.preservePermissions == true)
        #expect(effective.defaultUploadFileMode == "0600")
        #expect(effective.defaultUploadFolderMode == "0700")
        #expect(effective.parsedUploadFileMode == 0o600)
        #expect(effective.parsedUploadFolderMode == 0o700)
    }

    // MARK: - SFTP Command Generation

    @Test("SFTP transfer command builder toggles -p and preserves -r prefix ordering")
    func sftpTransferCommandBuilder() {
        let uploadFilePreserve = NetworkService.buildSFTPTransferCommand(
            verb: "put",
            isDirectory: false,
            preserveMetadata: true,
            escapedSource: "/tmp/a.txt",
            escapedDestination: "/remote/a.txt"
        )
        #expect(uploadFilePreserve == "put -p /tmp/a.txt /remote/a.txt")

        let uploadDirPreserve = NetworkService.buildSFTPTransferCommand(
            verb: "put",
            isDirectory: true,
            preserveMetadata: true,
            escapedSource: "/tmp/dir",
            escapedDestination: "/remote/dir"
        )
        #expect(uploadDirPreserve == "put -r -p /tmp/dir /remote/dir")

        let downloadFileNoPreserve = NetworkService.buildSFTPTransferCommand(
            verb: "get",
            isDirectory: false,
            preserveMetadata: false,
            escapedSource: "/remote/a.txt",
            escapedDestination: "/tmp/a.txt"
        )
        #expect(downloadFileNoPreserve == "get /remote/a.txt /tmp/a.txt")
    }

    @Test("SFTP batch upload and download plans respect metadata policy and append non-fatal chmod")
    func sftpBatchPlansRespectMetadataPolicy() throws {
        let tempDir = try makeTempDir("gotoo-sftp-meta")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let subDir = tempDir.appendingPathComponent("site", isDirectory: true)
        let nestedDir = subDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let fileURL = nestedDir.appendingPathComponent("app.js")
        try Data("console.log(1);".utf8).write(to: fileURL)

        let customConfig = ServerConnectionConfig(
            name: "Web Server",
            kind: .sftp,
            host: "example.com",
            port: 22,
            username: "deploy",
            transferMetadataOverrideMode: .custom,
            preserveTimestampsOverride: true,
            preservePermissionsOverride: true,
            uploadFileModeOverride: "0644",
            uploadFolderModeOverride: "0755"
        )

        let uploadPlanResult = NetworkService.buildSFTPBatchUploadPlan(
            items: [NetworkService.SFTPUploadItem(localURL: subDir, remotePath: "/var/www/site")],
            metadataPolicy: customConfig.effectiveTransferMetadataPolicy(global: TransferMetadataPolicy())
        )
        guard case .success(let uploadPlan) = uploadPlanResult else {
            Issue.record("Expected SFTP batch upload plan to succeed")
            return
        }
        #expect(uploadPlan.commands.contains { $0.hasPrefix("put -r -p ") })
        #expect(uploadPlan.commands.contains("-chmod 0755 /var/www/site"))
        #expect(uploadPlan.commands.contains("-chmod 0755 /var/www/site/assets"))
        #expect(uploadPlan.commands.contains("-chmod 0644 /var/www/site/assets/app.js"))

        let noMetaConfig = ServerConnectionConfig(
            name: "Plain SFTP",
            kind: .sftp,
            host: "example.com",
            port: 22,
            username: "deploy",
            transferMetadataOverrideMode: .custom,
            preserveTimestampsOverride: false,
            preservePermissionsOverride: false
        )
        let downloadPlanResult = NetworkService.buildSFTPBatchDownloadPlan(
            items: [NetworkService.SFTPDownloadItem(remotePath: "/var/www/index.html", localURL: tempDir.appendingPathComponent("index.html"))],
            preserveMetadata: noMetaConfig.effectiveTransferMetadataPolicy(global: TransferMetadataPolicy()).preserveTimestamps
        )
        guard case .success(let downloadPlan) = downloadPlanResult else {
            Issue.record("Expected SFTP batch download plan to succeed")
            return
        }
        #expect(downloadPlan.commands.count == 1)
        #expect(downloadPlan.commands[0].hasPrefix("get "))
        #expect(!downloadPlan.commands[0].contains(" -p "))
    }

    // MARK: - FTP Command Generation

    @Test("FTP MFMT formats UTC timestamps and rejects unsafe remote paths")
    func ftpMFMTQuoteCommand() {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)  // 2023-11-14 22:13:20 UTC
        let validResult = FTPService.buildMFMTQuoteCommand(remotePath: "/pub/release.tar.gz", modificationDate: fixedDate)
        guard case .success(let command) = validResult else {
            Issue.record("Expected valid MFMT quote command")
            return
        }
        #expect(command == "MFMT 20231114221320 /pub/release.tar.gz")

        let injectedResult = FTPService.buildMFMTQuoteCommand(remotePath: "/pub/bad\r\nDELE /etc/passwd", modificationDate: fixedDate)
        if case .success = injectedResult {
            Issue.record("Expected CRLF injection in FTP remote path to fail")
        }
    }

    @Test("FTP post-upload quotes emit soft-fail -*MFMT and -*SITE CHMOD according to policy")
    func ftpPostUploadQuotesAndCurlArgs() throws {
        let tempDir = try makeTempDir("gotoo-ftp-meta")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("index.html")
        try Data("hello".utf8).write(to: fileURL)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedDate, .posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: fileURL.path
        )

        let preservePolicy = TransferMetadataPolicy(
            preserveTimestamps: true,
            preservePermissions: true,
            defaultUploadFileMode: nil,
            defaultUploadFolderMode: nil
        )
        let preservedQuotes = try FTPService.buildPostUploadMetadataQuoteCommands(
            localURL: fileURL,
            remotePath: "/www/index.html",
            metadataPolicy: preservePolicy,
            modificationDateOverride: fixedDate,
            localPOSIXModeOverride: 0o600
        ).get()
        #expect(preservedQuotes == ["-*MFMT 20231114221320 /www/index.html", "-*SITE CHMOD 0600 /www/index.html"])

        let customModePolicy = TransferMetadataPolicy(
            preserveTimestamps: false,
            preservePermissions: false,
            defaultUploadFileMode: "0644",
            defaultUploadFolderMode: "0755"
        )
        let customQuotes = try FTPService.buildPostUploadMetadataQuoteCommands(
            localURL: fileURL,
            remotePath: "/www/index.html",
            metadataPolicy: customModePolicy,
            modificationDateOverride: fixedDate,
            localPOSIXModeOverride: 0o600
        ).get()
        #expect(customQuotes == ["-*SITE CHMOD 0644 /www/index.html"])

        let ftpConfigPreserve = ServerConnectionConfig(
            name: "FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser",
            transferMetadataOverrideMode: .custom,
            preserveTimestampsOverride: true,
            preservePermissionsOverride: true
        )
        let dlArgsPreserve = try FTPService.buildCurlFTPArguments(
            config: ftpConfigPreserve,
            remotePath: "/www/index.html",
            operation: .download(localPath: fileURL.path, resume: false)
        ).get()
        #expect(dlArgsPreserve.contains("-R"))

        let ftpConfigNoPreserve = ServerConnectionConfig(
            name: "FTP No Meta",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "ftpuser",
            transferMetadataOverrideMode: .custom,
            preserveTimestampsOverride: false,
            preservePermissionsOverride: false
        )
        let dlArgsNoPreserve = try FTPService.buildCurlFTPArguments(
            config: ftpConfigNoPreserve,
            remotePath: "/www/index.html",
            operation: .download(localPath: fileURL.path, resume: false)
        ).get()
        #expect(!dlArgsNoPreserve.contains("-R"))

        let ulArgsPreserve = try FTPService.buildCurlFTPArguments(
            config: ftpConfigPreserve,
            remotePath: "/www/index.html",
            operation: .upload(localPath: fileURL.path, resume: false),
            modificationDateOverride: fixedDate,
            localPOSIXModeOverride: 0o600
        ).get()
        #expect(ulArgsPreserve.contains("-Q"))
        #expect(ulArgsPreserve.contains("-*MFMT 20231114221320 /www/index.html"))
        #expect(ulArgsPreserve.contains("-*SITE CHMOD 0600 /www/index.html"))

        #expect(FTPService.shouldLogOptionalMetadataWarning(in: "< 500 MFMT not understood") == true)
        #expect(FTPService.shouldLogOptionalMetadataWarning(in: "< 502 Command SITE CHMOD not implemented") == true)
        #expect(FTPService.shouldLogOptionalMetadataWarning(in: "< 226 Transfer complete.") == false)
    }

    // MARK: - WebDAV Last-Modified Parsing & Download Finalization

    @Test("TransferDelegateHelpers parses RFC 7231 / RFC 850 / asctime dates and applies modificationDate conditionally")
    func webDAVLastModifiedFinalization() throws {
        let imf = TransferDelegateHelpers.parseHTTPDate("Tue, 14 Nov 2023 22:13:20 GMT")
        #expect(imf != nil)
        #expect(Int(imf?.timeIntervalSince1970 ?? 0) == 1_700_000_000)

        let rfc850 = TransferDelegateHelpers.parseHTTPDate("Sunday, 06-Nov-94 08:49:37 GMT")
        #expect(rfc850 != nil)

        let asctime = TransferDelegateHelpers.parseHTTPDate("Sun Nov  6 08:49:37 1994")
        #expect(asctime != nil)

        #expect(TransferDelegateHelpers.parseHTTPDate("not-a-date") == nil)

        let tempDir = try makeTempDir("gotoo-webdav-meta")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = URL(string: "https://dav.example.com/report.pdf")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Last-Modified": "Tue, 14 Nov 2023 22:13:20 GMT"]
        )

        let staged1 = tempDir.appendingPathComponent("staged1.tmp")
        let dest1 = tempDir.appendingPathComponent("preserved.pdf")
        try Data("pdf-bytes".utf8).write(to: staged1)
        let res1 = TransferDelegateHelpers.finalizeDownload(
            from: staged1,
            to: dest1,
            response: response,
            preserveModificationDate: true,
            applyQuarantine: { _, _ in .success(()) }
        )
        #expect((try? res1.get()) == 9)
        let mtime1 = try FileManager.default.attributesOfItem(atPath: dest1.path)[.modificationDate] as? Date
        #expect(Int(mtime1?.timeIntervalSince1970 ?? 0) == 1_700_000_000)

        let staged2 = tempDir.appendingPathComponent("staged2.tmp")
        let dest2 = tempDir.appendingPathComponent("unpreserved.pdf")
        try Data("pdf-bytes".utf8).write(to: staged2)
        let res2 = TransferDelegateHelpers.finalizeDownload(
            from: staged2,
            to: dest2,
            response: response,
            preserveModificationDate: false,
            applyQuarantine: { _, _ in .success(()) }
        )
        #expect((try? res2.get()) == 9)
        let mtime2 = try FileManager.default.attributesOfItem(atPath: dest2.path)[.modificationDate] as? Date
        #expect(Int(mtime2?.timeIntervalSince1970 ?? 0) != 1_700_000_000)
    }
}
