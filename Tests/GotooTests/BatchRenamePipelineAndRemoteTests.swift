import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GotooCore

private final class LockedRecorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ value: T) {
        lock.withLock {
            items.append(value)
        }
    }

    var snapshot: [T] {
        lock.withLock { items }
    }
}

@Suite("BatchRename Multi-Rule Pipeline, EXIF Tokens & Remote Dispatcher")
struct BatchRenamePipelineAndRemoteTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-batch-rename-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeJPEGWithExif(
        at url: URL,
        width: Int,
        height: Int,
        dateTimeOriginal: String?,
        dateTimeDigitized: String? = nil,
        cameraModel: String?
    ) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw NSError(domain: "TestError", code: 1)
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "TestError", code: 2)
        }

        var exifDict: [CFString: Any] = [:]
        if let dateTimeOriginal {
            exifDict[kCGImagePropertyExifDateTimeOriginal] = dateTimeOriginal
        }
        if let dateTimeDigitized {
            exifDict[kCGImagePropertyExifDateTimeDigitized] = dateTimeDigitized
        }
        var tiffDict: [CFString: Any] = [:]
        if let cameraModel {
            tiffDict[kCGImagePropertyTIFFModel] = cameraModel
        }

        var props: [CFString: Any] = [:]
        if !exifDict.isEmpty {
            props[kCGImagePropertyExifDictionary] = exifDict
        }
        if !tiffDict.isEmpty {
            props[kCGImagePropertyTIFFDictionary] = tiffDict
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "TestError", code: 3)
        }
    }

    @Test("Multi-rule pipeline chains regex replace, lowercase, and sequence with toggle and reorder")
    func multiRulePipelineEvaluation() {
        var step1 = BatchRenameRule()
        step1.mode = .addReplace
        step1.useRegex = true
        step1.findText = #"^DSC_"#
        step1.replaceText = "TRIP_"

        var step2 = BatchRenameRule()
        step2.mode = .caseChange
        step2.caseStyle = .lower

        var step3 = BatchRenameRule()
        step3.mode = .sequence
        step3.addPosition = .suffix
        step3.sequenceStart = 1
        step3.sequenceStep = 1
        step3.sequenceDigits = 3

        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/DSC_PhotoA.JPG"), isDirectory: false)
        let steps = [
            BatchRenameStep(isEnabled: true, rule: step1),
            BatchRenameStep(isEnabled: true, rule: step2),
            BatchRenameStep(isEnabled: true, rule: step3),
        ]

        let result0 = BatchRenamePipeline.apply(steps: steps, to: entry, index: 0)
        #expect(result0 == "trip_photoa001.JPG")

        let result1 = BatchRenamePipeline.apply(steps: steps, to: entry, index: 1)
        #expect(result1 == "trip_photoa002.JPG")

        // Disable middle step (lowercase)
        var toggledSteps = steps
        toggledSteps[1].isEnabled = false
        let toggledResult = BatchRenamePipeline.apply(steps: toggledSteps, to: entry, index: 0)
        #expect(toggledResult == "TRIP_PhotoA001.JPG")
    }

    @Test("RenamePresetStore decodes legacy single-rule JSON and saves multi-rule presets with downgrade rule key")
    func multiRulePresetRoundTripAndLegacyCompatibility() throws {
        let legacyJSON = """
            [
                {
                    "name": "Legacy Single",
                    "rule": {
                        "mode": "addReplace",
                        "findText": "IMG_",
                        "replaceText": "PIC_"
                    }
                }
            ]
            """
        let decodedLegacy = try JSONDecoder().decode([RenamePresetStore.Preset].self, from: Data(legacyJSON.utf8))
        let legacyPreset = try #require(decodedLegacy.first)
        #expect(legacyPreset.rules.count == 1)
        #expect(legacyPreset.rule.findText == "IMG_")
        #expect(legacyPreset.rule.replaceText == "PIC_")

        var r1 = BatchRenameRule()
        r1.mode = .addReplace
        r1.findText = "RAW_"
        r1.replaceText = "EDIT_"

        var r2 = BatchRenameRule()
        r2.mode = .caseChange
        r2.caseStyle = .lower

        var r3 = BatchRenameRule()
        r3.mode = .sequence
        r3.sequenceDigits = 3

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presetURL = dir.appendingPathComponent("rename-presets.json")

        #expect(RenamePresetStore.save(name: "Photo Workflow", rules: [r1, r2, r3], to: presetURL))

        let rawData = try Data(contentsOf: presetURL)
        let rawArray = try #require(JSONSerialization.jsonObject(with: rawData) as? [[String: Any]])
        let firstObj = try #require(rawArray.first)
        #expect(firstObj["rule"] != nil)
        #expect((firstObj["rules"] as? [[String: Any]])?.count == 3)

        let reloaded = RenamePresetStore.loadAll(from: presetURL)
        let saved = try #require(reloaded.first)
        #expect(saved.name == "Photo Workflow")
        #expect(saved.rules == [r1, r2, r3])
        #expect(saved.rule == r1)
    }

    @Test("ImageToolsService extracts EXIF capture date, camera model, and dimensions and expands EXIF tokens")
    func exifMetadataExtractionAndTokens() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegURL = dir.appendingPathComponent("camera_shot.jpg")
        try makeJPEGWithExif(
            at: jpegURL,
            width: 320,
            height: 240,
            dateTimeOriginal: "2025:08:14 09:30:45",
            cameraModel: "Fujifilm X-T5"
        )

        let meta = try #require(ImageToolsService.metadata(for: jpegURL))
        #expect(meta.width == 320)
        #expect(meta.height == 240)
        #expect(meta.cameraModel == "Fujifilm X-T5")
        let captureDate = try #require(meta.captureDate)

        // Fallback to DateTimeDigitized when DateTimeOriginal is absent
        let digitizedURL = dir.appendingPathComponent("digitized.jpg")
        try makeJPEGWithExif(
            at: digitizedURL,
            width: 160,
            height: 120,
            dateTimeOriginal: nil,
            dateTimeDigitized: "2024:11:02 18:15:00",
            cameraModel: "Sony/ILCE-7M4"
        )
        let digitizedMeta = try #require(ImageToolsService.metadata(for: digitizedURL))
        #expect(digitizedMeta.captureDate != nil)
        let fileMeta = BatchRenameFileMetadata.from(meta)
        let digitizedFileMeta = BatchRenameFileMetadata.from(digitizedMeta)
        #expect(digitizedFileMeta.sanitizedCameraModel == "Sony-ILCE-7M4")

        // Date mode with .exifCapture
        var dateRule = BatchRenameRule()
        dateRule.mode = .date
        dateRule.dateSource = .exifCapture
        dateRule.dateFormat = "yyyyMMdd"
        dateRule.addPosition = .prefix
        #expect(dateRule.usesExifMetadata)

        let entry = FileEntry(url: jpegURL, isDirectory: false, modificationDate: Date(timeIntervalSince1970: 1_700_000_000))
        let datedName = dateRule.apply(to: entry, index: 0, metadata: fileMeta)
        #expect(datedName == "20250814camera_shot.jpg")

        // Template mode with $exifDate, $camera, $width, $height
        var tplRule = BatchRenameRule()
        tplRule.mode = .template
        tplRule.dateFormat = "yyyy-MM-dd"
        tplRule.templateText = "$exifDate_$camera_$widthx$height_$nn"
        #expect(tplRule.usesExifMetadata)
        let templated = tplRule.apply(to: entry, index: 0, metadata: fileMeta)
        #expect(templated == "2025-08-14_Fujifilm X-T5_320x240_01.jpg")

        // Non-image / remote fallback uses modified date for $exifDate and empty strings for camera/dimensions
        let fallbackDate = captureDate.addingTimeInterval(-86_400)
        let remoteEntry = FileEntry(
            url: URL(string: "sftp://example.com/photos/readme.txt")!,
            name: "readme.txt",
            isDirectory: false,
            modificationDate: fallbackDate,
            isRemote: true
        )
        let remoteTemplated = tplRule.apply(to: remoteEntry, index: 0, metadata: nil)
        #expect(remoteTemplated == "2025-08-13__x_01.txt")
    }

    @Test("BatchRenameService classifies selection origins and rejects mixed or archive selections")
    func selectionOriginClassification() {
        let localA = FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), isDirectory: false)
        let localB = FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), isDirectory: false)
        let srvID = UUID()
        let remoteA = FileEntry(
            url: RemoteLocationURL.make(serverID: srvID, remotePath: "/data/a.txt"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteB = FileEntry(
            url: RemoteLocationURL.make(serverID: srvID, remotePath: "/data/b.txt"),
            name: "b.txt",
            isDirectory: false,
            isRemote: true
        )
        let cloudAccID = UUID()
        let cloudA = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: cloudAccID, remoteID: "id1"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "id1"
        )
        let archiveA = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: URL(fileURLWithPath: "/tmp/pkg.zip"), internalPath: "a.txt"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true
        )

        #expect(BatchRenameService.classifySelection([localA, localB]) == .local)
        #expect(BatchRenameService.canBatchRename([localA, localB]))

        #expect(BatchRenameService.classifySelection([remoteA, remoteB]) == .remote(identifier: "server:\(srvID.uuidString)"))
        #expect(BatchRenameService.canBatchRename([remoteA, remoteB]))

        #expect(BatchRenameService.classifySelection([cloudA]) == .cloud(accountID: cloudAccID, provider: .googleDrive))

        #expect(BatchRenameService.classifySelection([localA, remoteA]) == .mixed)
        #expect(!BatchRenameService.canBatchRename([localA, remoteA]))

        #expect(BatchRenameService.classifySelection([remoteA, cloudA]) == .mixed)
        #expect(!BatchRenameService.canBatchRename([remoteA, cloudA]))

        #expect(BatchRenameService.classifySelection([archiveA, archiveA]) == .unsupported)
        #expect(!BatchRenameService.canBatchRename([archiveA, archiveA]))
    }

    @Test("BatchRenameService validates collisions, invalid filenames, and SFTP two-phase cyclic commands")
    func validationAndSFTPTwoPhaseCommands() throws {
        let srvID = UUID()
        let entryA = FileEntry(
            url: URL(string: "sftp://srv.local/var/www/a.txt")!,
            name: "a.txt",
            isDirectory: false,
            isRemote: true
        )
        let entryB = FileEntry(
            url: URL(string: "sftp://srv.local/var/www/b.txt")!,
            name: "b.txt",
            isDirectory: false,
            isRemote: true
        )
        let origin = BatchRenameOrigin.remote(identifier: "server:\(srvID.uuidString)")

        // Reject invalid filename containing slash
        let invalidRes = BatchRenameService.validatePlan(
            entries: [entryA, entryB],
            targetNames: ["sub/a.txt", "b2.txt"],
            existingSiblingNames: ["a.txt", "b.txt", "c.txt"],
            parentRemotePath: "/var/www",
            origin: origin
        )
        if case .success = invalidRes {
            Issue.record("Expected invalid filename error")
        }

        // Reject collision with existing untouched sibling c.txt
        let collisionRes = BatchRenameService.validatePlan(
            entries: [entryA, entryB],
            targetNames: ["c.txt", "b2.txt"],
            existingSiblingNames: ["a.txt", "b.txt", "c.txt"],
            parentRemotePath: "/var/www",
            origin: origin
        )
        if case .success = collisionRes {
            Issue.record("Expected sibling collision error")
        }

        // Allow cyclic swap a.txt <-> b.txt
        let swapRes = BatchRenameService.validatePlan(
            entries: [entryA, entryB],
            targetNames: ["b.txt", "a.txt"],
            existingSiblingNames: ["a.txt", "b.txt", "c.txt"],
            parentRemotePath: "/var/www",
            origin: origin
        )
        let plan = try swapRes.get()
        #expect(plan.count == 2)

        let sftpCmds = try BatchRenameService.buildSFTPTwoPhaseCommands(items: plan, batchToken: "TOK12345").get()
        #expect(sftpCmds.commands.count == 4)
        #expect(sftpCmds.commands[0].contains("/var/www/a.txt"))
        #expect(sftpCmds.commands[0].contains(".gotoo-rename-TOK12345-0"))
        #expect(sftpCmds.commands[1].contains("/var/www/b.txt"))
        #expect(sftpCmds.commands[1].contains(".gotoo-rename-TOK12345-1"))
        #expect(sftpCmds.commands[2].contains(".gotoo-rename-TOK12345-0"))
        #expect(sftpCmds.commands[2].contains("/var/www/b.txt"))
        #expect(sftpCmds.commands[3].contains(".gotoo-rename-TOK12345-1"))
        #expect(sftpCmds.commands[3].contains("/var/www/a.txt"))
    }

    @Test("BatchRenameService executes WebDAV cyclic swap, SFTP single batch, Cloud swap, and rolls back on failure")
    func remoteAndCloudExecutionAndRollback() async throws {
        // 1. SFTP single-batch cyclic swap
        let sftpCfg = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com", username: "root")
        let sftpA = FileEntry(url: URL(string: "sftp://sftp.example.com/srv/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let sftpB = FileEntry(url: URL(string: "sftp://sftp.example.com/srv/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let sftpBatches = LockedRecorder<[String]>()
        let sftpLogs = LockedRecorder<[String]>()
        let sftpHooks = BatchRenameExecutorHooks(
            runSFTPCommands: { _, cmds, _, _, _ in
                sftpBatches.append(cmds)
                return .success("")
            },
            writeLog: { lines in
                sftpLogs.append(lines)
                return nil
            }
        )
        let sftpResult = await BatchRenameService.execute(
            entries: [sftpA, sftpB],
            targetNames: ["b.txt", "a.txt"],
            context: .remote(config: sftpCfg, parentPath: "/srv", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: sftpHooks
        )
        let sftpExec = try sftpResult.get()
        #expect(!sftpExec.isUndoable)
        #expect(sftpExec.completed.count == 2)
        #expect(sftpBatches.snapshot.count == 1)
        #expect(sftpBatches.snapshot[0].count == 4)
        #expect(sftpLogs.snapshot.count == 1)

        // 2. WebDAV mid-batch failure triggers best-effort rollback
        let davCfg = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", username: "u")
        let davA = FileEntry(url: URL(string: "https://dav.example.com/docs/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let davB = FileEntry(url: URL(string: "https://dav.example.com/docs/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let davMoves = LockedRecorder<String>()
        let davHooks = BatchRenameExecutorHooks(
            moveWebDAV: { _, from, to, _, _ in
                davMoves.append("\(from)->\(to)")
                // Fail on 2nd staging move (b.txt -> temp)
                if from == "/docs/b.txt" {
                    return .failure(FileOpError(message: "Connection reset"))
                }
                return .success(())
            },
            writeLog: { _ in nil }
        )
        let davResult = await BatchRenameService.execute(
            entries: [davA, davB],
            targetNames: ["a2.txt", "b2.txt"],
            context: .remote(config: davCfg, parentPath: "/docs", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: davHooks
        )
        if case .success = davResult {
            Issue.record("Expected WebDAV failure")
        }
        // Expect: a.txt->temp0, b.txt->temp1 (failed), temp0->a.txt (rollback)
        let recordedMoves = davMoves.snapshot
        #expect(recordedMoves.count == 3)
        #expect(recordedMoves[0].hasPrefix("/docs/a.txt->/docs/.gotoo-rename-"))
        #expect(recordedMoves[2].hasSuffix("->/docs/a.txt"))

        // 3. Cloud (123 Pan) cyclic swap runs two-phase staging via CloudDriveService hook
        let cloudAccount = CloudDriveAccount(provider: .cloud123, displayName: "123 Pan")
        let cloudA = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f1"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f1"
        )
        let cloudB = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f2"),
            name: "b.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f2"
        )
        let cloudRenames = LockedRecorder<String>()
        let cloudService = await MainActor.run { CloudDriveService() }
        let cloudHooks = BatchRenameExecutorHooks(
            renameCloud: { _, fileID, newName in
                cloudRenames.append("\(fileID):\(newName)")
                return .success(())
            },
            writeLog: { _ in nil }
        )
        let cloudResult = await BatchRenameService.execute(
            entries: [cloudA, cloudB],
            targetNames: ["b.txt", "a.txt"],
            context: .cloud(account: cloudAccount, existingNames: ["a.txt", "b.txt"], service: cloudService),
            hooks: cloudHooks
        )
        let cloudExec = try cloudResult.get()
        #expect(!cloudExec.isUndoable)
        #expect(cloudExec.completed.count == 2)
        // Two-phase: 2 temp renames + 2 final renames = 4 calls
        #expect(cloudRenames.snapshot.count == 4)
        #expect(cloudRenames.snapshot[2] == "f1:b.txt")
        #expect(cloudRenames.snapshot[3] == "f2:a.txt")
    }

    @Test("BatchRenameService logs standardized rollback lines and partial-failure summaries for WebDAV, FTP, and Cloud failures")
    func remoteAndCloudRollbackLogsAndPartialFailureSummaries() async {
        func expectedPartialFailure(_ base: String, rolledBack: Int, total: Int) -> String {
            String(
                format: GotooL10n.text(
                    "batchRename.error.remotePartialFailure",
                    defaultValue: "%@ (rolled back %lld of %lld staged items)"
                ),
                base,
                Int64(rolledBack),
                Int64(total)
            )
        }

        // 1. WebDAV two-phase phase-2 failure rolls back finalized and staged items in reverse order
        let davCfg = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", username: "u")
        let davA = FileEntry(url: URL(string: "https://dav.example.com/docs/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let davB = FileEntry(url: URL(string: "https://dav.example.com/docs/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let davMoves = LockedRecorder<String>()
        let davLogs = LockedRecorder<[String]>()
        let davHooks = BatchRenameExecutorHooks(
            moveWebDAV: { _, from, to, _, _ in
                davMoves.append("\(from)->\(to)")
                if from.hasSuffix("-1") && to == "/docs/a.txt" {
                    return .failure(FileOpError(message: "Quota exceeded"))
                }
                return .success(())
            },
            writeLog: { lines in
                davLogs.append(lines)
                return nil
            }
        )
        let davResult = await BatchRenameService.execute(
            entries: [davA, davB],
            targetNames: ["b.txt", "a.txt"],
            context: .remote(config: davCfg, parentPath: "/docs", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: davHooks
        )
        switch davResult {
        case .success:
            Issue.record("Expected WebDAV two-phase failure")
        case .failure(let error):
            #expect(error.message == expectedPartialFailure("Quota exceeded", rolledBack: 2, total: 2))
        }
        let davRecorded = davMoves.snapshot
        #expect(davRecorded.count == 7)
        #expect(davRecorded[4].hasPrefix("/docs/b.txt->/docs/.gotoo-rename-"))
        #expect(davRecorded[4].hasSuffix("-0"))
        #expect(davRecorded[5].hasSuffix("-1->/docs/b.txt"))
        #expect(davRecorded[6].hasSuffix("-0->/docs/a.txt"))
        #expect(
            davLogs.snapshot == [
                [
                    "[WebDAV ROLLED BACK] a.txt → b.txt",
                    "[WebDAV FAILED] b.txt → a.txt: Quota exceeded",
                ]
            ]
        )

        // 2. FTP two-phase phase-2 failure with partial rollback reports 1 of 2 rolled back
        let ftpCfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", username: "u")
        let ftpA = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let ftpB = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let ftpMoves = LockedRecorder<String>()
        let ftpLogs = LockedRecorder<[String]>()
        let ftpHooks = BatchRenameExecutorHooks(
            renameFTP: { _, from, to, _, _ in
                ftpMoves.append("\(from)->\(to)")
                if to == "/pub/b2.txt" {
                    return .failure(FileOpError(message: "FTP 550"))
                }
                if to == "/pub/b.txt" {
                    return .failure(FileOpError(message: "Rollback timeout"))
                }
                return .success(())
            },
            writeLog: { lines in
                ftpLogs.append(lines)
                return nil
            }
        )
        let ftpResult = await BatchRenameService.execute(
            entries: [ftpA, ftpB],
            targetNames: ["a2.txt", "b2.txt"],
            context: .remote(config: ftpCfg, parentPath: "/pub", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: ftpHooks
        )
        switch ftpResult {
        case .success:
            Issue.record("Expected FTP two-phase failure")
        case .failure(let error):
            #expect(error.message == expectedPartialFailure("FTP 550", rolledBack: 1, total: 2))
        }
        let ftpRecorded = ftpMoves.snapshot
        #expect(ftpRecorded.count == 7)
        #expect(ftpRecorded[4].hasPrefix("/pub/a2.txt->/pub/.gotoo-rename-"))
        #expect(ftpRecorded[4].hasSuffix("-0"))
        #expect(ftpRecorded[5].hasSuffix("-1->/pub/b.txt"))
        #expect(ftpRecorded[6].hasSuffix("-0->/pub/a.txt"))
        #expect(
            ftpLogs.snapshot == [
                [
                    "[FTP ROLLED BACK] a.txt → a2.txt",
                    "[FTP FAILED] b.txt → b2.txt: FTP 550",
                ]
            ]
        )

        // 3. Cloud two-phase failure rolls back finalized and staged items in reverse order
        let cloudAccount = CloudDriveAccount(provider: .cloud123, displayName: "123 Pan")
        let providerLabel = cloudAccount.provider.localizedTitle
        let cloudService = await MainActor.run { CloudDriveService() }
        let cloudA = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f1"),
            name: "a.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f1"
        )
        let cloudB = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f2"),
            name: "b.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f2"
        )
        let cloudTwoPhaseRenames = LockedRecorder<String>()
        let cloudTwoPhaseLogs = LockedRecorder<[String]>()
        let cloudTwoPhaseHooks = BatchRenameExecutorHooks(
            renameCloud: { _, fileID, newName in
                cloudTwoPhaseRenames.append("\(fileID):\(newName)")
                if fileID == "f2" && newName == "a.txt" {
                    return .failure(FileOpError(message: "Rate limited"))
                }
                return .success(())
            },
            writeLog: { lines in
                cloudTwoPhaseLogs.append(lines)
                return nil
            }
        )
        let cloudTwoPhaseResult = await BatchRenameService.execute(
            entries: [cloudA, cloudB],
            targetNames: ["b.txt", "a.txt"],
            context: .cloud(account: cloudAccount, existingNames: ["a.txt", "b.txt"], service: cloudService),
            hooks: cloudTwoPhaseHooks
        )
        switch cloudTwoPhaseResult {
        case .success:
            Issue.record("Expected Cloud two-phase failure")
        case .failure(let error):
            #expect(error.message == expectedPartialFailure("Rate limited", rolledBack: 2, total: 2))
        }
        let cloudTwoPhaseRecorded = cloudTwoPhaseRenames.snapshot
        #expect(cloudTwoPhaseRecorded.count == 7)
        #expect(cloudTwoPhaseRecorded[4].hasPrefix("f1:.gotoo-rename-"))
        #expect(cloudTwoPhaseRecorded[4].hasSuffix("-0"))
        #expect(cloudTwoPhaseRecorded[5] == "f2:b.txt")
        #expect(cloudTwoPhaseRecorded[6] == "f1:a.txt")
        #expect(
            cloudTwoPhaseLogs.snapshot == [
                [
                    "[\(providerLabel) ROLLED BACK] a.txt → b.txt",
                    "[\(providerLabel) FAILED] b.txt → a.txt: Rate limited",
                ]
            ]
        )

        // 4. Cloud single-phase failure rolls back completed items in reverse order with partial count
        let cloudC = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f3"),
            name: "c.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f3"
        )
        let cloudSingleRenames = LockedRecorder<String>()
        let cloudSingleLogs = LockedRecorder<[String]>()
        let cloudSingleHooks = BatchRenameExecutorHooks(
            renameCloud: { _, fileID, newName in
                cloudSingleRenames.append("\(fileID):\(newName)")
                if fileID == "f3" && newName == "c2.txt" {
                    return .failure(FileOpError(message: "Permission denied"))
                }
                if fileID == "f1" && newName == "a.txt" {
                    return .failure(FileOpError(message: "Offline"))
                }
                return .success(())
            },
            writeLog: { lines in
                cloudSingleLogs.append(lines)
                return nil
            }
        )
        let cloudSingleResult = await BatchRenameService.execute(
            entries: [cloudA, cloudB, cloudC],
            targetNames: ["a2.txt", "b2.txt", "c2.txt"],
            context: .cloud(account: cloudAccount, existingNames: ["a.txt", "b.txt", "c.txt"], service: cloudService),
            hooks: cloudSingleHooks
        )
        switch cloudSingleResult {
        case .success:
            Issue.record("Expected Cloud single-phase failure")
        case .failure(let error):
            #expect(error.message == expectedPartialFailure("Permission denied", rolledBack: 1, total: 2))
        }
        #expect(cloudSingleRenames.snapshot == ["f1:a2.txt", "f2:b2.txt", "f3:c2.txt", "f2:b.txt", "f1:a.txt"])
        #expect(
            cloudSingleLogs.snapshot == [
                [
                    "[\(providerLabel) ROLLED BACK] a.txt → a2.txt",
                    "[\(providerLabel) ROLLED BACK] b.txt → b2.txt",
                    "[\(providerLabel) FAILED] c.txt → c2.txt: Permission denied",
                ]
            ]
        )
    }

    @MainActor
    @Test("BatchRenameWindowController supports stacking, toggling, reordering, and removing rules without clipping")
    func batchRenameWindowMultiRuleControls() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appendingPathComponent("IMG_001.JPG")
        let fileB = dir.appendingPathComponent("IMG_002.JPG")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let entries = [FileService.makeEntry(for: fileA), FileService.makeEntry(for: fileB)]
        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }

        #expect(wc.currentStepsForTesting.count == 1)

        var r2 = BatchRenameRule()
        r2.mode = .caseChange
        r2.caseStyle = .lower
        wc.addStepForTesting(r2)

        var r3 = BatchRenameRule()
        r3.mode = .sequence
        r3.sequenceDigits = 3
        wc.addStepForTesting(r3)

        #expect(wc.currentStepsForTesting.count == 3)
        wc.toggleStepForTesting(at: 1)
        #expect(wc.currentStepsForTesting[1].isEnabled == false)

        wc.moveStepForTesting(from: 2, to: 0)
        #expect(wc.currentStepsForTesting[0].rule.mode == .sequence)

        wc.removeStepForTesting(at: 0)
        #expect(wc.currentStepsForTesting.count == 2)

        wc.window?.contentView?.layoutSubtreeIfNeeded()
        if let content = wc.window?.contentView {
            func collectButtons(in root: NSView) -> [GotooPillButton] {
                var out: [GotooPillButton] = []
                for sub in root.subviews {
                    if let btn = sub as? GotooPillButton {
                        out.append(btn)
                    }
                    out.append(contentsOf: collectButtons(in: sub))
                }
                return out
            }
            for btn in collectButtons(in: content) where !btn.isHidden {
                #expect(btn.frame.width >= btn.fittingSize.width - 1)
            }
        }
    }
}
