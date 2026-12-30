import Darwin
import Foundation
import Testing

@testable import GotooCore

@Suite("POSIXRegularFileIO")
struct POSIXRegularFileIOTests {

    private enum BeforeRenameGuardError: Error, Equatable {
        case rejected
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-posix-file-io-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("readRegularFileNoFollow throws notFound for missing file")
    func readMissingFileThrowsNotFound() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingURL = dir.appendingPathComponent("does_not_exist", isDirectory: false)
        #expect(throws: POSIXRegularFileIO.ReadError.notFound) {
            _ = try POSIXRegularFileIO.readRegularFileNoFollow(at: missingURL)
        }
    }

    @Test("readRegularFileNoFollow rejects symlinks with symlinkLoop")
    func readSymlinkThrowsSymlinkLoop() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let realFileURL = dir.appendingPathComponent("real.txt", isDirectory: false)
        try Data("secret".utf8).write(to: realFileURL)

        let symlinkURL = dir.appendingPathComponent("link.txt", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realFileURL)

        #expect(throws: POSIXRegularFileIO.ReadError.symlinkLoop) {
            _ = try POSIXRegularFileIO.readRegularFileNoFollow(at: symlinkURL)
        }
    }

    @Test("readRegularFileNoFollow rejects non-regular files such as directories with notRegularFile")
    func readDirectoryThrowsNotRegularFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subdirURL = dir.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirURL, withIntermediateDirectories: true)

        #expect(throws: POSIXRegularFileIO.ReadError.notRegularFile) {
            _ = try POSIXRegularFileIO.readRegularFileNoFollow(at: subdirURL)
        }
    }

    @Test("readRegularFileNoFollow enforces maxBytes and reads multi-chunk files")
    func readEnforcesMaxBytesAndMultiChunk() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("payload.bin", isDirectory: false)
        let payload = Data(repeating: 0xAB, count: 40_000)
        try POSIXRegularFileIO.atomicWriteRegularFile(
            data: payload,
            to: fileURL,
            permissions: mode_t(0o600),
            tempFilePrefix: ".payload.tmp."
        )

        let unlimited = try POSIXRegularFileIO.readRegularFileNoFollow(at: fileURL, maxBytes: nil)
        #expect(unlimited.data == payload)
        #expect(unlimited.permissions == mode_t(0o600))

        let exactLimit = try POSIXRegularFileIO.readRegularFileNoFollow(at: fileURL, maxBytes: payload.count)
        #expect(exactLimit.data == payload)

        #expect(throws: POSIXRegularFileIO.ReadError.exceedsMaxBytes) {
            _ = try POSIXRegularFileIO.readRegularFileNoFollow(at: fileURL, maxBytes: payload.count - 1)
        }
    }

    @Test("atomicWriteRegularFile updates contents and permissions without leaving temp files")
    func atomicWriteUpdatesPermissionsAndCleansUp() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let prefix = ".config.json.tmp."

        try POSIXRegularFileIO.atomicWriteRegularFile(
            data: Data("first".utf8),
            to: targetURL,
            permissions: mode_t(0o644),
            tempFilePrefix: prefix
        )

        let firstRead = try POSIXRegularFileIO.readRegularFileNoFollow(at: targetURL)
        #expect(firstRead.data == Data("first".utf8))
        #expect(firstRead.permissions == mode_t(0o644))

        try POSIXRegularFileIO.atomicWriteRegularFile(
            data: Data("second".utf8),
            to: targetURL,
            permissions: mode_t(0o600),
            tempFilePrefix: prefix
        )

        let secondRead = try POSIXRegularFileIO.readRegularFileNoFollow(at: targetURL)
        #expect(secondRead.data == Data("second".utf8))
        #expect(secondRead.permissions == mode_t(0o600))

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["config.json"])
    }

    @Test("atomicWriteRegularFile unlinks temp file and preserves target when beforeRename throws")
    func atomicWriteCleansUpTempFileWhenBeforeRenameThrows() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("known_hosts", isDirectory: false)
        let original = Data("example.com ssh-ed25519 AAAA\n".utf8)
        try POSIXRegularFileIO.atomicWriteRegularFile(
            data: original,
            to: targetURL,
            permissions: mode_t(0o600),
            tempFilePrefix: ".known_hosts.tmp."
        )

        #expect(throws: BeforeRenameGuardError.rejected) {
            try POSIXRegularFileIO.atomicWriteRegularFile(
                data: Data("replacement".utf8),
                to: targetURL,
                permissions: mode_t(0o644),
                tempFilePrefix: ".known_hosts.tmp.",
                beforeRename: {
                    throw BeforeRenameGuardError.rejected
                }
            )
        }

        let afterFailure = try POSIXRegularFileIO.readRegularFileNoFollow(at: targetURL)
        #expect(afterFailure.data == original)
        #expect(afterFailure.permissions == mode_t(0o600))

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["known_hosts"])
    }
}
