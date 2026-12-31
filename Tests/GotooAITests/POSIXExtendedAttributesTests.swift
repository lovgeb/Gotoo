import Darwin
import Foundation
import Testing
@testable import GotooAI

@Suite("POSIXExtendedAttributes Tests")
struct POSIXExtendedAttributesTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-xattr-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func isSuccess(_ result: Result<Void, POSIXExtendedAttributes.Failure>) -> Bool {
        if case .success = result {
            return true
        }
        return false
    }

    private func failureCode(_ result: Result<Void, POSIXExtendedAttributes.Failure>) -> Int32? {
        if case .failure(let error) = result {
            return error.code
        }
        return nil
    }

    @Test("Write, read, size, overwrite, and remove round-trip for non-empty values")
    func writeReadRemoveRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: fileURL)

        let attrName = "com.gotoo.test.roundtrip"
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) < 0)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path) == nil)

        let payload = Data([0x00, 0x01, 0x7F, 0x80, 0xFF, 0x42])
        #expect(isSuccess(POSIXExtendedAttributes.write(payload, named: attrName, atPath: fileURL.path)))
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) == payload.count)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path) == payload)

        let shorterPayload = Data("ok".utf8)
        #expect(isSuccess(POSIXExtendedAttributes.write(shorterPayload, named: attrName, atPath: fileURL.path)))
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) == shorterPayload.count)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path) == shorterPayload)

        #expect(isSuccess(POSIXExtendedAttributes.remove(named: attrName, atPath: fileURL.path)))
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) < 0)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path) == nil)
    }

    @Test("Zero-byte extended attributes report size == 0 and read as empty Data")
    func zeroByteAttributeProbeAndRead() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("empty-xattr.txt")
        try Data("content".utf8).write(to: fileURL)

        let attrName = "com.gotoo.test.empty"
        #expect(isSuccess(POSIXExtendedAttributes.write(Data(), named: attrName, atPath: fileURL.path)))
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) == 0)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path) == Data())

        #expect(isSuccess(POSIXExtendedAttributes.remove(named: attrName, atPath: fileURL.path)))
        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: fileURL.path) < 0)
    }

    @Test("Remove respects ignoreMissing ENOATTR tolerance")
    func removeENOATTRTolerance() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("missing-attr.txt")
        try Data("data".utf8).write(to: fileURL)

        let attrName = "com.gotoo.test.absent"
        #expect(isSuccess(POSIXExtendedAttributes.remove(named: attrName, atPath: fileURL.path, ignoreMissing: true)))
        #expect(failureCode(POSIXExtendedAttributes.remove(named: attrName, atPath: fileURL.path, ignoreMissing: false)) == ENOATTR)
    }

    @Test("Symlink handling distinguishes XATTR_NOFOLLOW from options 0")
    func symlinkOptionsBehavior() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("target.txt")
        let linkURL = dir.appendingPathComponent("link.txt")
        try Data("target".utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let targetAttr = "com.gotoo.test.targetAttr"
        let targetValue = Data("on-target".utf8)
        #expect(isSuccess(POSIXExtendedAttributes.write(targetValue, named: targetAttr, atPath: targetURL.path)))

        // Default XATTR_NOFOLLOW inspects the symlink itself, not the target.
        #expect(POSIXExtendedAttributes.size(named: targetAttr, atPath: linkURL.path) < 0)
        #expect(POSIXExtendedAttributes.read(named: targetAttr, atPath: linkURL.path) == nil)

        // Passing options: 0 follows the symlink to the target.
        #expect(POSIXExtendedAttributes.size(named: targetAttr, atPath: linkURL.path, options: 0) == targetValue.count)
        #expect(POSIXExtendedAttributes.read(named: targetAttr, atPath: linkURL.path, options: 0) == targetValue)

        // Writing with XATTR_NOFOLLOW writes directly to the symlink without modifying the target.
        let linkAttr = "com.gotoo.test.linkAttr"
        let linkValue = Data("on-link".utf8)
        #expect(isSuccess(POSIXExtendedAttributes.write(linkValue, named: linkAttr, atPath: linkURL.path)))
        #expect(POSIXExtendedAttributes.read(named: linkAttr, atPath: linkURL.path) == linkValue)
        #expect(POSIXExtendedAttributes.read(named: linkAttr, atPath: targetURL.path) == nil)

        // Removing with options: 0 removes the attribute on the symlink target.
        #expect(isSuccess(POSIXExtendedAttributes.remove(named: targetAttr, atPath: linkURL.path, ignoreMissing: false, options: 0)))
        #expect(POSIXExtendedAttributes.size(named: targetAttr, atPath: targetURL.path) < 0)
    }

    @Test("Missing paths return ENOENT for write and remove and nil/negative for read and size")
    func missingPathErrorCodes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPath = dir.appendingPathComponent("does-not-exist.txt").path
        let attrName = "com.gotoo.test.missingPath"
        let expectedFailure = POSIXExtendedAttributes.Failure(code: ENOENT)

        #expect(POSIXExtendedAttributes.size(named: attrName, atPath: missingPath) < 0)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: missingPath) == nil)
        #expect(POSIXExtendedAttributes.list(atPath: missingPath).isEmpty)
        #expect(failureCode(POSIXExtendedAttributes.write(Data("x".utf8), named: attrName, atPath: missingPath)) == ENOENT)
        #expect(failureCode(POSIXExtendedAttributes.remove(named: attrName, atPath: missingPath, ignoreMissing: true)) == ENOENT)
        #expect(failureCode(POSIXExtendedAttributes.remove(named: attrName, atPath: missingPath, ignoreMissing: false)) == ENOENT)
        #expect(!expectedFailure.description.isEmpty)
    }

    @Test("List enumerates multiple attributes, returns empty for clean files, and respects XATTR_NOFOLLOW on symlinks")
    func listAttributesAndSymlinkBehavior() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("listed.txt")
        let linkURL = dir.appendingPathComponent("listed-link.txt")
        try Data("hello".utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let baselineNames = Set(POSIXExtendedAttributes.list(atPath: targetURL.path))

        let attrA = "com.gotoo.test.list.alpha"
        let attrB = "com.gotoo.test.list.beta"
        let linkAttr = "com.gotoo.test.list.linkOnly"

        #expect(isSuccess(POSIXExtendedAttributes.write(Data("a".utf8), named: attrA, atPath: targetURL.path)))
        #expect(isSuccess(POSIXExtendedAttributes.write(Data(), named: attrB, atPath: targetURL.path)))
        #expect(isSuccess(POSIXExtendedAttributes.write(Data("link".utf8), named: linkAttr, atPath: linkURL.path)))

        let listedTarget = Set(POSIXExtendedAttributes.list(atPath: targetURL.path))
        #expect(listedTarget.contains(attrA))
        #expect(listedTarget.contains(attrB))
        #expect(!listedTarget.contains(linkAttr))
        #expect(listedTarget.isSuperset(of: baselineNames))

        // Default XATTR_NOFOLLOW inspects the symlink itself, not the target.
        let listedLinkNoFollow = Set(POSIXExtendedAttributes.list(atPath: linkURL.path))
        #expect(listedLinkNoFollow.contains(linkAttr))
        #expect(!listedLinkNoFollow.contains(attrA))
        #expect(!listedLinkNoFollow.contains(attrB))

        // Passing options: 0 follows the symlink to the target's attributes.
        let listedLinkFollow = Set(POSIXExtendedAttributes.list(atPath: linkURL.path, options: 0))
        #expect(listedLinkFollow.contains(attrA))
        #expect(listedLinkFollow.contains(attrB))
        #expect(!listedLinkFollow.contains(linkAttr))

        // After removing the custom attributes, they no longer appear in list output.
        #expect(isSuccess(POSIXExtendedAttributes.remove(named: attrA, atPath: targetURL.path)))
        #expect(isSuccess(POSIXExtendedAttributes.remove(named: attrB, atPath: targetURL.path)))
        let afterRemoval = Set(POSIXExtendedAttributes.list(atPath: targetURL.path))
        #expect(!afterRemoval.contains(attrA))
        #expect(!afterRemoval.contains(attrB))
    }

    @Test("Read and list enforce maxBytes upper bounds without allocating past the cap")
    func readAndListEnforceMaxBytesCaps() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("bounded.txt")
        try Data("bounded".utf8).write(to: fileURL)

        let attrName = "com.gotoo.test.bounded.payload"
        let payload = Data(repeating: 0x41, count: 64)
        #expect(isSuccess(POSIXExtendedAttributes.write(payload, named: attrName, atPath: fileURL.path)))

        // Read succeeds at or above payload length, and returns nil when capped below payload length.
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path, maxBytes: 64) == payload)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path, maxBytes: 63) == nil)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path, maxBytes: 0) == nil)
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: fileURL.path, maxBytes: -1) == nil)

        // List returns empty when maxBytes is smaller than the raw attribute name buffer.
        #expect(POSIXExtendedAttributes.list(atPath: fileURL.path, maxBytes: 4).isEmpty)
        #expect(POSIXExtendedAttributes.list(atPath: fileURL.path, maxBytes: 0).isEmpty)
        #expect(POSIXExtendedAttributes.list(atPath: fileURL.path, maxBytes: 4096).contains(attrName))
    }
}
