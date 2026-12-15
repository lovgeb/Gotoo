import Foundation
import Testing
@testable import GotooCore

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [(Double, Int64, Int64)] = []

    func record(_ ratio: Double, _ completed: Int64, _ expected: Int64) {
        lock.withLock {
            samples.append((ratio, completed, expected))
        }
    }

    var all: [(Double, Int64, Int64)] {
        lock.withLock { samples }
    }
}

@Suite("TransferDelegateHelpers Tests")
struct TransferDelegateHelpersTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-transfer-helpers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
    }

    @Test("finalizeDownload creates parent directories, moves file, applies quarantine, and returns byte size")
    func finalizeDownloadCreatesDirectoriesMovesAndQuarantines() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let tempFile = dir.appendingPathComponent("tmp-download.bin")
        let payload = Data("fresh-download-payload".utf8)
        try payload.write(to: tempFile)

        let destination = dir.appendingPathComponent("nested/sub/report.bin")
        let remoteURL = try #require(URL(string: "https://cdn.example.com/files/report.bin?token=secret"))
        let response = makeHTTPResponse(url: remoteURL, statusCode: 200)

        let result = TransferDelegateHelpers.finalizeDownload(
            from: tempFile,
            to: destination,
            response: response
        )

        guard case .success(let finalSize) = result else {
            Issue.record("Expected finalizeDownload to succeed, got: \(result)")
            return
        }
        #expect(finalSize == Int64(payload.count))
        #expect(try Data(contentsOf: destination) == payload)
        #expect(!FileManager.default.fileExists(atPath: tempFile.path))
        #expect(FileQuarantine.hasQuarantineAttribute(at: destination))
    }

    @Test("finalizeDownload atomically replaces existing destination file and quarantines replacement")
    func finalizeDownloadAtomicallyReplacesExistingFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("existing.txt")
        try Data("old-version".utf8).write(to: destination)

        let tempFile = dir.appendingPathComponent("incoming.txt")
        let replacementPayload = Data("new-replaced-version-payload".utf8)
        try replacementPayload.write(to: tempFile)

        let remoteURL = try #require(URL(string: "https://dav.example.com/files/existing.txt"))
        let response = makeHTTPResponse(url: remoteURL, statusCode: 200)

        let result = TransferDelegateHelpers.finalizeDownload(
            from: tempFile,
            to: destination,
            response: response
        )

        guard case .success(let finalSize) = result else {
            Issue.record("Expected atomic replacement to succeed, got: \(result)")
            return
        }
        #expect(finalSize == Int64(replacementPayload.count))
        #expect(try Data(contentsOf: destination) == replacementPayload)
        #expect(FileQuarantine.hasQuarantineAttribute(at: destination))
    }

    @Test("finalizeDownload handles non-2xx responses with optional 512-byte error snippets")
    func finalizeDownloadNon2xxErrorSnippets() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let remoteURL = try #require(URL(string: "https://api.example.com/download"))
        let destination = dir.appendingPathComponent("should-not-exist.bin")

        // 1. includeErrorBodySnippet = true trims and includes body
        let bodyFile = dir.appendingPathComponent("err-403.txt")
        try Data("  Access Denied: token expired \n".utf8).write(to: bodyFile)
        let resWithSnippet = TransferDelegateHelpers.finalizeDownload(
            from: bodyFile,
            to: destination,
            response: makeHTTPResponse(url: remoteURL, statusCode: 403),
            includeErrorBodySnippet: true
        )
        guard case .failure(let errWithSnippet) = resWithSnippet else {
            Issue.record("Expected 403 download to fail")
            return
        }
        #expect(errWithSnippet.message == "下载失败：HTTP 403 · Access Denied: token expired")
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        // 2. includeErrorBodySnippet = true truncates error body to 512 bytes
        let longBodyFile = dir.appendingPathComponent("err-500.txt")
        let longBody = String(repeating: "x", count: 600)
        try Data(longBody.utf8).write(to: longBodyFile)
        let resTruncated = TransferDelegateHelpers.finalizeDownload(
            from: longBodyFile,
            to: destination,
            response: makeHTTPResponse(url: remoteURL, statusCode: 500),
            includeErrorBodySnippet: true
        )
        guard case .failure(let errTruncated) = resTruncated else {
            Issue.record("Expected 500 download to fail")
            return
        }
        let expected512 = String(repeating: "x", count: 512)
        #expect(errTruncated.message == "下载失败：HTTP 500 · \(expected512)")

        // 3. includeErrorBodySnippet = true omits separator for whitespace-only body
        let blankBodyFile = dir.appendingPathComponent("err-404.txt")
        try Data("  \n\t ".utf8).write(to: blankBodyFile)
        let resBlank = TransferDelegateHelpers.finalizeDownload(
            from: blankBodyFile,
            to: destination,
            response: makeHTTPResponse(url: remoteURL, statusCode: 404),
            includeErrorBodySnippet: true
        )
        guard case .failure(let errBlank) = resBlank else {
            Issue.record("Expected 404 download to fail")
            return
        }
        #expect(errBlank.message == "下载失败：HTTP 404")

        // 4. includeErrorBodySnippet = false omits error body snippet
        let resNoSnippet = TransferDelegateHelpers.finalizeDownload(
            from: bodyFile,
            to: destination,
            response: makeHTTPResponse(url: remoteURL, statusCode: 403),
            includeErrorBodySnippet: false
        )
        guard case .failure(let errNoSnippet) = resNoSnippet else {
            Issue.record("Expected 403 download without snippet to fail")
            return
        }
        #expect(errNoSnippet.message == "下载失败：HTTP 403")
    }

    @Test("finalizeDownload fails closed on quarantine errors and resolves sourceURL in priority order")
    func finalizeDownloadFailsClosedOnQuarantineErrorAndResolvesSourceURL() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let responseURL = try #require(URL(string: "https://response.example.com/a.bin"))
        let currentURL = try #require(URL(string: "https://current.example.com/b.bin"))
        let originalURL = try #require(URL(string: "https://original.example.com/c.bin"))

        // 1. Quarantine error fails closed and receives response?.url first
        let tmp1 = dir.appendingPathComponent("tmp1.bin")
        try Data("payload-1".utf8).write(to: tmp1)
        let dest1 = dir.appendingPathComponent("dest1.bin")
        var capturedSource1: URL?
        let failResult = TransferDelegateHelpers.finalizeDownload(
            from: tmp1,
            to: dest1,
            response: makeHTTPResponse(url: responseURL, statusCode: 200),
            currentRequest: URLRequest(url: currentURL),
            originalRequest: URLRequest(url: originalURL)
        ) { _, sourceURL in
            capturedSource1 = sourceURL
            return .failure(FileOpError(message: "quarantine blocked"))
        }
        guard case .failure(let quarantineErr) = failResult else {
            Issue.record("Expected finalizeDownload to fail closed when quarantine fails")
            return
        }
        #expect(quarantineErr.message == "quarantine blocked")
        #expect(capturedSource1 == responseURL)

        // 2. Falls back to currentRequest?.url when response is nil
        let tmp2 = dir.appendingPathComponent("tmp2.bin")
        try Data("payload-2".utf8).write(to: tmp2)
        let dest2 = dir.appendingPathComponent("dest2.bin")
        var capturedSource2: URL?
        let res2 = TransferDelegateHelpers.finalizeDownload(
            from: tmp2,
            to: dest2,
            response: nil,
            currentRequest: URLRequest(url: currentURL),
            originalRequest: URLRequest(url: originalURL)
        ) { _, sourceURL in
            capturedSource2 = sourceURL
            return .success(())
        }
        guard case .success = res2 else {
            Issue.record("Expected finalizeDownload fallback to currentRequest to succeed")
            return
        }
        #expect(capturedSource2 == currentURL)

        // 3. Falls back to originalRequest?.url when both response and currentRequest are nil
        let tmp3 = dir.appendingPathComponent("tmp3.bin")
        try Data("payload-3".utf8).write(to: tmp3)
        let dest3 = dir.appendingPathComponent("dest3.bin")
        var capturedSource3: URL?
        let res3 = TransferDelegateHelpers.finalizeDownload(
            from: tmp3,
            to: dest3,
            response: nil,
            currentRequest: nil,
            originalRequest: URLRequest(url: originalURL)
        ) { _, sourceURL in
            capturedSource3 = sourceURL
            return .success(())
        }
        guard case .success = res3 else {
            Issue.record("Expected finalizeDownload fallback to originalRequest to succeed")
            return
        }
        #expect(capturedSource3 == originalURL)
    }

    @Test("reportInFlightProgress caps ratio at 0.99 and clamps negative expected sizes to 0")
    func reportInFlightProgressClamping() {
        let recorder = ProgressRecorder()

        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 50, expectedBytes: 100) { r, c, e in
            recorder.record(r, c, e)
        }
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 100, expectedBytes: 100) { r, c, e in
            recorder.record(r, c, e)
        }
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 150, expectedBytes: 100) { r, c, e in
            recorder.record(r, c, e)
        }
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 42, expectedBytes: -1) { r, c, e in
            recorder.record(r, c, e)
        }
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 10, expectedBytes: 0) { r, c, e in
            recorder.record(r, c, e)
        }
        TransferDelegateHelpers.reportInFlightProgress(completedBytes: 10, expectedBytes: 20, to: nil)

        let samples = recorder.all
        #expect(samples.count == 5)
        #expect(samples[0].0 == 0.5 && samples[0].1 == 50 && samples[0].2 == 100)
        #expect(samples[1].0 == 0.99 && samples[1].1 == 100 && samples[1].2 == 100)
        #expect(samples[2].0 == 0.99 && samples[2].1 == 150 && samples[2].2 == 100)
        #expect(samples[3].0 == 0 && samples[3].1 == 42 && samples[3].2 == 0)
        #expect(samples[4].0 == 0 && samples[4].1 == 10 && samples[4].2 == 0)
    }
}
