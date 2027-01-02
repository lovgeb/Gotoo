import Foundation
import Testing
@testable import GotooCore

@Suite("FTP Transport, TLS, ASCII, and Charset Options")
struct FTPTransportAndCharsetTests {

    // MARK: - 1. ServerConnectionConfig Codable Round-Trip & Legacy Migration

    @Test("ServerConnectionConfig round-trips all FTP transport, TLS, ASCII, and charset fields through JSON")
    func serverConnectionConfigFTPRoundTrip() throws {
        let original = ServerConnectionConfig(
            name: "Legacy Tokyo FTP",
            kind: .ftp,
            host: "ftp.tokyo.example.com",
            port: 2121,
            username: "ops",
            basePath: "/srv/data",
            useTLS: false,
            allowInsecureTLS: true,
            ftpTLSMode: .implicit,
            ftpDataMode: .active,
            ftpTransferType: .auto,
            ftpASCIIExtensions: [".TXT", "csv", "sh", "txt", "  "],
            ftpCharacterEncoding: .shiftJIS
        )

        // Explicit ftpTLSMode keeps useTLS in sync and normalizes extensions
        #expect(original.useTLS == true)
        #expect(original.ftpTLSMode == .implicit)
        #expect(original.ftpDataMode == .active)
        #expect(original.ftpTransferType == .auto)
        #expect(original.ftpASCIIExtensions == ["txt", "csv", "sh"])
        #expect(original.ftpCharacterEncoding == .shiftJIS)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ServerConnectionConfig.self, from: data)
        #expect(decoded == original)
        #expect(decoded.ftpTLSMode == .implicit)
        #expect(decoded.ftpDataMode == .active)
        #expect(decoded.ftpTransferType == .auto)
        #expect(decoded.ftpASCIIExtensions == ["txt", "csv", "sh"])
        #expect(decoded.ftpCharacterEncoding == .shiftJIS)
    }

    @Test("ServerConnectionConfig decodes legacy JSON payloads omitting FTP fields with identical TLS mapping")
    func serverConnectionConfigLegacyJSONDecoding() throws {
        let legacyPlainJSON = """
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Legacy Plain FTP",
              "kind": "FTP",
              "host": "plain.example.com",
              "port": 21,
              "username": "anon",
              "basePath": "/",
              "useTLS": false,
              "allowInsecureTLS": false
            }
            """
        let plain = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyPlainJSON.utf8))
        #expect(plain.ftpTLSMode == .plain)
        #expect(plain.useTLS == false)
        #expect(plain.ftpDataMode == .passive)
        #expect(plain.ftpTransferType == .binary)
        #expect(plain.ftpASCIIExtensions == ServerConnectionConfig.defaultFTPASCIIExtensions)
        #expect(plain.ftpCharacterEncoding == .utf8)

        let legacyExplicitJSON = """
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "name": "Legacy Explicit FTPS",
              "kind": "FTP",
              "host": "explicit.example.com",
              "port": 21,
              "username": "alice",
              "basePath": "/pub",
              "useTLS": true,
              "allowInsecureTLS": false
            }
            """
        let explicit = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyExplicitJSON.utf8))
        #expect(explicit.ftpTLSMode == .explicit)
        #expect(explicit.useTLS == true)

        let legacyImplicitJSON = """
            {
              "id": "33333333-3333-3333-3333-333333333333",
              "name": "Legacy Implicit FTPS",
              "kind": "FTP",
              "host": "implicit.example.com",
              "port": 990,
              "username": "bob",
              "basePath": "/vault",
              "useTLS": true,
              "allowInsecureTLS": true
            }
            """
        let implicit = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyImplicitJSON.utf8))
        #expect(implicit.ftpTLSMode == .implicit)
        #expect(implicit.useTLS == true)
        #expect(implicit.allowInsecureTLS == true)
    }

    // MARK: - 2. Decoupled TLS Modes & Data Modes

    @Test("buildCurlFTPArguments and buildFTPURL decouple Plain FTP, Explicit FTPS on 990, and Implicit FTPS on custom ports")
    func decoupledFTPTLSModes() throws {
        // Plain FTP
        let plain = ServerConnectionConfig(
            name: "Plain",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            ftpTLSMode: .plain
        )
        let plainURL = try #require(FTPService.buildFTPURL(config: plain, remotePath: "/pub/readme.txt"))
        #expect(plainURL.absoluteString == "ftp://ftp.example.com/pub/readme.txt")
        let plainArgs = try FTPService.buildCurlFTPArguments(
            config: plain,
            remotePath: "/pub/readme.txt",
            operation: .download(localPath: "/tmp/readme.txt", resume: false)
        ).get()
        #expect(!plainArgs.contains("--ssl-reqd"))
        #expect(!plainArgs.contains("--insecure"))

        // Explicit FTPS on port 990 (must use ftp://host:990 + --ssl-reqd)
        let explicit990 = ServerConnectionConfig(
            name: "Explicit 990",
            kind: .ftp,
            host: "ftps.example.com",
            port: 990,
            allowInsecureTLS: true,
            ftpTLSMode: .explicit
        )
        let explicit990URL = try #require(FTPService.buildFTPURL(config: explicit990, remotePath: "/pub/data.bin"))
        #expect(explicit990URL.absoluteString == "ftp://ftps.example.com:990/pub/data.bin")
        let explicit990Args = try FTPService.buildCurlFTPArguments(
            config: explicit990,
            remotePath: "/pub/data.bin",
            operation: .download(localPath: "/tmp/data.bin", resume: false)
        ).get()
        #expect(explicit990Args.contains("--ssl-reqd"))
        #expect(explicit990Args.contains("--insecure"))
        #expect(explicit990Args.contains("ftp://ftps.example.com:990/pub/data.bin"))

        // Implicit FTPS on custom port 2121 (must use ftps://host:2121 and omit --ssl-reqd)
        let implicitCustom = ServerConnectionConfig(
            name: "Implicit 2121",
            kind: .ftp,
            host: "ftps.example.com",
            port: 2121,
            allowInsecureTLS: false,
            ftpTLSMode: .implicit
        )
        let implicitCustomURL = try #require(FTPService.buildFTPURL(config: implicitCustom, remotePath: "/vault/a.tar"))
        #expect(implicitCustomURL.absoluteString == "ftps://ftps.example.com:2121/vault/a.tar")
        let implicitCustomArgs = try FTPService.buildCurlFTPArguments(
            config: implicitCustom,
            remotePath: "/vault/a.tar",
            operation: .download(localPath: "/tmp/a.tar", resume: false)
        ).get()
        #expect(!implicitCustomArgs.contains("--ssl-reqd"))
        #expect(!implicitCustomArgs.contains("--insecure"))
        #expect(implicitCustomArgs.contains("ftps://ftps.example.com:2121/vault/a.tar"))
    }

    @Test("buildCurlFTPArguments and batch arguments emit --ftp-port - for Active and --disable-epsv for IPv4 Passive")
    func ftpDataModeArguments() throws {
        let activeConfig = ServerConnectionConfig(
            name: "Active FTP",
            kind: .ftp,
            host: "active.example.com",
            port: 21,
            ftpTLSMode: .plain,
            ftpDataMode: .active
        )
        let activeArgs = try FTPService.buildCurlFTPArguments(
            config: activeConfig,
            remotePath: "/pub",
            operation: .list
        ).get()
        let ftpPortIdx = try #require(activeArgs.firstIndex(of: "--ftp-port"))
        #expect(activeArgs[ftpPortIdx + 1] == "-")
        #expect(!activeArgs.contains("--disable-epsv"))

        let ipv4PassiveConfig = ServerConnectionConfig(
            name: "IPv4 PASV",
            kind: .ftp,
            host: "pasv.example.com",
            port: 21,
            ftpTLSMode: .plain,
            ftpDataMode: .passiveIPv4
        )
        let ipv4Args = try FTPService.buildCurlFTPArguments(
            config: ipv4PassiveConfig,
            remotePath: "/pub/file.bin",
            operation: .upload(localPath: "/tmp/file.bin", resume: false)
        ).get()
        #expect(ipv4Args.contains("--disable-epsv"))
        #expect(!ipv4Args.contains("--ftp-port"))

        let batchItem = FTPService.FTPUploadItem(
            localURL: URL(fileURLWithPath: "/tmp/file.bin"),
            remotePath: "/pub/file.bin",
            byteSize: 128
        )
        let batchArgs = try FTPService.buildBatchUploadArguments(
            config: activeConfig,
            items: [(0, batchItem)],
            resume: false
        ).get()
        let batchPortIdx = try #require(batchArgs.firstIndex(of: "--ftp-port"))
        #expect(batchArgs[batchPortIdx + 1] == "-")
    }

    // MARK: - 3. Binary, ASCII, and Auto Transfer Types

    @Test("ASCII and Auto transfer types emit --use-ascii and omit -C - resume on single and batch transfers")
    func asciiAndAutoTransferArguments() throws {
        // Binary mode: no --use-ascii, keeps -C -
        let binaryConfig = ServerConnectionConfig(
            name: "Binary FTP",
            kind: .ftp,
            host: "ftp.example.com",
            ftpTLSMode: .plain,
            ftpTransferType: .binary
        )
        let binaryDownload = try FTPService.buildCurlFTPArguments(
            config: binaryConfig,
            remotePath: "/scripts/deploy.sh",
            operation: .download(localPath: "/tmp/deploy.sh", resume: true)
        ).get()
        #expect(!binaryDownload.contains("--use-ascii"))
        #expect(binaryDownload.contains("-C"))

        // Explicit ASCII mode: emits --use-ascii and omits -C - even when resume == true
        let asciiConfig = ServerConnectionConfig(
            name: "ASCII FTP",
            kind: .ftp,
            host: "ftp.example.com",
            ftpTLSMode: .plain,
            ftpTransferType: .ascii
        )
        let asciiUpload = try FTPService.buildCurlFTPArguments(
            config: asciiConfig,
            remotePath: "/data/archive.bin",
            operation: .upload(localPath: "/tmp/archive.bin", resume: true)
        ).get()
        #expect(asciiUpload.contains("--use-ascii"))
        #expect(!asciiUpload.contains("-C"))

        // Auto mode: matches extension case-insensitively
        let autoConfig = ServerConnectionConfig(
            name: "Auto FTP",
            kind: .ftp,
            host: "ftp.example.com",
            ftpTLSMode: .plain,
            ftpTransferType: .auto,
            ftpASCIIExtensions: ["txt", "sql", "sh"]
        )
        let autoTextArgs = try FTPService.buildCurlFTPArguments(
            config: autoConfig,
            remotePath: "/db/MIGRATION.SQL",
            operation: .download(localPath: "/tmp/MIGRATION.SQL", resume: true)
        ).get()
        #expect(autoTextArgs.contains("--use-ascii"))
        #expect(!autoTextArgs.contains("-C"))

        let autoBinaryArgs = try FTPService.buildCurlFTPArguments(
            config: autoConfig,
            remotePath: "/releases/app.zip",
            operation: .download(localPath: "/tmp/app.zip", resume: true)
        ).get()
        #expect(!autoBinaryArgs.contains("--use-ascii"))
        #expect(autoBinaryArgs.contains("-C"))

        // Batch transfer mixes ASCII and binary entries per file extension
        let batchItems: [(index: Int, item: FTPService.FTPUploadItem)] = [
            (0, FTPService.FTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/a.txt"), remotePath: "/pub/a.txt", byteSize: 32)),
            (1, FTPService.FTPUploadItem(localURL: URL(fileURLWithPath: "/tmp/b.bin"), remotePath: "/pub/b.bin", byteSize: 64)),
        ]
        let batchArgs = try FTPService.buildBatchUploadArguments(
            config: autoConfig,
            items: batchItems,
            resume: true
        ).get()
        let splitIdx = try #require(batchArgs.firstIndex(of: "--next"))
        let firstBlock = Array(batchArgs[..<splitIdx])
        let secondBlock = Array(batchArgs[(splitIdx + 1)...])
        #expect(firstBlock.contains("--use-ascii"))
        #expect(!firstBlock.contains("-C"))
        #expect(!secondBlock.contains("--use-ascii"))
        #expect(secondBlock.contains("-C"))
    }

    // MARK: - 4. Character Encoding Decoding & Path Percent-Encoding

    @Test("decodeServerData, parseFTPListing, and buildFTPURL preserve UTF-8, ISO-8859-1, Windows-1252, GB18030, Shift_JIS, and Big5")
    func charsetDecodingAndPathPercentEncoding() throws {
        let cases: [(encoding: FTPCharacterEncoding, filename: String)] = [
            (.utf8, "résumé_日本語_报告.txt"),
            (.isoLatin1, "café_naïve_über.txt"),
            (.windows1252, "Euro€_quote“test”.txt"),
            (.gb18030, "财务报表_2026年.csv"),
            (.shiftJIS, "議事録_東京支店.txt"),
            (.big5, "繁體中文檔案.txt"),
        ]

        for testCase in cases {
            let listingLine = "-rw-r--r-- 1 user group 1024 Mar 15 10:30 \(testCase.filename)\n"
            let rawBytes = try #require(listingLine.data(using: testCase.encoding.stringEncoding))
            let decoded = FTPService.decodeServerData(rawBytes, encoding: testCase.encoding)
            #expect(decoded == listingLine)

            let config = ServerConnectionConfig(
                name: "Charset \(testCase.encoding.rawValue)",
                kind: .ftp,
                host: "charset.example.com",
                ftpTLSMode: .plain,
                ftpCharacterEncoding: testCase.encoding
            )
            let entries = FTPService.parseFTPListing(decoded, config: config, parentPath: "/dir")
            #expect(entries.count == 1)
            #expect(entries.first?.name == testCase.filename)

            // Verify URL percent-encoding matches raw encoded bytes of the filename
            let remotePath = "/dir/\(testCase.filename)"
            let url = try #require(FTPService.buildFTPURL(config: config, remotePath: remotePath))
            let expectedFileBytes = try #require(testCase.filename.data(using: testCase.encoding.stringEncoding))
            let expectedPercentHex = expectedFileBytes.map { byte -> String in
                let isPlainASCII =
                    (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x5A)
                    || (byte >= 0x61 && byte <= 0x7A)
                    || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
                return isPlainASCII ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
            }.joined()
            #expect(url.absoluteString == "ftp://charset.example.com/dir/\(expectedPercentHex)")
        }

        // Invalid non-UTF-8 bytes fall back safely without crashing or returning empty when decoding UTF-8
        let invalidUTF8 = Data([0xFF, 0xFE, 0x41, 0x42])
        let fallback = FTPService.decodeServerData(invalidUTF8, encoding: .utf8)
        #expect(fallback.contains("AB"))
    }

    @Test("buildFTPURL rejects path traversal and control characters before custom charset percent-encoding")
    func buildFTPURLRejectsUnsafePaths() {
        let config = ServerConnectionConfig(
            name: "GB18030 FTP",
            kind: .ftp,
            host: "legacy.example.com",
            ftpTLSMode: .plain,
            ftpCharacterEncoding: .gb18030
        )
        #expect(FTPService.buildFTPURL(config: config, remotePath: "/pub/../etc/passwd") == nil)
        #expect(FTPService.buildFTPURL(config: config, remotePath: "/pub/bad\nline.txt") == nil)
        #expect(FTPService.buildFTPURL(config: config, remotePath: "/pub/null\0byte.txt") == nil)
        #expect(FTPService.buildFTPURL(config: config, remotePath: "/pub/del\u{7F}char.txt") == nil)
    }
}
