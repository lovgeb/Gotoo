import Foundation
import Testing
import os

@testable import GotooCore

// MARK: - Test Doubles

private final class StubCloudSecretStore: CloudSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func saveSecret(_ value: String, key: String) -> Bool {
        lock.withLock {
            storage[key] = value
            return true
        }
    }

    func loadSecret(key: String) -> String? {
        lock.withLock { storage[key] }
    }

    func deleteSecret(key: String) {
        lock.withLock {
            _ = storage.removeValue(forKey: key)
        }
    }
}

private final class StubCloudTransport: CloudHTTPTransport, @unchecked Sendable {
    struct Captured: @unchecked Sendable {
        let request: URLRequest
        let bodyData: Data?
    }

    private let lock = NSLock()
    private var _requests: [Captured] = []

    var sendHandler: (@Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse))?
    var downloadHandler: (@Sendable (URLRequest, URL, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult)?
    var uploadHandler: (@Sendable (URLRequest, Data?, URL?, Int) async -> Result<(Data, HTTPURLResponse), FileOpError>)?

    var requests: [Captured] {
        lock.withLock { _requests }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index: Int = lock.withLock {
            let idx = _requests.count
            _requests.append(Captured(request: request, bodyData: request.httpBody))
            return idx
        }
        guard let handler = sendHandler else {
            throw FileOpError(message: "sendHandler not configured")
        }
        return try await handler(request, index)
    }

    func download(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        await download(
            request,
            to: destination,
            allowedHosts: [],
            allowedDomainSuffixes: [],
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    func download(
        _ request: URLRequest,
        to destination: URL,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> OpResult {
        lock.withLock {
            _requests.append(Captured(request: request, bodyData: nil))
        }
        guard let handler = downloadHandler else {
            return .failure(FileOpError(message: "downloadHandler not configured"))
        }
        return await handler(request, destination, onProgress)
    }

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        await upload(
            request,
            bodyData: bodyData,
            fromFile: fileURL,
            allowedHosts: [],
            allowedDomainSuffixes: [],
            onProgress: onProgress,
            onTaskCreated: onTaskCreated
        )
    }

    func upload(
        _ request: URLRequest,
        bodyData: Data?,
        fromFile fileURL: URL?,
        allowedHosts: Set<String>,
        allowedDomainSuffixes: [String],
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onTaskCreated: @escaping @Sendable (URLSessionTask) -> Void
    ) async -> Result<(Data, HTTPURLResponse), FileOpError> {
        let index: Int = lock.withLock {
            let idx = _requests.count
            _requests.append(Captured(request: request, bodyData: bodyData))
            return idx
        }
        guard let handler = uploadHandler else {
            return .failure(FileOpError(message: "uploadHandler not configured"))
        }
        return await handler(request, bodyData, fileURL, index)
    }
}

private func makeHTTPResponse(url: URL, statusCode: Int = 200, headers: [String: String]? = nil) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    )!
}

private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone(secondsFromGMT: 0)
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = second
    return comps.date!
}

// MARK: - S3 SigV4 & XML Tests

@Suite("S3 SigV4, XML, and Config Tests")
struct S3ClientUnitTests {

    @Test("AWS SigV4 GET Object official test vector matches expected signature")
    func sigV4GetObjectVector() {
        let creds = S3Credentials(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        )
        let date = makeUTCDate(year: 2013, month: 5, day: 24, hour: 0, minute: 0, second: 0)
        let emptyHash = S3SigV4Signer.sha256Hex(Data())
        #expect(emptyHash == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        let signed = S3SigV4Signer.computeSignature(
            method: "GET",
            canonicalURIPath: "/test.txt",
            queryItems: [],
            headers: [
                "Host": "examplebucket.s3.amazonaws.com",
                "Range": "bytes=0-9",
            ],
            payloadHash: emptyHash,
            credentials: creds,
            region: "us-east-1",
            service: "s3",
            date: date
        )

        #expect(signed.amzDate == "20130524T000000Z")
        #expect(signed.signedHeaders == "host;range;x-amz-content-sha256;x-amz-date")
        #expect(signed.signature == "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        #expect(
            signed.authorizationHeader
                == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        )
    }

    @Test("AWS SigV4 PUT Object official test vector matches expected signature")
    func sigV4PutObjectVector() {
        let creds = S3Credentials(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        )
        let date = makeUTCDate(year: 2013, month: 5, day: 24, hour: 0, minute: 0, second: 0)
        let payloadHash = S3SigV4Signer.sha256Hex("Welcome to Amazon S3.")
        #expect(payloadHash == "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072")

        let signed = S3SigV4Signer.computeSignature(
            method: "PUT",
            canonicalURIPath: "/test$file.text",
            queryItems: [],
            headers: [
                "Host": "examplebucket.s3.amazonaws.com",
                "Date": "Fri, 24 May 2013 00:00:00 GMT",
                "x-amz-storage-class": "REDUCED_REDUNDANCY",
            ],
            payloadHash: payloadHash,
            credentials: creds,
            region: "us-east-1",
            service: "s3",
            date: date
        )

        #expect(signed.signature == "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
    }

    @Test("AWS SigV4 GET ListObjects query string vector and STS token header")
    func sigV4QueryStringAndSessionToken() {
        let creds = S3Credentials(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        )
        let date = makeUTCDate(year: 2013, month: 5, day: 24, hour: 0, minute: 0, second: 0)
        let emptyHash = S3SigV4Signer.sha256Hex(Data())

        let signed = S3SigV4Signer.computeSignature(
            method: "GET",
            canonicalURIPath: "/",
            queryItems: [("prefix", "J"), ("max-keys", "2")],
            headers: ["Host": "examplebucket.s3.amazonaws.com"],
            payloadHash: emptyHash,
            credentials: creds,
            region: "us-east-1",
            service: "s3",
            date: date
        )
        #expect(signed.signature == "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")

        let stsCreds = S3Credentials(
            accessKeyID: "ASIAEXAMPLE",
            secretAccessKey: "secret",
            sessionToken: "FwoGZXIvYXdzEBY="
        )
        let stsSigned = S3SigV4Signer.computeSignature(
            method: "GET",
            canonicalURIPath: "/bucket/key",
            headers: ["Host": "s3.us-east-1.amazonaws.com"],
            payloadHash: emptyHash,
            credentials: stsCreds,
            region: "us-east-1",
            date: date
        )
        #expect(stsSigned.signedHeaders.contains("x-amz-security-token"))
    }

    @Test("S3XMLCodec parses ListBuckets, ListObjectsV2, InitiateMultipartUpload, and Error XML")
    func xmlParsingAndCompleteMultipartAssembly() throws {
        let bucketsXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListAllMyBucketsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <Buckets>
                <Bucket>
                  <Name>alpha-bucket</Name>
                  <CreationDate>2025-01-15T10:20:30.000Z</CreationDate>
                </Bucket>
                <Bucket>
                  <Name>beta-bucket</Name>
                </Bucket>
              </Buckets>
            </ListAllMyBucketsResult>
            """
        let buckets = try S3XMLCodec.parseListBuckets(data: Data(bucketsXML.utf8))
        #expect(buckets.count == 2)
        #expect(buckets[0].name == "alpha-bucket")
        #expect(buckets[0].creationDate != nil)
        #expect(buckets[1].name == "beta-bucket")

        let listV2XML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <Name>alpha-bucket</Name>
              <IsTruncated>true</IsTruncated>
              <NextContinuationToken>tok-page-2</NextContinuationToken>
              <CommonPrefixes>
                <Prefix>docs/2026/</Prefix>
              </CommonPrefixes>
              <Contents>
                <Key>docs/readme.md</Key>
                <LastModified>2026-03-10T12:00:00.000Z</LastModified>
                <ETag>&quot;abc123&quot;</ETag>
                <Size>2048</Size>
                <StorageClass>STANDARD</StorageClass>
              </Contents>
            </ListBucketResult>
            """
        let page = try S3XMLCodec.parseListObjectsV2(data: Data(listV2XML.utf8))
        #expect(page.isTruncated == true)
        #expect(page.nextContinuationToken == "tok-page-2")
        #expect(page.commonPrefixes == ["docs/2026/"])
        #expect(page.objects.count == 1)
        #expect(page.objects[0].key == "docs/readme.md")
        #expect(page.objects[0].size == 2048)
        #expect(page.objects[0].eTag == "abc123")

        let initXML = """
            <InitiateMultipartUploadResult>
              <Bucket>alpha-bucket</Bucket>
              <Key>large.bin</Key>
              <UploadId>upload-xyz-999</UploadId>
            </InitiateMultipartUploadResult>
            """
        let uploadID = try S3XMLCodec.parseInitiateMultipartUpload(data: Data(initXML.utf8))
        #expect(uploadID == "upload-xyz-999")

        let errXML = """
            <Error>
              <Code>AccessDenied</Code>
              <Message>Access Denied</Message>
            </Error>
            """
        let err = try #require(S3XMLCodec.parseErrorResponse(data: Data(errXML.utf8)))
        #expect(err.code == "AccessDenied")
        #expect(err.message == "Access Denied")

        let completeData = S3XMLCodec.buildCompleteMultipartUploadXML(parts: [
            S3CompletedPart(partNumber: 2, eTag: "\"etag2\""),
            S3CompletedPart(partNumber: 1, eTag: "etag1"),
        ])
        let completeStr = String(decoding: completeData, as: UTF8.self)
        #expect(completeStr.contains("<PartNumber>1</PartNumber>"))
        #expect(completeStr.contains("<PartNumber>2</PartNumber>"))
        let part1Idx = try #require(completeStr.range(of: "<PartNumber>1</PartNumber>")?.lowerBound)
        let part2Idx = try #require(completeStr.range(of: "<PartNumber>2</PartNumber>")?.lowerBound)
        #expect(part1Idx < part2Idx)
    }

    @Test("S3 endpoint URL building supports virtual-hosted and path-style addressing")
    func endpointURLBuildingAndSplitting() throws {
        let awsCfg = ServerConnectionConfig(
            name: "AWS",
            kind: .s3,
            host: "s3.us-west-2.amazonaws.com",
            port: 443,
            username: "AKIA",
            useTLS: true,
            s3Region: "us-west-2",
            s3Bucket: "my-bucket",
            s3UsePathStyle: false
        )
        let virtualURL = try #require(
            S3Client.buildEndpointURL(config: awsCfg, bucket: "my-bucket", key: "folder/file name.txt")
        )
        #expect(virtualURL.scheme == "https")
        #expect(virtualURL.host == "my-bucket.s3.us-west-2.amazonaws.com")
        #expect(virtualURL.path == "/folder/file name.txt")

        let minioCfg = ServerConnectionConfig(
            name: "MinIO",
            kind: .s3,
            host: "127.0.0.1",
            port: 9000,
            username: "minioadmin",
            useTLS: false,
            s3Region: "us-east-1",
            s3Bucket: "local-bucket",
            s3UsePathStyle: true
        )
        let pathURL = try #require(
            S3Client.buildEndpointURL(config: minioCfg, bucket: "local-bucket", key: "a/b.bin")
        )
        #expect(pathURL.scheme == "http")
        #expect(pathURL.host == "127.0.0.1")
        #expect(pathURL.port == 9000)
        #expect(pathURL.path == "/local-bucket/a/b.bin")

        let splitConfigured = S3Client.splitBucketAndKey(config: awsCfg, remotePath: "/sub/item.txt")
        #expect(splitConfigured.bucket == "my-bucket")
        #expect(splitConfigured.key == "sub/item.txt")

        let bucketlessCfg = ServerConnectionConfig(
            name: "AllBuckets",
            kind: .s3,
            host: "s3.amazonaws.com",
            port: 443,
            username: "AKIA",
            useTLS: true
        )
        let splitBucketless = S3Client.splitBucketAndKey(config: bucketlessCfg, remotePath: "/my-bucket/sub/item.txt")
        #expect(splitBucketless.bucket == "my-bucket")
        #expect(splitBucketless.key == "sub/item.txt")
    }

    @Test("ServerConnectionConfig decodes legacy JSON without S3 fields and round-trips S3 config")
    func serverConnectionConfigBackwardCompatibility() throws {
        let legacyJSON = """
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Legacy DAV",
              "kind": "WebDAV",
              "host": "dav.example.com",
              "port": 443,
              "username": "alice",
              "basePath": "/files",
              "useTLS": true,
              "passwordKeychainKey": "gotoo-server-11111111-1111-1111-1111-111111111111"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.kind == .webdav)
        #expect(decodedLegacy.s3Region == nil)
        #expect(decodedLegacy.s3Bucket == nil)
        #expect(decodedLegacy.s3UsePathStyle == false)
        #expect(decodedLegacy.s3SessionTokenKeychainKey == nil)
        #expect(decodedLegacy.effectiveS3Region == "us-east-1")

        let s3Cfg = ServerConnectionConfig(
            name: "R2 Bucket",
            kind: .s3,
            host: "acct.r2.cloudflarestorage.com",
            port: 443,
            username: "access-key",
            basePath: "/assets",
            useTLS: true,
            s3Region: "auto",
            s3Bucket: "media",
            s3UsePathStyle: true
        )
        let encoded = try JSONEncoder().encode(s3Cfg)
        let roundTripped = try JSONDecoder().decode(ServerConnectionConfig.self, from: encoded)
        #expect(roundTripped.kind == .s3)
        #expect(roundTripped.s3Region == "auto")
        #expect(roundTripped.s3Bucket == "media")
        #expect(roundTripped.s3UsePathStyle == true)
    }

    @Test("S3Client.loadCredentials honors in-memory sessionTokenOverride without mutating Keychain")
    func loadCredentialsSessionTokenOverride() {
        let cfg = ServerConnectionConfig(
            name: "STS Test",
            kind: .s3,
            host: "s3.us-east-1.amazonaws.com",
            port: 443,
            username: "ASIAEXAMPLE",
            basePath: "/",
            useTLS: true,
            s3Region: "us-east-1"
        )
        defer {
            S3Client.deleteCredentials(for: cfg)
        }

        // Unsaved config with in-memory override does not write to Keychain
        let unsavedCreds = S3Client.loadCredentials(
            for: cfg,
            passwordOverride: "secret-in-memory",
            sessionTokenOverride: "  FwoG-in-memory-token  "
        )
        #expect(unsavedCreds.accessKeyID == "ASIAEXAMPLE")
        #expect(unsavedCreds.secretAccessKey == "secret-in-memory")
        #expect(unsavedCreds.sessionToken == "FwoG-in-memory-token")
        #expect(S3Client.loadSessionToken(for: cfg) == nil)

        // Saved Keychain token is overridden when an explicit non-nil sessionTokenOverride is provided
        _ = S3Client.saveSessionToken("stored-keychain-token", for: cfg)
        let rotatedCreds = S3Client.loadCredentials(
            for: cfg,
            passwordOverride: "secret-in-memory",
            sessionTokenOverride: "rotated-field-token"
        )
        #expect(rotatedCreds.sessionToken == "rotated-field-token")

        // Empty non-nil override clears the token rather than falling back to stale Keychain value
        let clearedCreds = S3Client.loadCredentials(
            for: cfg,
            passwordOverride: "secret-in-memory",
            sessionTokenOverride: "   "
        )
        #expect(clearedCreds.sessionToken == nil)

        // Nil override falls back to Keychain
        let fallbackCreds = S3Client.loadCredentials(
            for: cfg,
            passwordOverride: "secret-in-memory"
        )
        #expect(fallbackCreds.sessionToken == "stored-keychain-token")
    }

    @Test("S3ProviderPreset detects template hosts and infers presets from saved host settings")
    func providerPresetTemplateAndInference() {
        #expect(S3ProviderPreset.cloudflareR2.isTemplateHost == true)
        #expect(S3ProviderPreset.awsS3.isTemplateHost == false)
        #expect(S3ProviderPreset.minio.isTemplateHost == false)
        #expect(S3ProviderPreset.custom.isTemplateHost == false)

        #expect(S3ProviderPreset.infer(from: "s3.us-west-2.amazonaws.com") == .awsS3)
        #expect(S3ProviderPreset.infer(from: "s3.amazonaws.com") == .awsS3)
        #expect(S3ProviderPreset.infer(from: "acct123.r2.cloudflarestorage.com") == .cloudflareR2)
        #expect(S3ProviderPreset.infer(from: "s3.us-west-004.backblazeb2.com") == .backblazeB2)
        #expect(S3ProviderPreset.infer(from: "sgp1.digitaloceanspaces.com") == .digitalOceanSpaces)
        #expect(S3ProviderPreset.infer(from: "s3.eu-central-1.wasabisys.com") == .wasabi)
        #expect(S3ProviderPreset.infer(from: "127.0.0.1", port: 9000) == .minio)
        #expect(S3ProviderPreset.infer(from: "minio.internal.local", port: 443) == .minio)
        #expect(S3ProviderPreset.infer(from: "storage.example.org", port: 443) == .custom)
    }

    @Test("S3Client.makeURLSession attaches WebDAVSessionDelegate when useTLS and allowInsecureTLS are enabled")
    func makeURLSessionAttachesInsecureTLSDelegate() throws {
        let insecureCfg = ServerConnectionConfig(
            name: "MinIO HTTPS",
            kind: .s3,
            host: "minio.local",
            port: 9000,
            username: "minioadmin",
            basePath: "/",
            useTLS: true,
            allowInsecureTLS: true,
            s3Region: "us-east-1",
            s3UsePathStyle: true
        )
        let strictCfg = ServerConnectionConfig(
            name: "AWS S3",
            kind: .s3,
            host: "s3.us-east-1.amazonaws.com",
            port: 443,
            username: "AKIAEXAMPLE",
            basePath: "/",
            useTLS: true,
            allowInsecureTLS: false,
            s3Region: "us-east-1"
        )
        let request = URLRequest(url: try #require(URL(string: "https://minio.local:9000/")))
        let insecureSession = S3Client.makeURLSession(for: request, config: insecureCfg, tailscaleRoute: nil)
        defer { insecureSession.finishTasksAndInvalidate() }
        let hasInsecureDelegate = insecureSession.delegate is WebDAVSessionDelegate
        #expect(hasInsecureDelegate == true)

        let strictRequest = URLRequest(url: try #require(URL(string: "https://s3.us-east-1.amazonaws.com/")))
        let strictSession = S3Client.makeURLSession(for: strictRequest, config: strictCfg, tailscaleRoute: nil)
        defer { strictSession.finishTasksAndInvalidate() }
        #expect(strictSession.delegate == nil)
    }
}

// MARK: - CloudLocationURL, DropboxClient, OneDriveClient & CloudDriveService Tests

@Suite("Dropbox, OneDrive, and CloudDriveService Tests")
struct CloudProvidersUnitTests {

    @Test("CloudLocationURL round-trips Dropbox and OneDrive URLs")
    func cloudLocationURLRoundTrip() throws {
        let accountID = UUID()

        let dbxURL = CloudLocationURL.make(
            provider: .dropbox,
            accountID: accountID,
            remoteID: "/Documents/report.pdf"
        )
        let parsedDbx = try #require(CloudLocationURL.parse(dbxURL))
        #expect(parsedDbx.provider == .dropbox)
        #expect(parsedDbx.accountID == accountID)
        #expect(parsedDbx.remoteID == "/Documents/report.pdf")

        let odURL = CloudLocationURL.make(
            provider: .oneDrive,
            accountID: accountID,
            remoteID: "01BYE5RZ6QN3ZWBTUFOFD3GSPGOHDJD36K"
        )
        let parsedOD = try #require(CloudLocationURL.parse(odURL))
        #expect(parsedOD.provider == .oneDrive)
        #expect(parsedOD.accountID == accountID)
        #expect(parsedOD.remoteID == "01BYE5RZ6QN3ZWBTUFOFD3GSPGOHDJD36K")
    }

    @Test("DropboxClient encodes non-ASCII Dropbox-API-Arg safely as ASCII JSON")
    func dropboxAPIArgEncoding() throws {
        let encoded = try DropboxClient.encodeDropboxAPIArg(["path": "/文档/报告.pdf"])
        #expect(encoded.allSatisfy { $0.isASCII })
        #expect(encoded.contains("\\u"))
    }

    @Test("DropboxClient supports quota, paginated listDirectory, CRUD, search, download, upload, and 401 refresh")
    func dropboxClientEndToEndMocked() async throws {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let client = DropboxClient(transport: transport, secretStore: secrets)
        let account = CloudDriveAccount(
            provider: .dropbox,
            displayName: "Work Dropbox",
            customClientID: "dbx-app-key"
        )
        let initialToken = CloudOAuthToken(
            accessToken: "expired-token",
            refreshToken: "valid-refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        )
        #expect(client.saveToken(initialToken, accountID: account.id))

        transport.sendHandler = { request, _ in
            let url = request.url!
            let path = url.path

            if path == "/oauth2/token" {
                let json = #"{"access_token":"fresh-token","expires_in":14400,"token_type":"bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url, statusCode: 200))
            }

            if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired-token" {
                return (Data(#"{"error_summary":"expired_access_token/"}"#.utf8), makeHTTPResponse(url: url, statusCode: 401))
            }

            switch path {
            case "/2/users/get_space_usage":
                let json = #"{"used":1024,"allocation":{".tag":"individual","allocated":1048576}}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/users/get_current_account":
                let json = #"{"email":"alice@dropbox.example"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/list_folder":
                let json = """
                    {
                      "entries": [
                        {".tag":"folder","id":"id:f1","name":"Projects","path_display":"/Projects"}
                      ],
                      "cursor": "cur-1",
                      "has_more": true
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/list_folder/continue":
                let json = """
                    {
                      "entries": [
                        {".tag":"file","id":"id:file1","name":"notes.txt","path_display":"/notes.txt","size":42,"server_modified":"2026-04-01T08:00:00Z"}
                      ],
                      "cursor": "cur-2",
                      "has_more": false
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/create_folder_v2":
                let json = #"{"metadata":{"id":"id:newdir","name":"NewDir","path_display":"/NewDir"}}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/move_v2":
                let json = #"{"metadata":{".tag":"file","id":"id:file1","name":"renamed.txt","path_display":"/renamed.txt"}}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/copy_v2":
                let json = #"{"metadata":{".tag":"file","id":"id:copy1","name":"copy.txt","path_display":"/copy.txt","size":42}}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            case "/2/files/delete_v2":
                return (Data("{}".utf8), makeHTTPResponse(url: url))
            case "/2/files/search_v2":
                let json = """
                    {
                      "matches": [
                        {
                          "metadata": {
                            ".tag": "metadata",
                            "metadata": {".tag":"file","id":"id:s1","name":"budget.xlsx","path_display":"/budget.xlsx","size":99}
                          }
                        }
                      ]
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            default:
                return (Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 404))
            }
        }

        // First call triggers 401 -> token refresh -> retry with fresh-token
        let quota = try await client.fetchQuota(account: account)
        #expect(quota.usedBytes == 1024)
        #expect(quota.totalBytes == 1_048_576)
        #expect(quota.accountEmailOrName == "alice@dropbox.example")
        #expect(client.loadToken(accountID: account.id)?.accessToken == "fresh-token")

        let listed = try await client.listDirectory(account: account, folderID: "")
        #expect(listed.count == 2)
        #expect(listed[0].isDirectory == true)
        #expect(listed[0].name == "Projects")
        #expect(listed[1].name == "notes.txt")
        #expect(listed[1].fileSize == 42)

        let created = try await client.createFolder(account: account, parentFolderID: "", name: "NewDir")
        #expect(created.isDirectory == true)
        #expect(created.name == "NewDir")

        try await client.rename(account: account, fileID: "/notes.txt", newName: "renamed.txt")
        try await client.move(account: account, fileID: "/renamed.txt", toParentID: "/Projects")
        let copied = try await client.copy(
            account: account,
            fileID: "/Projects/renamed.txt",
            toParentID: "",
            newName: "copy.txt"
        )
        #expect(copied.name == "copy.txt")
        try await client.trash(account: account, fileID: "/copy.txt")

        let searched = try await client.search(account: account, query: "budget")
        #expect(searched.count == 1)
        #expect(searched[0].name == "budget.xlsx")

        transport.downloadHandler = { request, destination, progress in
            #expect(request.value(forHTTPHeaderField: "Dropbox-API-Arg") != nil)
            do {
                try Data("hello-dbx".utf8).write(to: destination)
                progress(1.0, 9, 9)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dlDest = tempDir.appendingPathComponent("out.txt")
        let dlRes = await client.downloadFile(
            account: account,
            fileID: "/notes.txt",
            filename: "notes.txt",
            mimeType: nil,
            to: dlDest,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        if case .failure(let err) = dlRes {
            Issue.record("Dropbox download failed: \(err.message)")
        }
        #expect(try String(contentsOf: dlDest, encoding: .utf8) == "hello-dbx")

        let uploadSrc = tempDir.appendingPathComponent("up.txt")
        try Data("upload-payload".utf8).write(to: uploadSrc)
        transport.uploadHandler = { request, _, _, _ in
            #expect(request.url?.path == "/2/files/upload")
            let json = #"{"id":"id:up1","name":"up.txt","path_display":"/up.txt","size":14}"#
            return .success((Data(json.utf8), makeHTTPResponse(url: request.url!)))
        }
        let uploadRes = await client.uploadFile(
            account: account,
            localURL: uploadSrc,
            parentFolderID: "",
            filename: "up.txt",
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let uploaded = try uploadRes.get()
        #expect(uploaded.name == "up.txt")
        #expect(uploaded.fileSize == 14)
    }

    @Test("OneDriveClient supports quota, @odata.nextLink pagination, CRUD, search, download, upload, and 401 refresh")
    func oneDriveClientEndToEndMocked() async throws {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let client = OneDriveClient(transport: transport, secretStore: secrets)
        let account = CloudDriveAccount(
            provider: .oneDrive,
            displayName: "Work OneDrive",
            customClientID: "entra-client-id"
        )
        let initialToken = CloudOAuthToken(
            accessToken: "stale-od-token",
            refreshToken: "valid-od-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        )
        #expect(client.saveToken(initialToken, accountID: account.id))

        transport.sendHandler = { request, _ in
            let url = request.url!
            let abs = url.absoluteString

            if abs.contains("/oauth2/v2.0/token") {
                let json = #"{"access_token":"fresh-od-token","expires_in":3600,"token_type":"Bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }

            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-od-token" {
                return (Data(#"{"error":{"code":"InvalidAuthenticationToken"}}"#.utf8), makeHTTPResponse(url: url, statusCode: 401))
            }

            if url.path == "/v1.0/me/drive" {
                let json = """
                    {
                      "quota": {"used": 2048, "total": 5368709120},
                      "owner": {"user": {"displayName": "Bob OneDrive"}}
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if request.httpMethod == "POST" && url.path.hasSuffix("/children") {
                let json = #"{"id":"folder-new","name":"Archive","folder":{"childCount":0}}"#
                return (Data(json.utf8), makeHTTPResponse(url: url, statusCode: 201))
            }
            if request.httpMethod == "GET" && abs.contains("/children") && !abs.contains("skiptoken=page2") {
                let json = """
                    {
                      "value": [
                        {"id":"folder-1","name":"Docs","folder":{"childCount":2}}
                      ],
                      "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/drive/root/children?skiptoken=page2"
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if request.httpMethod == "GET" && abs.contains("skiptoken=page2") {
                let json = """
                    {
                      "value": [
                        {"id":"file-1","name":"deck.pptx","size":4096,"file":{"mimeType":"application/vnd.ms-powerpoint"},"lastModifiedDateTime":"2026-04-02T09:30:00Z"}
                      ]
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if request.httpMethod == "PATCH" {
                let json = #"{"id":"file-1","name":"deck-v2.pptx","size":4096}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if request.httpMethod == "POST" && url.path.hasSuffix("/copy") {
                return (
                    Data(),
                    makeHTTPResponse(
                        url: url,
                        statusCode: 202,
                        headers: ["Location": "https://graph.microsoft.com/v1.0/me/drive/operations/op1"]
                    )
                )
            }
            if request.httpMethod == "DELETE" {
                return (Data(), makeHTTPResponse(url: url, statusCode: 204))
            }
            if url.path.contains("/search(") {
                let json = """
                    {
                      "value": [
                        {"id":"file-2","name":"invoice.pdf","size":1234,"file":{"mimeType":"application/pdf"}}
                      ]
                    }
                    """
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            return (Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 404))
        }

        let quota = try await client.fetchQuota(account: account)
        #expect(quota.usedBytes == 2048)
        #expect(quota.totalBytes == 5_368_709_120)
        #expect(quota.accountEmailOrName == "Bob OneDrive")
        #expect(client.loadToken(accountID: account.id)?.accessToken == "fresh-od-token")

        let listed = try await client.listDirectory(account: account, folderID: "root")
        #expect(listed.count == 2)
        #expect(listed[0].isDirectory == true)
        #expect(listed[0].name == "Docs")
        #expect(listed[1].name == "deck.pptx")
        #expect(listed[1].fileSize == 4096)

        let created = try await client.createFolder(account: account, parentFolderID: "root", name: "Archive")
        #expect(created.isDirectory == true)
        #expect(created.name == "Archive")

        try await client.rename(account: account, fileID: "file-1", newName: "deck-v2.pptx")
        try await client.move(account: account, fileID: "file-1", toParentID: "folder-1")
        let copied = try await client.copy(account: account, fileID: "file-1", toParentID: "root", newName: "deck-copy.pptx")
        #expect(copied.name == "deck-copy.pptx")
        try await client.trash(account: account, fileID: "file-1")

        let searched = try await client.search(account: account, query: "invoice")
        #expect(searched.count == 1)
        #expect(searched[0].name == "invoice.pdf")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("od-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        transport.downloadHandler = { request, destination, progress in
            #expect(request.url?.path.hasSuffix("/content") == true)
            do {
                try Data("hello-od".utf8).write(to: destination)
                progress(1.0, 8, 8)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }
        let dlDest = tempDir.appendingPathComponent("od.txt")
        let dlRes = await client.downloadFile(
            account: account,
            fileID: "file-2",
            filename: "invoice.pdf",
            mimeType: "application/pdf",
            to: dlDest,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        if case .failure(let err) = dlRes {
            Issue.record("OneDrive download failed: \(err.message)")
        }
        #expect(try String(contentsOf: dlDest, encoding: .utf8) == "hello-od")

        let uploadSrc = tempDir.appendingPathComponent("small.txt")
        try Data("od-upload".utf8).write(to: uploadSrc)
        transport.uploadHandler = { request, _, _, _ in
            #expect(request.httpMethod == "PUT")
            let json = #"{"id":"file-up","name":"small.txt","size":9,"file":{"mimeType":"text/plain"}}"#
            return .success((Data(json.utf8), makeHTTPResponse(url: request.url!, statusCode: 201)))
        }
        let uploadRes = await client.uploadFile(
            account: account,
            localURL: uploadSrc,
            parentFolderID: "root",
            filename: "small.txt",
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let uploaded = try uploadRes.get()
        #expect(uploaded.name == "small.txt")
        #expect(uploaded.fileSize == 9)
    }

    @Test("DropboxClient uploadChunkedFile streams multi-chunk uploads and handles EOF cleanly")
    func dropboxClientChunkedUploadMultiChunkAndEOF() async throws {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let client = DropboxClient(transport: transport, secretStore: secrets)
        let account = CloudDriveAccount(
            provider: .dropbox,
            displayName: "Chunked Dropbox",
            customClientID: "dbx-chunk-key"
        )
        let token = CloudOAuthToken(
            accessToken: "valid-dbx-token",
            refreshToken: "valid-dbx-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        )
        #expect(client.saveToken(token, accountID: account.id))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-chunked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("0123456789".utf8)
        let uploadSrc = tempDir.appendingPathComponent("large.bin")
        try payload.write(to: uploadSrc)

        transport.uploadHandler = { request, _, _, _ in
            let url = request.url!
            switch url.path {
            case "/2/files/upload_session/start":
                let json = #"{"session_id":"sess-1"}"#
                return .success((Data(json.utf8), makeHTTPResponse(url: url)))
            case "/2/files/upload_session/append_v2":
                return .success((Data("null".utf8), makeHTTPResponse(url: url)))
            case "/2/files/upload_session/finish":
                let json = #"{"id":"id:chunked1","name":"large.bin","path_display":"/large.bin","size":10}"#
                return .success((Data(json.utf8), makeHTTPResponse(url: url)))
            default:
                return .success((Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 404)))
            }
        }

        let chunkedRes = try await client.uploadChunkedFile(
            account: account,
            localURL: uploadSrc,
            fileSize: Int64(payload.count),
            targetPath: "/large.bin",
            targetName: "large.bin",
            chunkSize: 4,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let uploaded = try chunkedRes.get()
        #expect(uploaded.name == "large.bin")
        #expect(uploaded.fileSize == 10)

        let captured = transport.requests
        #expect(captured.count == 3)
        #expect(captured[0].request.url?.path == "/2/files/upload_session/start")
        #expect(captured[1].request.url?.path == "/2/files/upload_session/append_v2")
        #expect(captured[2].request.url?.path == "/2/files/upload_session/finish")

        let reassembled = captured.reduce(into: Data()) { acc, item in
            if let body = item.bodyData {
                acc.append(body)
            }
        }
        #expect(reassembled == payload)
        #expect(captured[0].bodyData == Data("0123".utf8))
        #expect(captured[1].bodyData == Data("4567".utf8))
        #expect(captured[2].bodyData == Data("89".utf8))

        // Immediate EOF on an empty file should coalesce nil from FileHandle.read(upToCount:) to empty Data()
        // and break cleanly out of the append loop when declared fileSize exceeds available bytes.
        let emptyTransport = StubCloudTransport()
        let emptyClient = DropboxClient(transport: emptyTransport, secretStore: secrets)
        emptyTransport.uploadHandler = { request, _, _, _ in
            let url = request.url!
            if url.path == "/2/files/upload_session/start" {
                return .success((Data(#"{"session_id":"sess-eof"}"#.utf8), makeHTTPResponse(url: url)))
            }
            return .success((Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 404)))
        }
        let emptySrc = tempDir.appendingPathComponent("empty.bin")
        try Data().write(to: emptySrc)
        let eofRes = try await emptyClient.uploadChunkedFile(
            account: account,
            localURL: emptySrc,
            fileSize: 8,
            targetPath: "/empty.bin",
            targetName: "empty.bin",
            chunkSize: 4,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let eofEntry = try eofRes.get()
        #expect(eofEntry.name == "empty.bin")
        #expect(emptyTransport.requests.count == 1)
        #expect(emptyTransport.requests[0].bodyData == Data())
    }

    @Test("OneDriveClient uploadResumableSession streams multi-chunk uploads and handles EOF cleanly")
    func oneDriveClientResumableUploadMultiChunkAndEOF() async throws {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let client = OneDriveClient(transport: transport, secretStore: secrets)
        let account = CloudDriveAccount(
            provider: .oneDrive,
            displayName: "Chunked OneDrive",
            customClientID: "entra-chunk-id"
        )
        let token = CloudOAuthToken(
            accessToken: "valid-od-token",
            refreshToken: "valid-od-refresh",
            expiresAt: Date().addingTimeInterval(3600)
        )
        #expect(client.saveToken(token, accountID: account.id))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("od-chunked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("abcdefghij".utf8)
        let uploadSrc = tempDir.appendingPathComponent("large.bin")
        try payload.write(to: uploadSrc)

        transport.sendHandler = { request, _ in
            let url = request.url!
            if request.httpMethod == "POST" && url.path.hasSuffix(":/createUploadSession") {
                let json = #"{"uploadUrl":"https://api.onedrive.com/upload/session-1"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            return (Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 404))
        }
        transport.uploadHandler = { request, _, _, _ in
            let url = request.url!
            if request.value(forHTTPHeaderField: "Content-Range") == "bytes 8-9/10" {
                let json = #"{"id":"file-chunked","name":"large.bin","size":10,"file":{"mimeType":"application/octet-stream"}}"#
                return .success((Data(json.utf8), makeHTTPResponse(url: url, statusCode: 201)))
            }
            return .success((Data(#"{"nextExpectedRanges":["4-"]}"#.utf8), makeHTTPResponse(url: url, statusCode: 202)))
        }

        let chunkedRes = try await client.uploadResumableSession(
            account: account,
            localURL: uploadSrc,
            fileSize: Int64(payload.count),
            parentFolderID: "root",
            targetName: "large.bin",
            chunkSize: 4,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let uploaded = try chunkedRes.get()
        #expect(uploaded.name == "large.bin")
        #expect(uploaded.fileSize == 10)

        let putRequests = transport.requests.filter { $0.request.httpMethod == "PUT" }
        #expect(putRequests.count == 3)
        #expect(putRequests[0].request.value(forHTTPHeaderField: "Content-Range") == "bytes 0-3/10")
        #expect(putRequests[1].request.value(forHTTPHeaderField: "Content-Range") == "bytes 4-7/10")
        #expect(putRequests[2].request.value(forHTTPHeaderField: "Content-Range") == "bytes 8-9/10")

        let reassembled = putRequests.reduce(into: Data()) { acc, item in
            if let body = item.bodyData {
                acc.append(body)
            }
        }
        #expect(reassembled == payload)

        // Early EOF when the file on disk is shorter than declared fileSize should break cleanly out of the loop.
        let eofTransport = StubCloudTransport()
        let eofClient = OneDriveClient(transport: eofTransport, secretStore: secrets)
        eofTransport.sendHandler = { request, _ in
            let url = request.url!
            let json = #"{"uploadUrl":"https://api.onedrive.com/upload/session-eof"}"#
            return (Data(json.utf8), makeHTTPResponse(url: url))
        }
        eofTransport.uploadHandler = { request, _, _, _ in
            return .success((Data("{}".utf8), makeHTTPResponse(url: request.url!, statusCode: 202)))
        }
        let shortSrc = tempDir.appendingPathComponent("short.bin")
        try Data("abcd".utf8).write(to: shortSrc)
        let eofRes = try await eofClient.uploadResumableSession(
            account: account,
            localURL: shortSrc,
            fileSize: 12,
            parentFolderID: "root",
            targetName: "short.bin",
            chunkSize: 4,
            onProgress: { _, _, _ in },
            onTaskCreated: { _ in }
        )
        let eofEntry = try eofRes.get()
        #expect(eofEntry.name == "short.bin")
        let eofPuts = eofTransport.requests.filter { $0.request.httpMethod == "PUT" }
        #expect(eofPuts.count == 1)
        #expect(eofPuts[0].bodyData == Data("abcd".utf8))
    }

    @MainActor
    @Test("CloudDriveService dispatches polymorphically for Dropbox and OneDrive backends")
    func cloudDriveServicePolymorphicRouting() async throws {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let service = CloudDriveService(
            transport: transport,
            secretStore: secrets
        )

        let dbxAccount = CloudDriveAccount(provider: .dropbox, displayName: "DBX")
        let odAccount = CloudDriveAccount(provider: .oneDrive, displayName: "OD")
        #expect(service.saveDirectAccessToken(account: dbxAccount, accessToken: "t-dbx"))
        #expect(service.saveDirectAccessToken(account: odAccount, accessToken: "t-od"))
        #expect(service.hasCredentialsOrToken(for: dbxAccount))
        #expect(service.hasCredentialsOrToken(for: odAccount))

        transport.sendHandler = { request, _ in
            let url = request.url!
            if url.host == "api.dropboxapi.com" {
                let json = #"{"entries":[],"cursor":"c","has_more":false}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            let json = #"{"value":[]}"#
            return (Data(json.utf8), makeHTTPResponse(url: url))
        }

        let dbxList = await service.listDirectory(account: dbxAccount, folderID: "")
        if case .failure(let err) = dbxList {
            Issue.record("Service Dropbox listDirectory failed: \(err.message)")
        }
        let odList = await service.listDirectory(account: odAccount, folderID: "root")
        if case .failure(let err) = odList {
            Issue.record("Service OneDrive listDirectory failed: \(err.message)")
        }

        service.signOutAccount(dbxAccount)
        service.signOutAccount(odAccount)
        #expect(!service.hasCredentialsOrToken(for: dbxAccount))
        #expect(!service.hasCredentialsOrToken(for: odAccount))
    }

    @Test("DropboxClient and OneDriveClient coalesce concurrent 401 token refreshes into 1 refresh request")
    func dropboxAndOneDriveCoalesceConcurrent401TokenRefreshes() async throws {
        // 1. Dropbox concurrent 401 refresh coalescing
        let dbxTransport = StubCloudTransport()
        let dbxSecrets = StubCloudSecretStore()
        let dbxClient = DropboxClient(
            transport: dbxTransport,
            secretStore: dbxSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let dbxAccount = CloudDriveAccount(
            provider: .dropbox,
            displayName: "Dropbox SingleFlight",
            customClientID: "dbx-sf-id"
        )
        #expect(
            dbxClient.saveToken(
                CloudOAuthToken(
                    accessToken: "stale-dbx-tok",
                    refreshToken: "ref-dbx-tok",
                    expiresAt: Date().addingTimeInterval(3600)
                ),
                accountID: dbxAccount.id
            )
        )

        let dbxRefreshCalls = OSAllocatedUnfairLock(initialState: 0)
        dbxTransport.sendHandler = { request, _ in
            let url = request.url!
            if url.path == "/oauth2/token" {
                try? await Task.sleep(for: .milliseconds(30))
                let n = dbxRefreshCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                let json = #"{"access_token":"fresh-dbx-tok-\#(n)","expires_in":14400,"token_type":"bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer stale-dbx-tok" {
                return (Data(#"{"error_summary":"expired_access_token/"}"#.utf8), makeHTTPResponse(url: url, statusCode: 401))
            }
            #expect(auth == "Bearer fresh-dbx-tok-1")
            return (Data("{}".utf8), makeHTTPResponse(url: url))
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...12 {
                group.addTask {
                    try await dbxClient.trash(account: dbxAccount, fileID: "/file-\(i).txt")
                }
            }
            try await group.waitForAll()
        }
        #expect(dbxRefreshCalls.withLock { $0 } == 1)
        #expect(dbxClient.loadToken(accountID: dbxAccount.id)?.accessToken == "fresh-dbx-tok-1")

        // 2. OneDrive concurrent 401 refresh coalescing
        let odTransport = StubCloudTransport()
        let odSecrets = StubCloudSecretStore()
        let odClient = OneDriveClient(
            transport: odTransport,
            secretStore: odSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 1, baseDelay: 0)
        )
        let odAccount = CloudDriveAccount(
            provider: .oneDrive,
            displayName: "OneDrive SingleFlight",
            customClientID: "od-sf-id"
        )
        #expect(
            odClient.saveToken(
                CloudOAuthToken(
                    accessToken: "stale-od-tok",
                    refreshToken: "ref-od-tok",
                    expiresAt: Date().addingTimeInterval(3600)
                ),
                accountID: odAccount.id
            )
        )

        let odRefreshCalls = OSAllocatedUnfairLock(initialState: 0)
        odTransport.sendHandler = { request, _ in
            let url = request.url!
            if url.absoluteString.contains("/oauth2/v2.0/token") {
                try? await Task.sleep(for: .milliseconds(30))
                let n = odRefreshCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                let json = #"{"access_token":"fresh-od-tok-\#(n)","expires_in":3600,"token_type":"Bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer stale-od-tok" {
                return (Data(#"{"error":{"code":"InvalidAuthenticationToken"}}"#.utf8), makeHTTPResponse(url: url, statusCode: 401))
            }
            #expect(auth == "Bearer fresh-od-tok-1")
            return (Data(), makeHTTPResponse(url: url, statusCode: 204))
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...12 {
                group.addTask {
                    try await odClient.trash(account: odAccount, fileID: "item-\(i)")
                }
            }
            try await group.waitForAll()
        }
        #expect(odRefreshCalls.withLock { $0 } == 1)
        #expect(odClient.loadToken(accountID: odAccount.id)?.accessToken == "fresh-od-tok-1")
    }

    @Test("DropboxClient and OneDriveClient retry transient token exchange and refresh failures")
    func dropboxAndOneDriveRetryTransientTokenRequests() async throws {
        // 1. Dropbox token exchange and refresh retries
        let dbxTransport = StubCloudTransport()
        let dbxSecrets = StubCloudSecretStore()
        let dbxClient = DropboxClient(
            transport: dbxTransport,
            secretStore: dbxSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 3, baseDelay: 0)
        )
        let dbxAccount = CloudDriveAccount(
            provider: .dropbox,
            displayName: "Dropbox Retry",
            customClientID: "dbx-retry-id"
        )

        let dbxAttempts = OSAllocatedUnfairLock(initialState: 0)
        dbxTransport.sendHandler = { request, _ in
            let url = request.url!
            let attempt = dbxAttempts.withLock { value -> Int in
                value += 1
                return value
            }
            if attempt == 1 {
                return (Data("service unavailable".utf8), makeHTTPResponse(url: url, statusCode: 503))
            }
            if attempt == 2 {
                let json = #"{"access_token":"dbx-exchanged","refresh_token":"dbx-ref","expires_in":3600,"token_type":"bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if attempt == 3 {
                return (Data("rate limited".utf8), makeHTTPResponse(url: url, statusCode: 429))
            }
            let json = #"{"access_token":"dbx-refreshed","expires_in":3600,"token_type":"bearer"}"#
            return (Data(json.utf8), makeHTTPResponse(url: url))
        }

        let dbxExchanged = try await dbxClient.exchangeAuthorizationCode(
            code: "auth-code",
            clientID: "dbx-retry-id",
            clientSecret: nil,
            redirectURI: "http://127.0.0.1:8080/oauth2callback",
            codeVerifier: "verifier-123"
        )
        #expect(dbxExchanged.accessToken == "dbx-exchanged")
        #expect(dbxExchanged.refreshToken == "dbx-ref")
        #expect(dbxClient.saveToken(dbxExchanged, accountID: dbxAccount.id))

        let dbxRefreshed = try await dbxClient.refreshAccessToken(account: dbxAccount, existingToken: dbxExchanged)
        #expect(dbxRefreshed.accessToken == "dbx-refreshed")
        #expect(dbxRefreshed.refreshToken == "dbx-ref")
        #expect(dbxAttempts.withLock { $0 } == 4)

        // 2. OneDrive token exchange and refresh retries
        let odTransport = StubCloudTransport()
        let odSecrets = StubCloudSecretStore()
        let odClient = OneDriveClient(
            transport: odTransport,
            secretStore: odSecrets,
            retryPolicy: CloudRetryPolicy(maxAttempts: 3, baseDelay: 0)
        )
        let odAccount = CloudDriveAccount(
            provider: .oneDrive,
            displayName: "OneDrive Retry",
            customClientID: "od-retry-id"
        )

        let odAttempts = OSAllocatedUnfairLock(initialState: 0)
        odTransport.sendHandler = { request, _ in
            let url = request.url!
            let attempt = odAttempts.withLock { value -> Int in
                value += 1
                return value
            }
            if attempt == 1 {
                return (Data("service unavailable".utf8), makeHTTPResponse(url: url, statusCode: 503))
            }
            if attempt == 2 {
                let json = #"{"access_token":"od-exchanged","refresh_token":"od-ref","expires_in":3600,"token_type":"Bearer"}"#
                return (Data(json.utf8), makeHTTPResponse(url: url))
            }
            if attempt == 3 {
                return (Data("rate limited".utf8), makeHTTPResponse(url: url, statusCode: 429))
            }
            let json = #"{"access_token":"od-refreshed","expires_in":3600,"token_type":"Bearer"}"#
            return (Data(json.utf8), makeHTTPResponse(url: url))
        }

        let odExchanged = try await odClient.exchangeAuthorizationCode(
            code: "auth-code",
            clientID: "od-retry-id",
            clientSecret: nil,
            redirectURI: "http://127.0.0.1:8080/oauth2callback",
            codeVerifier: "verifier-123"
        )
        #expect(odExchanged.accessToken == "od-exchanged")
        #expect(odExchanged.refreshToken == "od-ref")
        #expect(odClient.saveToken(odExchanged, accountID: odAccount.id))

        let odRefreshed = try await odClient.refreshAccessToken(account: odAccount, existingToken: odExchanged)
        #expect(odRefreshed.accessToken == "od-refreshed")
        #expect(odRefreshed.refreshToken == "od-ref")
        #expect(odAttempts.withLock { $0 } == 4)
    }

    @Test("All four cloud clients preserve exact Keychain keys and trim loaded client secrets")
    func cloudClientsPreserveKeychainKeysAndTrimClientSecrets() {
        let transport = StubCloudTransport()
        let secrets = StubCloudSecretStore()
        let dbxID = UUID()
        let odID = UUID()
        let gdID = UUID()
        let panID = UUID()

        let dbxClient = DropboxClient(transport: transport, secretStore: secrets)
        let odClient = OneDriveClient(transport: transport, secretStore: secrets)
        let gdClient = GoogleDriveClient(transport: transport, secretStore: secrets)
        let panClient = Pan123Client(transport: transport, secretStore: secrets)

        let dbxToken = CloudOAuthToken(accessToken: "tok-dbx", refreshToken: "ref-dbx")
        let odToken = CloudOAuthToken(accessToken: "tok-od", refreshToken: "ref-od")
        let gdToken = CloudOAuthToken(accessToken: "tok-gd", refreshToken: "ref-gd")
        let panToken = CloudOAuthToken(accessToken: "tok-pan")

        #expect(dbxClient.saveToken(dbxToken, accountID: dbxID))
        #expect(odClient.saveToken(odToken, accountID: odID))
        #expect(gdClient.saveToken(gdToken, accountID: gdID))
        #expect(panClient.saveToken(panToken, accountID: panID))

        #expect(secrets.loadSecret(key: "dropbox.token.\(dbxID.uuidString)") != nil)
        #expect(secrets.loadSecret(key: "onedrive.token.\(odID.uuidString)") != nil)
        #expect(secrets.loadSecret(key: "cloud-\(gdID.uuidString)-token") != nil)
        #expect(secrets.loadSecret(key: "cloud-\(panID.uuidString)-token") != nil)

        #expect(dbxClient.loadToken(accountID: dbxID)?.accessToken == "tok-dbx")
        #expect(odClient.loadToken(accountID: odID)?.accessToken == "tok-od")
        #expect(gdClient.loadToken(accountID: gdID)?.accessToken == "tok-gd")
        #expect(panClient.loadToken(accountID: panID)?.accessToken == "tok-pan")

        // Verify client secret keys and whitespace trimming on load
        #expect(secrets.saveSecret("  dbx-secret \n", key: "dropbox.clientSecret.\(dbxID.uuidString)"))
        #expect(secrets.saveSecret("\t od-secret  ", key: "onedrive.clientSecret.\(odID.uuidString)"))
        #expect(secrets.saveSecret("  gd-secret\n", key: "cloud-\(gdID.uuidString)-client-secret"))

        #expect(dbxClient.loadClientSecret(accountID: dbxID) == "dbx-secret")
        #expect(odClient.loadClientSecret(accountID: odID) == "od-secret")
        #expect(gdClient.loadClientSecret(accountID: gdID) == "gd-secret")

        #expect(secrets.saveSecret("   \n\t ", key: "dropbox.clientSecret.\(dbxID.uuidString)"))
        #expect(secrets.saveSecret("   \n\t ", key: "onedrive.clientSecret.\(odID.uuidString)"))
        #expect(dbxClient.loadClientSecret(accountID: dbxID) == nil)
        #expect(odClient.loadClientSecret(accountID: odID) == nil)

        dbxClient.deleteToken(accountID: dbxID)
        dbxClient.deleteClientSecret(accountID: dbxID)
        odClient.deleteToken(accountID: odID)
        odClient.deleteClientSecret(accountID: odID)
        gdClient.deleteToken(accountID: gdID)
        gdClient.deleteClientSecret(accountID: gdID)
        panClient.deleteToken(accountID: panID)

        #expect(secrets.loadSecret(key: "dropbox.token.\(dbxID.uuidString)") == nil)
        #expect(secrets.loadSecret(key: "dropbox.clientSecret.\(dbxID.uuidString)") == nil)
        #expect(secrets.loadSecret(key: "onedrive.token.\(odID.uuidString)") == nil)
        #expect(secrets.loadSecret(key: "onedrive.clientSecret.\(odID.uuidString)") == nil)
        #expect(secrets.loadSecret(key: "cloud-\(gdID.uuidString)-token") == nil)
        #expect(secrets.loadSecret(key: "cloud-\(gdID.uuidString)-client-secret") == nil)
        #expect(secrets.loadSecret(key: "cloud-\(panID.uuidString)-token") == nil)
    }
}
