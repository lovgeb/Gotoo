import Darwin
import Foundation
import os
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

    @Test("readRangeNoFollow reads exact slices, clamps at EOF, and rejects invalid ranges, symlinks, and directories")
    func readRangeNoFollowBehaviorAndSafety() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("binary.dat", isDirectory: false)
        let bytes = Data((0..<256).map { UInt8($0) })
        try bytes.write(to: fileURL)

        let middle = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 16, length: 32)
        #expect(middle.fileSize == 256)
        #expect(middle.data == Data(bytes[16..<48]))

        let clampedEOF = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 240, length: 64)
        #expect(clampedEOF.fileSize == 256)
        #expect(clampedEOF.data == Data(bytes[240..<256]))

        let atEOF = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 256, length: 16)
        #expect(atEOF.fileSize == 256)
        #expect(atEOF.data.isEmpty)

        let zeroLen = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 10, length: 0)
        #expect(zeroLen.fileSize == 256)
        #expect(zeroLen.data.isEmpty)

        #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: -1, length: 16)
        }
        #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 0, length: -4)
        }
        #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: fileURL, offset: 257, length: 1)
        }

        let symlinkURL = dir.appendingPathComponent("binary-link.dat", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: fileURL)
        #expect(throws: POSIXRegularFileIO.ReadError.symlinkLoop) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: symlinkURL, offset: 0, length: 16)
        }

        let subdirURL = dir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirURL, withIntermediateDirectories: true)
        #expect(throws: POSIXRegularFileIO.ReadError.notRegularFile) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: subdirURL, offset: 0, length: 16)
        }

        let missingURL = dir.appendingPathComponent("missing.dat", isDirectory: false)
        #expect(throws: POSIXRegularFileIO.ReadError.notFound) {
            _ = try POSIXRegularFileIO.readRangeNoFollow(at: missingURL, offset: 0, length: 16)
        }
    }

    @Test("withOpenedRegularFileNoFollow opens once, supports repeated preads, and matches readRangeNoFollow errors")
    func withOpenedRegularFileNoFollowBehaviorAndSafety() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("reused.dat", isDirectory: false)
        let bytes = Data((0..<256).map { UInt8($0) })
        try bytes.write(to: fileURL)

        let openCount = OSAllocatedUnfairLock(initialState: 0)
        let observerID = POSIXRegularFileIO.addOpenObserverForTesting { openedURL in
            if openedURL == fileURL {
                openCount.withLock { $0 += 1 }
            }
        }
        defer { POSIXRegularFileIO.removeOpenObserverForTesting(observerID) }

        try POSIXRegularFileIO.withOpenedRegularFileNoFollow(at: fileURL) { file in
            #expect(file.fileSize == 256)

            var middle = [UInt8](repeating: 0, count: 32)
            let middleRead = try middle.withUnsafeMutableBytes { try file.pread(at: 16, into: $0) }
            #expect(middleRead == 32)
            #expect(middle == Array(bytes[16..<48]))

            var clampedEOF = [UInt8](repeating: 0, count: 64)
            let clampedRead = try clampedEOF.withUnsafeMutableBytes { try file.pread(at: 240, into: $0) }
            #expect(clampedRead == 16)
            #expect(Array(clampedEOF.prefix(clampedRead)) == Array(bytes[240..<256]))

            var atEOF = [UInt8](repeating: 0, count: 16)
            let atEOFRead = try atEOF.withUnsafeMutableBytes { try file.pread(at: 256, into: $0) }
            #expect(atEOFRead == 0)

            var empty: [UInt8] = []
            let emptyRead = try empty.withUnsafeMutableBytes { try file.pread(at: 10, into: $0) }
            #expect(emptyRead == 0)

            #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
                var scratch = [UInt8](repeating: 0, count: 16)
                _ = try scratch.withUnsafeMutableBytes { try file.pread(at: -1, into: $0) }
            }
            #expect(throws: POSIXRegularFileIO.ReadError.invalidRange) {
                var scratch = [UInt8](repeating: 0, count: 16)
                _ = try scratch.withUnsafeMutableBytes { try file.pread(at: 257, into: $0) }
            }
        }

        #expect(openCount.withLock { $0 } == 1)

        let symlinkURL = dir.appendingPathComponent("reused-link.dat", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: fileURL)
        #expect(throws: POSIXRegularFileIO.ReadError.symlinkLoop) {
            try POSIXRegularFileIO.withOpenedRegularFileNoFollow(at: symlinkURL) { _ in }
        }

        let subdirURL = dir.appendingPathComponent("reused-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirURL, withIntermediateDirectories: true)
        #expect(throws: POSIXRegularFileIO.ReadError.notRegularFile) {
            try POSIXRegularFileIO.withOpenedRegularFileNoFollow(at: subdirURL) { _ in }
        }

        let missingURL = dir.appendingPathComponent("reused-missing.dat", isDirectory: false)
        #expect(throws: POSIXRegularFileIO.ReadError.notFound) {
            try POSIXRegularFileIO.withOpenedRegularFileNoFollow(at: missingURL) { _ in }
        }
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
