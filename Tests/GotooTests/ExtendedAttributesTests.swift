import AppKit
import Darwin
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Extended Attributes Tests", .serialized)
struct ExtendedAttributesTests {

    private func makeTempDir(prefix: String = "gotoo-xattr-suite") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeXattr(_ data: Data, named name: String, to url: URL) throws {
        let result = POSIXExtendedAttributes.write(data, named: name, atPath: url.path)
        if case .failure(let error) = result {
            throw error
        }
    }

    private func makeSampleQuarantineValue(agent: String = "Safari") -> Data {
        Data("0083;65f0a1b2;\(agent);12345678-1234-1234-1234-123456789ABC".utf8)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        return await condition()
    }

    // MARK: - 1. ExtendedAttributesService Decoding & 64 KiB Cap

    @Test("ExtendedAttributesService decodes UTF-8, XML plist, binary plist, quarantine, empty, and binary hex values")
    func decodeValueKinds() throws {
        // UTF-8 text
        let utf8 = ExtendedAttributesService.decodeValue(Data("hello world\n".utf8), forAttributeName: "com.example.note")
        #expect(utf8.kind == .utf8Text)
        #expect(utf8.previewText == "hello world\n")
        #expect(!utf8.isTruncated)

        // Empty 0-byte value
        let empty = ExtendedAttributesService.decodeValue(Data(), forAttributeName: "com.example.empty")
        #expect(empty.kind == .empty)
        #expect(empty.previewText == "<empty (0 bytes)>")

        // Binary plist
        let plistObject: [String] = ["https://example.com/archive.zip"]
        let bplistData = try PropertyListSerialization.data(fromPropertyList: plistObject, format: .binary, options: 0)
        let bplist = ExtendedAttributesService.decodeValue(bplistData, forAttributeName: "com.apple.metadata:kMDItemWhereFroms")
        #expect(bplist.kind == .propertyList)
        #expect(bplist.previewText.contains("https://example.com/archive.zip"))

        // XML plist
        let xmlPlistData = try PropertyListSerialization.data(fromPropertyList: ["key": "value"], format: .xml, options: 0)
        let xmlPlist = ExtendedAttributesService.decodeValue(xmlPlistData, forAttributeName: "com.example.xmlplist")
        #expect(xmlPlist.kind == .propertyList)
        #expect(xmlPlist.previewText.contains("value"))

        // com.apple.quarantine
        let quarantineRaw = makeSampleQuarantineValue(agent: "Google Chrome")
        let quarantine = ExtendedAttributesService.decodeValue(
            quarantineRaw,
            forAttributeName: ExtendedAttributesService.quarantineAttributeName
        )
        #expect(quarantine.kind == .quarantine)
        #expect(quarantine.previewText.contains("Google Chrome"))
        #expect(quarantine.previewText.contains("0083"))
        #expect(quarantine.previewText.contains("12345678-1234-1234-1234-123456789ABC"))

        let quarantineString = String(decoding: quarantineRaw, as: UTF8.self)
        let parsed = try #require(ExtendedAttributesService.parseQuarantineValue(quarantineString))
        #expect(parsed.flagsHex == "0083")
        #expect(parsed.agentName == "Google Chrome")
        #expect(parsed.eventUUID == "12345678-1234-1234-1234-123456789ABC")
        #expect(parsed.timestamp != nil)
        #expect(parsed.compactSummary.contains("Google Chrome"))

        // Arbitrary binary hex dump
        let binaryBytes = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0xFF, 0x10, 0x20])
        let hexDecoded = ExtendedAttributesService.decodeValue(binaryBytes, forAttributeName: "com.example.bin")
        #expect(hexDecoded.kind == .binaryHex)
        #expect(hexDecoded.previewText.contains("de ad be ef") || hexDecoded.previewText.contains("DE AD BE EF"))
    }

    @Test("ExtendedAttributesService enforces 64 KiB read cap and reports truncation for oversized attributes")
    func oversizedAttributeIsCappedAt64KiB() throws {
        let dir = try makeTempDir(prefix: "gotoo-xattr-cap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("big-xattr.txt")
        try Data("body".utf8).write(to: fileURL)

        let oversizedSize = ExtendedAttributesService.maxPreviewBytes + 2048
        let oversizedData = Data(repeating: UInt8(ascii: "A"), count: oversizedSize)
        let attrName = "com.gotoo.test.oversized"
        try writeXattr(oversizedData, named: attrName, to: fileURL)

        let entries = ExtendedAttributesService.listAttributes(at: fileURL)
        let entry = try #require(entries.first(where: { $0.name == attrName }))
        let decoded = try #require(entry.decodedValue)
        #expect(entry.byteSize == oversizedSize)
        #expect(decoded.isTruncated == true)
        #expect(decoded.previewText.contains("preview limit"))
        #expect(decoded.previewText.contains("64 KiB"))
    }

    // MARK: - 2. ExtendedAttributesService Removal & Recursive Quarantine Clear

    @Test("ExtendedAttributesService removeAttribute uses XATTR_NOFOLLOW and does not mutate symlink targets")
    func removeAttributeRespectsSymlinks() throws {
        let dir = try makeTempDir(prefix: "gotoo-xattr-rm-symlink")
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("target.txt")
        let linkURL = dir.appendingPathComponent("link.txt")
        try Data("target".utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let attrName = "com.gotoo.test.keepOnTarget"
        try writeXattr(Data("target-value".utf8), named: attrName, to: targetURL)

        let linkRemove = ExtendedAttributesService.removeAttribute(named: attrName, at: linkURL)
        switch linkRemove {
        case .success:
            Issue.record("Expected ENOATTR failure on symlink without attribute")
        case .failure(let err):
            #expect(err.errnoCode == ENOATTR)
        }

        // Target must retain its attribute because removal used XATTR_NOFOLLOW.
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: targetURL.path) == Data("target-value".utf8))

        // Direct removal on target succeeds and deletes the attribute.
        let targetRemove = ExtendedAttributesService.removeAttribute(named: attrName, at: targetURL)
        if case .failure(let err) = targetRemove {
            Issue.record("Expected target removal to succeed, got \(err)")
        }
        #expect(POSIXExtendedAttributes.read(named: attrName, atPath: targetURL.path) == nil)
    }

    @Test("ExtendedAttributesService clearQuarantine clears files and recursively skips symlinks")
    func clearQuarantineRecursiveSkipsSymlinks() throws {
        let root = try makeTempDir(prefix: "gotoo-xattr-quarantine-rec")
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("DownloadsBundle", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        let outside = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let file1 = folder.appendingPathComponent("app.dmg")
        let file2 = nested.appendingPathComponent("script.sh")
        let externalTarget = outside.appendingPathComponent("external.bin")
        try Data("1".utf8).write(to: file1)
        try Data("2".utf8).write(to: file2)
        try Data("3".utf8).write(to: externalTarget)

        let qValue = makeSampleQuarantineValue(agent: "Safari")
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: folder)
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: file1)
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: file2)
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: externalTarget)

        let symlinkToOutside = folder.appendingPathComponent("LinkToExternal")
        try FileManager.default.createSymbolicLink(at: symlinkToOutside, withDestinationURL: externalTarget)
        let symlinkToOutsideDir = folder.appendingPathComponent("LinkToOutsideDir")
        try FileManager.default.createSymbolicLink(at: symlinkToOutsideDir, withDestinationURL: outside)

        let report = ExtendedAttributesService.clearQuarantine(at: [folder], recursive: true)
        #expect(report.failures.isEmpty)
        #expect(report.clearedCount >= 3)
        #expect(report.skippedSymlinkCount >= 2)

        // Local folder and nested files had quarantine removed.
        #expect(POSIXExtendedAttributes.size(named: ExtendedAttributesService.quarantineAttributeName, atPath: folder.path) < 0)
        #expect(POSIXExtendedAttributes.size(named: ExtendedAttributesService.quarantineAttributeName, atPath: file1.path) < 0)
        #expect(POSIXExtendedAttributes.size(named: ExtendedAttributesService.quarantineAttributeName, atPath: file2.path) < 0)

        // Symlinked external target MUST still have its quarantine attribute intact.
        #expect(POSIXExtendedAttributes.read(named: ExtendedAttributesService.quarantineAttributeName, atPath: externalTarget.path) == qValue)
    }

    // MARK: - 3. RichMetadataService Integration

    @Test("RichMetadataService extracts extended attribute count and quarantine summary for local files and skips non-file URLs")
    func richMetadataExtractsXattrSummary() async throws {
        let dir = try makeTempDir(prefix: "gotoo-xattr-rich")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("downloaded.txt")
        try Data("hello".utf8).write(to: fileURL)
        try writeXattr(makeSampleQuarantineValue(agent: "Safari"), named: ExtendedAttributesService.quarantineAttributeName, to: fileURL)
        try writeXattr(Data("custom".utf8), named: "com.gotoo.test.meta", to: fileURL)

        let rich = await RichMetadataService.extract(for: fileURL, isDirectory: false, isPackage: false, isImage: false)
        #expect((rich.extendedAttributeCount ?? 0) >= 2)
        #expect(rich.formattedExtendedAttributeCount != nil)
        #expect(rich.quarantineSummary?.contains("Safari") == true)

        let remoteURL = try #require(URL(string: "sftp://example.com/downloaded.txt"))
        let remoteRich = await RichMetadataService.extract(for: remoteURL, isDirectory: false, isPackage: false, isImage: false)
        #expect(remoteRich.isEmpty)
        #expect(remoteRich.extendedAttributeCount == nil)
        #expect(remoteRich.quarantineSummary == nil)
    }

    // MARK: - 4. PreviewPanelView Quarantine & Xattr Rows

    @MainActor
    @Test("PreviewPanelView shows quarantine and xattr rows for local files, suppresses for remote/archive, triggers Get Info, and fits narrow widths")
    func previewPanelShowsAndSuppressesXattrRows() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-xattr-preview")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("report.txt")
        try Data("quarterly notes".utf8).write(to: fileURL)
        try writeXattr(makeSampleQuarantineValue(agent: "Safari"), named: ExtendedAttributesService.quarantineAttributeName, to: fileURL)
        try writeXattr(Data("tag".utf8), named: "com.gotoo.test.preview", to: fileURL)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 480))
        var infoRequestedEntries: [FileEntry] = []
        preview.onShowInfo = { infoRequestedEntries = $0 }

        let localEntry = FileService.makeEntry(for: fileURL)
        preview.update(entries: [localEntry])

        let loaded = try await waitUntil {
            !preview.quarantineRowTextForTesting.isEmpty && !preview.xattrCountRowTextForTesting.isEmpty
        }
        #expect(loaded)
        #expect(preview.quarantineRowTextForTesting.contains("Safari"))
        #expect(preview.richMetaValuesForTesting["quarantine"]?.contains("Safari") == true)
        #expect(preview.richMetaValuesForTesting["xattrCount"] != nil)

        // Triggering the trailing info icon invokes onShowInfo with current entries.
        preview.triggerOpenInfoFromXattrForTesting()
        #expect(infoRequestedEntries.count == 1)
        #expect(infoRequestedEntries.first?.url == localEntry.url)

        // Narrow widths (< 246pt) lay out cleanly without throwing or overflowing.
        for width in [DesignTokens.previewCompactMinWidth, DesignTokens.previewMinWidth] {
            preview.frame = NSRect(x: 0, y: 0, width: width, height: 480)
            preview.layoutSubtreeIfNeeded()
            #expect(preview.frame.width == width)
        }

        // Remote entry must suppress quarantine and xattr rows.
        let remoteEntry = FileEntry(
            url: try #require(URL(string: "sftp://example.com/report.txt")),
            name: "report.txt",
            isDirectory: false,
            isRemote: true
        )
        preview.update(entries: [remoteEntry])
        try await Task.sleep(for: .milliseconds(80))
        #expect(preview.quarantineRowTextForTesting.isEmpty)
        #expect(preview.xattrCountRowTextForTesting.isEmpty)

        // Archive member entry must also suppress quarantine and xattr rows.
        let archiveURL = dir.appendingPathComponent("bundle.zip")
        try Data("PK".utf8).write(to: archiveURL)
        let archiveMemberURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "inside.txt")
        let archiveEntry = FileEntry(url: archiveMemberURL, name: "inside.txt", isDirectory: false)
        #expect(archiveEntry.isArchiveMember)
        preview.update(entries: [archiveEntry])
        try await Task.sleep(for: .milliseconds(80))
        #expect(preview.quarantineRowTextForTesting.isEmpty)
        #expect(preview.xattrCountRowTextForTesting.isEmpty)
    }

    // MARK: - 5. FileInfoWindowController Extended Attributes Section

    @MainActor
    @Test("FileInfoWindowController enumerates xattrs, previews and copies values, removes attributes, and invokes onMetadataChanged")
    func fileInfoEnumeratesCopiesAndRemovesXattrs() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-xattr-getinfo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("document.txt")
        try Data("hello".utf8).write(to: fileURL)
        let customAttr = "com.gotoo.test.comment"
        try writeXattr(Data("reviewed-by-ci".utf8), named: customAttr, to: fileURL)

        let entry = FileService.makeEntry(for: fileURL)
        let wc = FileInfoWindowController(entry: entry)
        defer { wc.window?.close() }

        var metadataChangedCount = 0
        wc.onMetadataChanged = { metadataChangedCount += 1 }

        let loaded = try await waitUntil {
            wc.extendedAttributesForTesting.contains(where: { $0.name == customAttr })
        }
        #expect(loaded)
        #expect(wc.isExtendedAttributesSectionVisibleForTesting)
        #expect(wc.extendedAttributeCountForTesting >= 1)

        wc.setExtendedAttributesExpandedForTesting(true)
        #expect(wc.isExtendedAttributesExpandedForTesting)

        wc.selectExtendedAttributeForTesting(named: customAttr)
        #expect(wc.selectedExtendedAttributeValueForTesting == "reviewed-by-ci")

        wc.triggerCopyExtendedAttributeValueForTesting()
        #expect(NSPasteboard.general.string(forType: .string) == "reviewed-by-ci")

        wc.triggerRemoveSelectedExtendedAttributeForTesting()
        let removed = try await waitUntil {
            !wc.extendedAttributesForTesting.contains(where: { $0.name == customAttr })
        }
        #expect(removed)
        #expect(POSIXExtendedAttributes.size(named: customAttr, atPath: fileURL.path) < 0)
        #expect(metadataChangedCount >= 1)
    }

    @MainActor
    @Test("FileInfoWindowController Gatekeeper confirmation cancels cleanly or clears quarantine and supports multi-item & recursive directory clearing")
    func fileInfoGatekeeperConfirmationAndMultiItem() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-xattr-gatekeeper")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("first.dmg")
        let fileB = dir.appendingPathComponent("second.dmg")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let qValue = makeSampleQuarantineValue(agent: "Safari")
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: fileA)
        try writeXattr(qValue, named: ExtendedAttributesService.quarantineAttributeName, to: fileB)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        let wc = FileInfoWindowController(entries: [entryA, entryB])
        defer { wc.window?.close() }

        var metadataChangedCount = 0
        wc.onMetadataChanged = { metadataChangedCount += 1 }

        let loaded = try await waitUntil {
            wc.quarantinedItemCountForTesting == 2 && wc.isClearQuarantineVisibleForTesting
        }
        #expect(loaded)
        #expect(wc.extendedAttributeCountForTesting >= 2)

        // 1. Declining Gatekeeper confirmation leaves quarantine intact.
        var promptCalls = 0
        wc.quarantineConfirmationHandlerForTesting = { itemCount, includesDirectory in
            promptCalls += 1
            #expect(itemCount == 2)
            #expect(includesDirectory == false)
            return .cancel
        }
        wc.triggerClearQuarantineForTesting()
        try await Task.sleep(for: .milliseconds(80))
        #expect(promptCalls == 1)
        #expect(POSIXExtendedAttributes.read(named: ExtendedAttributesService.quarantineAttributeName, atPath: fileA.path) == qValue)
        #expect(POSIXExtendedAttributes.read(named: ExtendedAttributesService.quarantineAttributeName, atPath: fileB.path) == qValue)
        #expect(metadataChangedCount == 0)

        // 2. Approving Gatekeeper confirmation clears quarantine and notifies onMetadataChanged.
        wc.quarantineConfirmationHandlerForTesting = { _, _ in .clearTopLevel }
        wc.triggerClearQuarantineForTesting()
        let cleared = try await waitUntil {
            wc.quarantinedItemCountForTesting == 0 && !wc.isClearQuarantineVisibleForTesting
        }
        #expect(cleared)
        #expect(POSIXExtendedAttributes.size(named: ExtendedAttributesService.quarantineAttributeName, atPath: fileA.path) < 0)
        #expect(POSIXExtendedAttributes.size(named: ExtendedAttributesService.quarantineAttributeName, atPath: fileB.path) < 0)
        #expect(metadataChangedCount >= 1)
    }

    @MainActor
    @Test("FileInfoWindowController hides Extended Attributes section completely for remote and archive entries")
    func fileInfoHidesXattrSectionForRemoteAndArchiveEntries() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-xattr-hidden")
        defer { try? FileManager.default.removeItem(at: dir) }

        let remoteEntry = FileEntry(
            url: try #require(URL(string: "sftp://example.com/file.txt")),
            name: "file.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteWC = FileInfoWindowController(entry: remoteEntry)
        defer { remoteWC.window?.close() }
        #expect(!remoteWC.isExtendedAttributesSectionVisibleForTesting)
        #expect(!remoteWC.isClearQuarantineVisibleForTesting)

        let archiveURL = dir.appendingPathComponent("pack.zip")
        try Data("PK".utf8).write(to: archiveURL)
        let archiveMemberURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "doc.txt")
        let archiveEntry = FileEntry(url: archiveMemberURL, name: "doc.txt", isDirectory: false)
        #expect(archiveEntry.isArchiveMember)

        let archiveWC = FileInfoWindowController(entry: archiveEntry)
        defer { archiveWC.window?.close() }
        #expect(!archiveWC.isExtendedAttributesSectionVisibleForTesting)
        #expect(!archiveWC.isClearQuarantineVisibleForTesting)
    }
}
