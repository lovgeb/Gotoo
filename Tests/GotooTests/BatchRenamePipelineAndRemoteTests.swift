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

        // 2a. WebDAV single-phase mid-batch failure (non-overlapping names) triggers best-effort rollback without staging
        let davCfg = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", username: "u")
        let davA = FileEntry(url: URL(string: "https://dav.example.com/docs/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let davB = FileEntry(url: URL(string: "https://dav.example.com/docs/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let davSingleMoves = LockedRecorder<String>()
        let davSingleHooks = BatchRenameExecutorHooks(
            moveWebDAV: { _, from, to, _, _ in
                davSingleMoves.append("\(from)->\(to)")
                if from == "/docs/b.txt" {
                    return .failure(FileOpError(message: "Connection reset"))
                }
                return .success(())
            },
            writeLog: { _ in nil }
        )
        let davSingleResult = await BatchRenameService.execute(
            entries: [davA, davB],
            targetNames: ["a2.txt", "b2.txt"],
            context: .remote(config: davCfg, parentPath: "/docs", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: davSingleHooks
        )
        if case .success = davSingleResult {
            Issue.record("Expected WebDAV single-phase failure")
        }
        let recordedSingleMoves = davSingleMoves.snapshot
        #expect(recordedSingleMoves.count == 3)
        let usedStagingInSinglePhase = recordedSingleMoves.contains { $0.contains(".gotoo-rename-") }
        #expect(!usedStagingInSinglePhase)
        #expect(Set(recordedSingleMoves.prefix(2)) == Set(["/docs/a.txt->/docs/a2.txt", "/docs/b.txt->/docs/b2.txt"]))
        #expect(recordedSingleMoves.last == "/docs/a2.txt->/docs/a.txt")

        // 2b. WebDAV two-phase mid-batch failure (overlapping swap) rolls back staged item
        let davTwoPhaseMoves = LockedRecorder<String>()
        let davTwoPhaseHooks = BatchRenameExecutorHooks(
            moveWebDAV: { _, from, to, _, _ in
                davTwoPhaseMoves.append("\(from)->\(to)")
                if from == "/docs/b.txt" {
                    return .failure(FileOpError(message: "Connection reset"))
                }
                return .success(())
            },
            writeLog: { _ in nil }
        )
        let davTwoPhaseResult = await BatchRenameService.execute(
            entries: [davA, davB],
            targetNames: ["b.txt", "a.txt"],
            context: .remote(config: davCfg, parentPath: "/docs", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt"]),
            hooks: davTwoPhaseHooks
        )
        if case .success = davTwoPhaseResult {
            Issue.record("Expected WebDAV two-phase failure")
        }
        let recordedTwoPhaseMoves = davTwoPhaseMoves.snapshot
        #expect(recordedTwoPhaseMoves.count == 3)
        let stagedAMove = recordedTwoPhaseMoves.prefix(2).contains { $0.hasPrefix("/docs/a.txt->/docs/.gotoo-rename-") }
        #expect(stagedAMove)
        #expect(recordedTwoPhaseMoves[2].hasSuffix("->/docs/a.txt"))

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
        // Two-phase: 2 temp renames + 2 final renames = 4 calls, strict barrier between phases
        let recordedCloudRenames = cloudRenames.snapshot
        #expect(recordedCloudRenames.count == 4)
        #expect(recordedCloudRenames.prefix(2).allSatisfy { $0.contains(".gotoo-rename-") })
        #expect(Set(recordedCloudRenames.dropFirst(2)) == Set(["f1:b.txt", "f2:a.txt"]))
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

        // 2. FTP two-phase phase-2 failure with partial rollback reports 1 of 2 rolled back (custom renameFTP fallback)
        let ftpCfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", username: "u")
        let ftpA = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let ftpB = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let ftpMoves = LockedRecorder<String>()
        let ftpLogs = LockedRecorder<[String]>()
        let ftpHooks = BatchRenameExecutorHooks(
            renameFTP: { _, from, to, _, _ in
                ftpMoves.append("\(from)->\(to)")
                if from.hasSuffix("-1") && to == "/pub/a.txt" {
                    return .failure(FileOpError(message: "FTP 550"))
                }
                if from.hasSuffix("-1") && to == "/pub/b.txt" {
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
            targetNames: ["b.txt", "a.txt"],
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
        #expect(ftpRecorded[4].hasPrefix("/pub/b.txt->/pub/.gotoo-rename-"))
        #expect(ftpRecorded[4].hasSuffix("-0"))
        #expect(ftpRecorded[5].hasSuffix("-1->/pub/b.txt"))
        #expect(ftpRecorded[6].hasSuffix("-0->/pub/a.txt"))
        #expect(
            ftpLogs.snapshot == [
                [
                    "[FTP ROLLED BACK] a.txt → b.txt",
                    "[FTP FAILED] b.txt → a.txt: FTP 550",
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
        let cloudSingleRecorded = cloudSingleRenames.snapshot
        #expect(cloudSingleRecorded.count == 5)
        #expect(Set(cloudSingleRecorded.prefix(3)) == Set(["f1:a2.txt", "f2:b2.txt", "f3:c2.txt"]))
        #expect(Array(cloudSingleRecorded.suffix(2)) == ["f2:b.txt", "f1:a.txt"])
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

    @Test("Non-overlapping FTP and WebDAV batches execute in one phase while overlapping batches use two-phase batched rollback")
    func remoteSinglePhaseVsTwoPhaseAndFTPBatchedRollback() async throws {
        // 1. Non-overlapping FTP batch runs in 1 phase via renameFTPBatch (zero staging paths)
        let ftpCfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", username: "u")
        let ftpEntries = (0..<30).map { idx in
            FileEntry(url: URL(string: "ftp://ftp.example.com/pub/a_\(idx).txt")!, name: "a_\(idx).txt", isDirectory: false, isRemote: true)
        }
        let ftpNonOverlapTargets = (0..<30).map { "b_\($0).txt" }
        let ftpBatchCalls = LockedRecorder<(pairs: [FTPService.FTPRenamePair], ignoreErrors: Bool)>()
        let ftpProgress = LockedRecorder<Int>()
        let ftpSingleResult = await BatchRenameService.execute(
            entries: ftpEntries,
            targetNames: ftpNonOverlapTargets,
            context: .remote(config: ftpCfg, parentPath: "/pub", password: nil, tailscaleRoute: nil, existingNames: Set(ftpEntries.map(\.name))),
            hooks: BatchRenameExecutorHooks(
                renameFTPBatch: { _, pairs, _, _, ignoreErrors in
                    ftpBatchCalls.append((pairs: pairs, ignoreErrors: ignoreErrors))
                    return FTPService.FTPBatchRenameResult(completedPairCount: pairs.count, attemptedPairCount: pairs.count)
                },
                writeLog: { _ in nil }
            ),
            onProgress: { snapshot in
                ftpProgress.append(snapshot.completed)
            }
        )
        let ftpExec = try ftpSingleResult.get()
        #expect(!ftpExec.isUndoable)
        #expect(ftpExec.completed.count == 30)
        #expect(ftpBatchCalls.snapshot.count == 1)
        #expect(!ftpBatchCalls.snapshot[0].ignoreErrors)
        #expect(ftpBatchCalls.snapshot[0].pairs.count == 30)
        let ftpSingleUsedTemp = ftpBatchCalls.snapshot[0].pairs.contains { $0.toPath.contains(".gotoo-rename-") }
        #expect(!ftpSingleUsedTemp)
        let recordedProgress = ftpProgress.snapshot
        #expect(recordedProgress == recordedProgress.sorted())
        #expect(recordedProgress.last == 30)

        // 2. Overlapping FTP cyclic swap runs 2 phases and rolls back completed + active chunks with ignoreErrors: true
        let swapA = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/a.txt")!, name: "a.txt", isDirectory: false, isRemote: true)
        let swapB = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/b.txt")!, name: "b.txt", isDirectory: false, isRemote: true)
        let swapC = FileEntry(url: URL(string: "ftp://ftp.example.com/pub/c.txt")!, name: "c.txt", isDirectory: false, isRemote: true)
        let ftpSwapCalls = LockedRecorder<(pairs: [FTPService.FTPRenamePair], ignoreErrors: Bool)>()
        let ftpSwapResult = await BatchRenameService.execute(
            entries: [swapA, swapB, swapC],
            targetNames: ["b.txt", "c.txt", "a.txt"],
            context: .remote(config: ftpCfg, parentPath: "/pub", password: nil, tailscaleRoute: nil, existingNames: ["a.txt", "b.txt", "c.txt"]),
            hooks: BatchRenameExecutorHooks(
                renameFTPBatch: { _, pairs, _, _, ignoreErrors in
                    ftpSwapCalls.append((pairs: pairs, ignoreErrors: ignoreErrors))
                    if ftpSwapCalls.snapshot.count == 2 && !ignoreErrors {
                        // Phase 2 fails after attempting all 3 pairs in active chunk
                        return FTPService.FTPBatchRenameResult(
                            completedPairCount: 1,
                            attemptedPairCount: 3,
                            error: FileOpError(message: "FTP 426 connection closed")
                        )
                    }
                    return FTPService.FTPBatchRenameResult(completedPairCount: pairs.count, attemptedPairCount: pairs.count)
                },
                writeLog: { _ in nil }
            )
        )
        if case .success = ftpSwapResult {
            Issue.record("Expected FTP two-phase failure")
        }
        let swapCalls = ftpSwapCalls.snapshot
        #expect(swapCalls.count == 3)
        // Phase 1: 3 staging pairs (ignoreErrors == false)
        #expect(!swapCalls[0].ignoreErrors)
        #expect(swapCalls[0].pairs.count == 3)
        #expect(swapCalls[0].pairs.allSatisfy { $0.toPath.contains(".gotoo-rename-") })
        // Phase 2: 3 finalize pairs (ignoreErrors == false)
        #expect(!swapCalls[1].ignoreErrors)
        #expect(swapCalls[1].pairs.count == 3)
        // Rollback: reverse Phase 2 (3 pairs) + reverse Phase 1 (3 pairs) with ignoreErrors == true (*RNFR/*RNTO)
        #expect(swapCalls[2].ignoreErrors)
        #expect(swapCalls[2].pairs.count == 6)
        #expect(swapCalls[2].pairs[0].fromPath == "/pub/a.txt")
        #expect(swapCalls[2].pairs[2].fromPath == "/pub/b.txt")
        #expect(swapCalls[2].pairs[3].toPath == "/pub/c.txt")
        #expect(swapCalls[2].pairs[5].toPath == "/pub/a.txt")
    }

    @Test("WebDAV and Cloud execute concurrently within provider bounds, enforce two-phase barrier, and roll back on error or cancellation")
    func boundedConcurrencyBarrierAndCancellationRollback() async throws {
        final class ConcurrencyTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var current = 0
            private var maxObserved = 0

            func enter() {
                lock.withLock {
                    current += 1
                    if current > maxObserved {
                        maxObserved = current
                    }
                }
            }

            func leave() {
                lock.withLock {
                    current -= 1
                }
            }

            var peak: Int {
                lock.withLock { maxObserved }
            }
        }

        // 1. WebDAV bounded concurrency (limit == 4) on 12 non-overlapping files
        let davCfg = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", username: "u")
        let davEntries = (0..<12).map { idx in
            FileEntry(url: URL(string: "https://dav.example.com/docs/f\(idx).txt")!, name: "f\(idx).txt", isDirectory: false, isRemote: true)
        }
        let davTargets = (0..<12).map { "g\($0).txt" }
        let davTracker = ConcurrencyTracker()
        let davProgress = LockedRecorder<Int>()
        let davResult = await BatchRenameService.execute(
            entries: davEntries,
            targetNames: davTargets,
            context: .remote(config: davCfg, parentPath: "/docs", password: nil, tailscaleRoute: nil, existingNames: Set(davEntries.map(\.name))),
            hooks: BatchRenameExecutorHooks(
                moveWebDAV: { _, _, _, _, _ in
                    davTracker.enter()
                    try? await Task.sleep(for: .milliseconds(15))
                    davTracker.leave()
                    return .success(())
                },
                writeLog: { _ in nil }
            ),
            onProgress: { davProgress.append($0.completed) }
        )
        let davExec = try davResult.get()
        #expect(davExec.completed.count == 12)
        #expect(davTracker.peak >= 2)
        #expect(davTracker.peak <= BatchRenameService.webDAVRenameConcurrency)
        let davProgressValues = davProgress.snapshot
        #expect(davProgressValues == davProgressValues.sorted())
        #expect(davProgressValues.last == 12)

        // 2. 123 Cloud respects lower concurrency bound (limit == 2)
        let cloud123Account = CloudDriveAccount(provider: .cloud123, displayName: "123 Pan")
        let cloudService = await MainActor.run { CloudDriveService() }
        let cloud123Entries = (0..<8).map { idx in
            FileEntry(
                url: CloudLocationURL.make(provider: .cloud123, accountID: cloud123Account.id, remoteID: "c\(idx)"),
                name: "item_\(idx).txt",
                isDirectory: false,
                isRemote: true,
                remoteID: "c\(idx)"
            )
        }
        let cloud123Tracker = ConcurrencyTracker()
        let cloud123Result = await BatchRenameService.execute(
            entries: cloud123Entries,
            targetNames: (0..<8).map { "renamed_\($0).txt" },
            context: .cloud(account: cloud123Account, existingNames: Set(cloud123Entries.map(\.name)), service: cloudService),
            hooks: BatchRenameExecutorHooks(
                renameCloud: { _, _, _ in
                    cloud123Tracker.enter()
                    try? await Task.sleep(for: .milliseconds(15))
                    cloud123Tracker.leave()
                    return .success(())
                },
                writeLog: { _ in nil }
            )
        )
        _ = try cloud123Result.get()
        #expect(cloud123Tracker.peak >= 2)
        #expect(cloud123Tracker.peak <= BatchRenameService.cloud123RenameConcurrency)

        // 3. Google Drive respects concurrency bound (limit == 4) and cancels cleanly mid-batch with full rollback
        let gdriveAccount = CloudDriveAccount(provider: .googleDrive, displayName: "Google Drive")
        let gdriveEntries = (0..<16).map { idx in
            FileEntry(
                url: CloudLocationURL.make(provider: .googleDrive, accountID: gdriveAccount.id, remoteID: "g\(idx)"),
                name: "photo_\(idx).jpg",
                isDirectory: false,
                isRemote: true,
                remoteID: "g\(idx)"
            )
        }
        let gdriveForward = LockedRecorder<String>()
        let gdriveRollback = LockedRecorder<String>()
        let gdriveTracker = ConcurrencyTracker()

        let task = Task {
            await BatchRenameService.execute(
                entries: gdriveEntries,
                targetNames: (0..<16).map { "trip_\($0).jpg" },
                context: .cloud(account: gdriveAccount, existingNames: Set(gdriveEntries.map(\.name)), service: cloudService),
                hooks: BatchRenameExecutorHooks(
                    renameCloud: { _, fileID, newName in
                        if newName.hasPrefix("photo_") {
                            gdriveRollback.append(fileID)
                            return .success(())
                        }
                        gdriveTracker.enter()
                        try? await Task.sleep(for: .milliseconds(25))
                        gdriveTracker.leave()
                        gdriveForward.append(fileID)
                        return .success(())
                    },
                    writeLog: { _ in nil }
                )
            )
        }
        try await Task.sleep(for: .milliseconds(35))
        task.cancel()
        let cancelResult = await task.value
        if case .success = cancelResult {
            Issue.record("Expected cancelled Google Drive batch rename to fail")
        }
        let completedForward = gdriveForward.snapshot
        let rolledBackIDs = gdriveRollback.snapshot
        #expect(gdriveTracker.peak <= BatchRenameService.googleDriveRenameConcurrency)
        #expect(completedForward.count < gdriveEntries.count)
        #expect(Set(rolledBackIDs) == Set(completedForward))
    }

    @Test("Mock-latency benchmark for 100 remote and cloud renames verifies speedup and reduced FTP process spawns")
    func mockLatencyBenchmarkFor100RemoteAndCloudRenames() async throws {
        let count = 100
        let perRequestDelay = Duration.milliseconds(4)
        let clock = ContinuousClock()

        // 1. Baseline sequential 100-item WebDAV latency vs parallel single-phase WebDAV
        let davCfg = ServerConnectionConfig(name: "DAV", kind: .webdav, host: "dav.example.com", username: "u")
        let davEntries = (0..<count).map { idx in
            FileEntry(url: URL(string: "https://dav.example.com/bench/p_\(idx).jpg")!, name: "p_\(idx).jpg", isDirectory: false, isRemote: true)
        }
        let davTargets = (0..<count).map { "vacation_\($0).jpg" }

        let baselineStart = clock.now
        for _ in 0..<count {
            try await Task.sleep(for: perRequestDelay)
        }
        let sequentialBaseline = baselineStart.duration(to: clock.now)

        let parallelStart = clock.now
        let davRes = await BatchRenameService.execute(
            entries: davEntries,
            targetNames: davTargets,
            context: .remote(config: davCfg, parentPath: "/bench", password: nil, tailscaleRoute: nil, existingNames: Set(davEntries.map(\.name))),
            hooks: BatchRenameExecutorHooks(
                moveWebDAV: { _, _, _, _, _ in
                    try? await Task.sleep(for: perRequestDelay)
                    return .success(())
                },
                writeLog: { _ in nil }
            )
        )
        let parallelDuration = parallelStart.duration(to: clock.now)
        #expect((try davRes.get()).completed.count == count)
        #expect(parallelDuration < sequentialBaseline)

        // 2. FTP 100-item single-phase (ceil(100/25) == 4 sessions) and two-phase (8 sessions) vs 200 sequential
        let ftpCfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", username: "alice")
        let singlePairs = (0..<count).map { FTPService.FTPRenamePair(fromPath: "/bench/p_\($0).jpg", toPath: "/bench/v_\($0).jpg") }
        let singleSpawns = LockedRecorder<Int>()
        let singleBatchRes = FTPService.renameFTPBatchWithExecutor(
            config: ftpCfg,
            pairs: singlePairs,
            quoteChunkExecutor: { commands, _, _ in
                singleSpawns.append(commands.count)
                return .success("")
            }
        )
        #expect(singleBatchRes.error == nil)
        #expect(singleSpawns.snapshot.count == 4)
        #expect(singleSpawns.snapshot.allSatisfy { $0 == 50 })

        // Two-phase FTP for 100 overlapping items uses 4 + 4 = 8 curl sessions (vs 200 previously)
        let twoPhaseSpawns = LockedRecorder<Int>()
        let ftpEntries = (0..<count).map { idx in
            FileEntry(url: URL(string: "ftp://ftp.example.com/bench/f_\(idx).jpg")!, name: "f_\(idx).jpg", isDirectory: false, isRemote: true)
        }
        let cyclicTargets = (0..<count).map { idx in "f_\((idx + 1) % count).jpg" }
        let twoPhaseFTPRes = await BatchRenameService.execute(
            entries: ftpEntries,
            targetNames: cyclicTargets,
            context: .remote(config: ftpCfg, parentPath: "/bench", password: nil, tailscaleRoute: nil, existingNames: Set(ftpEntries.map(\.name))),
            hooks: BatchRenameExecutorHooks(
                renameFTPBatch: { config, pairs, password, route, ignoreErrors in
                    FTPService.renameFTPBatchWithExecutor(
                        config: config,
                        pairs: pairs,
                        password: password,
                        tailscaleRoute: route,
                        ignoreErrors: ignoreErrors,
                        quoteChunkExecutor: { commands, _, _ in
                            twoPhaseSpawns.append(commands.count)
                            return .success("")
                        }
                    )
                },
                writeLog: { _ in nil }
            )
        )
        #expect((try twoPhaseFTPRes.get()).completed.count == count)
        #expect(twoPhaseSpawns.snapshot.count == 8)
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

    @Test("loadLocalSiblingNamesByParent reads visible and hidden siblings once per unique parent directory")
    func loadLocalSiblingNamesByParentIsolationAndHiddenFiles() throws {
        let dirA = try makeTempDir()
        let dirB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let fileA = dirA.appendingPathComponent("a.txt")
        let siblingA = dirA.appendingPathComponent("onlyA.txt")
        let hiddenA = dirA.appendingPathComponent(".hiddenA")
        let fileB = dirB.appendingPathComponent("b.txt")
        let siblingB = dirB.appendingPathComponent("onlyB.txt")
        let hiddenB = dirB.appendingPathComponent(".hiddenB")

        for url in [fileA, siblingA, hiddenA, fileB, siblingB, hiddenB] {
            try Data("x".utf8).write(to: url)
        }

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)
        let keyA = BatchRenameService.localParentDirectoryKey(for: fileA)
        let keyB = BatchRenameService.localParentDirectoryKey(for: fileB)

        // Single directory merges caller-provided existingNames with on-disk visible and hidden siblings
        let singleSnapshot = BatchRenameService.loadLocalSiblingNamesByParent(
            for: [entryA],
            existingNames: ["virtual.txt"]
        )
        let namesA = try #require(singleSnapshot[keyA])
        #expect(namesA.contains("a.txt"))
        #expect(namesA.contains("onlyA.txt"))
        #expect(namesA.contains(".hiddenA"))
        #expect(namesA.contains("virtual.txt"))

        // Multi-directory selection isolates each parent directory's on-disk siblings
        let multiSnapshot = BatchRenameService.loadLocalSiblingNamesByParent(
            for: [entryA, entryB],
            existingNames: ["onlyA.txt", "onlyB.txt"]
        )
        let multiA = try #require(multiSnapshot[keyA])
        let multiB = try #require(multiSnapshot[keyB])
        #expect(multiA.contains("onlyA.txt"))
        #expect(multiA.contains(".hiddenA"))
        #expect(!multiA.contains("onlyB.txt"))
        #expect(multiB.contains("onlyB.txt"))
        #expect(multiB.contains(".hiddenB"))
        #expect(!multiB.contains("onlyA.txt"))

        // BatchRenameTargetContext.local carries existingNames and keeps bare .local source-compatible
        let defaultLocal: BatchRenameTargetContext = .local
        #expect(defaultLocal.existingSiblingNames.isEmpty)
        let populatedLocal: BatchRenameTargetContext = .local(existingNames: ["onlyA.txt"])
        #expect(populatedLocal.existingSiblingNames == ["onlyA.txt"])
    }

    @MainActor
    @Test("Local preview detects visible, hidden, case-insensitive, and per-directory sibling collisions")
    func localSiblingCollisionsVisibleHiddenCaseInsensitiveAndMultiDirectory() throws {
        let dirA = try makeTempDir()
        let dirB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let alphaURL = dirA.appendingPathComponent("alpha.txt")
        let takenURL = dirA.appendingPathComponent("taken.txt")
        let hiddenURL = dirA.appendingPathComponent(".secret.txt")
        try Data("a".utf8).write(to: alphaURL)
        try Data("t".utf8).write(to: takenURL)
        try Data("h".utf8).write(to: hiddenURL)

        let conflictPrefix = GotooL10n.text("batchRename.preview.error.collision", defaultValue: "Conflict")

        let wc = BatchRenameWindowController(entries: [FileService.makeEntry(for: alphaURL)])
        defer { wc.close() }
        let table = wc.previewTableForTesting
        let newCol = try #require(table.tableColumns.first(where: { $0.identifier.rawValue == "new" }))

        // 1. Visible unselected sibling collision
        wc.setFindReplaceForTesting(find: "alpha", replace: "taken")
        #expect(wc.applyButtonForTesting.isEnabled == false)
        #expect(wc.summaryLabelForTesting.stringValue.contains("taken.txt"))
        let visibleCell = try #require(wc.tableView(table, viewFor: newCol, row: 0) as? NSTableCellView)
        let visibleIcon = try #require(visibleCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!visibleIcon.isHidden)
        #expect(visibleCell.textField?.stringValue.contains(conflictPrefix) == true)

        // 2. Editing the rule to resolve clears the conflict and re-enables Apply
        wc.setFindReplaceForTesting(find: "alpha", replace: "resolved")
        #expect(wc.applyButtonForTesting.isEnabled == true)
        let resolvedCell = try #require(wc.tableView(table, viewFor: newCol, row: 0) as? NSTableCellView)
        let resolvedIcon = try #require(resolvedCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(resolvedIcon.isHidden)

        // 3. Case-insensitive collision matches APFS local rename semantics
        wc.setFindReplaceForTesting(find: "alpha", replace: "TAKEN")
        #expect(wc.applyButtonForTesting.isEnabled == false)
        let caseCell = try #require(wc.tableView(table, viewFor: newCol, row: 0) as? NSTableCellView)
        let caseIcon = try #require(caseCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!caseIcon.isHidden)
        #expect(caseCell.textField?.stringValue.contains(conflictPrefix) == true)

        // 4. Hidden unselected sibling collision
        wc.setFindReplaceForTesting(find: "alpha", replace: ".secret")
        #expect(wc.applyButtonForTesting.isEnabled == false)
        let hiddenCell = try #require(wc.tableView(table, viewFor: newCol, row: 0) as? NSTableCellView)
        let hiddenIcon = try #require(hiddenCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!hiddenIcon.isHidden)
        #expect(hiddenCell.textField?.stringValue.contains(conflictPrefix) == true)

        // 5. Multi-directory selection allows identical names across different folders and blocks only true same-folder collisions
        let photoA = dirA.appendingPathComponent("photo.txt")
        let photoB = dirB.appendingPathComponent("photo.txt")
        try Data("1".utf8).write(to: photoA)
        try Data("2".utf8).write(to: photoB)

        let multiWC = BatchRenameWindowController(
            entries: [FileService.makeEntry(for: photoA), FileService.makeEntry(for: photoB)],
            context: .local(existingNames: ["photo.txt", "taken.txt"])
        )
        defer { multiWC.close() }
        let multiTable = multiWC.previewTableForTesting
        let multiNewCol = try #require(multiTable.tableColumns.first(where: { $0.identifier.rawValue == "new" }))

        multiWC.setFindReplaceForTesting(find: "photo", replace: "clean")
        #expect(multiWC.applyButtonForTesting.isEnabled == true)
        let cleanCellA = try #require(multiWC.tableView(multiTable, viewFor: multiNewCol, row: 0) as? NSTableCellView)
        let cleanCellB = try #require(multiWC.tableView(multiTable, viewFor: multiNewCol, row: 1) as? NSTableCellView)
        let cleanIconA = try #require(cleanCellA.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        let cleanIconB = try #require(cleanCellB.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(cleanIconA.isHidden)
        #expect(cleanIconB.isHidden)

        // Only dirA contains taken.txt; row 0 collides while row 1 in dirB remains clean
        multiWC.setFindReplaceForTesting(find: "photo", replace: "taken")
        #expect(multiWC.applyButtonForTesting.isEnabled == false)
        let conflictCellA = try #require(multiWC.tableView(multiTable, viewFor: multiNewCol, row: 0) as? NSTableCellView)
        let cleanTargetCellB = try #require(multiWC.tableView(multiTable, viewFor: multiNewCol, row: 1) as? NSTableCellView)
        let conflictIconA = try #require(conflictCellA.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        let cleanTargetIconB = try #require(cleanTargetCellB.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!conflictIconA.isHidden)
        #expect(conflictCellA.textField?.stringValue.contains(conflictPrefix) == true)
        #expect(cleanTargetIconB.isHidden)
    }

    @MainActor
    @Test("Execution failure restores pipeline step row controls immediately and refreshes local sibling snapshot")
    func executionFailureRestoresRowControlsAndRefreshesLocalSiblings() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        let entries = [FileService.makeEntry(for: fileA), FileService.makeEntry(for: fileB)]

        // 3-step pipeline failure + external file creation during execution
        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }
        wc.suppressErrorAlertsForTesting = true

        var step2 = BatchRenameRule()
        step2.mode = .caseChange
        step2.caseStyle = .lower
        wc.addStepForTesting(step2)

        var step3 = BatchRenameRule()
        step3.mode = .addReplace
        wc.addStepForTesting(step3)

        wc.selectStepForTesting(at: 0)
        wc.setFindReplaceForTesting(find: "alpha", replace: "external")
        #expect(wc.applyButtonForTesting.isEnabled == true)

        let externalURL = dir.appendingPathComponent("external.txt")
        wc.executorHooks = BatchRenameExecutorHooks(
            renameLocalBatch: { _ in
                try? Data("new".utf8).write(to: externalURL)
                return .failure(FileOpError(message: "Simulated failure"))
            }
        )

        wc.triggerPerformRenameForTesting()
        #expect(wc.progressSpinnerForTesting.isHidden == false)
        for index in 0..<3 {
            let controls = try #require(wc.stepRowControlsForTesting(at: index))
            #expect(controls.enableCheck.isEnabled == false)
            #expect(controls.upBtn.isEnabled == false)
            #expect(controls.downBtn.isEnabled == false)
            #expect(controls.removeBtn.isEnabled == false)
        }

        await wc.waitForExecutionForTesting()

        #expect(wc.progressSpinnerForTesting.isHidden == true)

        let row0 = try #require(wc.stepRowControlsForTesting(at: 0))
        let row1 = try #require(wc.stepRowControlsForTesting(at: 1))
        let row2 = try #require(wc.stepRowControlsForTesting(at: 2))

        #expect(row0.enableCheck.isEnabled == true)
        #expect(row0.upBtn.isEnabled == false)
        #expect(row0.downBtn.isEnabled == true)
        #expect(row0.removeBtn.isEnabled == true)

        #expect(row1.enableCheck.isEnabled == true)
        #expect(row1.upBtn.isEnabled == true)
        #expect(row1.downBtn.isEnabled == true)
        #expect(row1.removeBtn.isEnabled == true)

        #expect(row2.enableCheck.isEnabled == true)
        #expect(row2.upBtn.isEnabled == true)
        #expect(row2.downBtn.isEnabled == false)
        #expect(row2.removeBtn.isEnabled == true)

        // Refreshed local sibling snapshot detects newly created external.txt as a live conflict
        #expect(wc.applyButtonForTesting.isEnabled == false)
        let table = wc.previewTableForTesting
        let newCol = try #require(table.tableColumns.first(where: { $0.identifier.rawValue == "new" }))
        let cell = try #require(wc.tableView(table, viewFor: newCol, row: 0) as? NSTableCellView)
        let icon = try #require(cell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        let conflictPrefix = GotooL10n.text("batchRename.preview.error.collision", defaultValue: "Conflict")
        #expect(!icon.isHidden)
        #expect(cell.textField?.stringValue.contains(conflictPrefix) == true)

        // Single-step pipeline preserves disabled up/down/remove buttons after failure
        let singleWC = BatchRenameWindowController(entries: entries)
        defer { singleWC.close() }
        singleWC.suppressErrorAlertsForTesting = true
        singleWC.setFindReplaceForTesting(find: "beta", replace: "gamma")
        singleWC.executorHooks = BatchRenameExecutorHooks(
            renameLocalBatch: { _ in .failure(FileOpError(message: "Single step failure")) }
        )
        singleWC.triggerPerformRenameForTesting()
        await singleWC.waitForExecutionForTesting()

        let onlyRow = try #require(singleWC.stepRowControlsForTesting(at: 0))
        #expect(singleWC.progressSpinnerForTesting.isHidden == true)
        #expect(onlyRow.enableCheck.isEnabled == true)
        #expect(onlyRow.upBtn.isEnabled == false)
        #expect(onlyRow.downBtn.isEnabled == false)
        #expect(onlyRow.removeBtn.isEnabled == false)
    }

    @MainActor
    @Test("Execution cancellation hides spinner and immediately restores pipeline step row controls")
    func executionCancellationRestoresRowControls() async throws {
        let cloudAccount = CloudDriveAccount(provider: .cloud123, displayName: "123 Pan")
        let cloudService = CloudDriveService()
        let cloudA = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f1"),
            name: "alpha.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f1"
        )
        let cloudB = FileEntry(
            url: CloudLocationURL.make(provider: .cloud123, accountID: cloudAccount.id, remoteID: "f2"),
            name: "beta.txt",
            isDirectory: false,
            isRemote: true,
            remoteID: "f2"
        )

        let wc = BatchRenameWindowController(
            entries: [cloudA, cloudB],
            context: .cloud(account: cloudAccount, existingNames: ["alpha.txt", "beta.txt"], service: cloudService)
        )
        defer { wc.close() }
        wc.suppressErrorAlertsForTesting = true

        var step2 = BatchRenameRule()
        step2.mode = .caseChange
        step2.caseStyle = .lower
        wc.addStepForTesting(step2)

        var step3 = BatchRenameRule()
        step3.mode = .addReplace
        wc.addStepForTesting(step3)

        wc.selectStepForTesting(at: 0)
        wc.setFindReplaceForTesting(find: "alpha", replace: "renamed")

        wc.executorHooks = BatchRenameExecutorHooks(
            renameCloud: { _, _, _ in
                try? await Task.sleep(for: .seconds(5))
                return .failure(FileOpError(message: "Cancelled"))
            }
        )

        wc.triggerPerformRenameForTesting()
        #expect(wc.progressSpinnerForTesting.isHidden == false)
        for index in 0..<3 {
            let controls = try #require(wc.stepRowControlsForTesting(at: index))
            #expect(controls.enableCheck.isEnabled == false)
            #expect(controls.upBtn.isEnabled == false)
            #expect(controls.downBtn.isEnabled == false)
            #expect(controls.removeBtn.isEnabled == false)
        }

        wc.triggerCancelForTesting()
        await wc.waitForExecutionForTesting()

        #expect(wc.progressSpinnerForTesting.isHidden == true)

        let row0 = try #require(wc.stepRowControlsForTesting(at: 0))
        let row1 = try #require(wc.stepRowControlsForTesting(at: 1))
        let row2 = try #require(wc.stepRowControlsForTesting(at: 2))

        #expect(row0.enableCheck.isEnabled == true)
        #expect(row0.upBtn.isEnabled == false)
        #expect(row0.downBtn.isEnabled == true)
        #expect(row0.removeBtn.isEnabled == true)

        #expect(row1.enableCheck.isEnabled == true)
        #expect(row1.upBtn.isEnabled == true)
        #expect(row1.downBtn.isEnabled == true)
        #expect(row1.removeBtn.isEnabled == true)

        #expect(row2.enableCheck.isEnabled == true)
        #expect(row2.upBtn.isEnabled == true)
        #expect(row2.downBtn.isEnabled == false)
        #expect(row2.removeBtn.isEnabled == true)
    }
}

@Suite("BatchRename Pipeline Accessibility Tests", .serialized)
struct BatchRenamePipelineAccessibilityTests {

    @MainActor
    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel

        init(message: String, priority: NSAccessibilityPriorityLevel) {
            self.message = message
            self.priority = priority
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority))
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-batch-rename-a11y-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    @MainActor
    private func makeEntries(in dir: URL, names: [String] = ["IMG_001.JPG", "IMG_002.JPG"]) throws -> [FileEntry] {
        try names.map { name in
            let url = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return FileService.makeEntry(for: url)
        }
    }

    @MainActor
    @Test("BatchRenameStepRowView supports keyboard selection, arrow navigation, key-view loop order, and hairline unfocused border")
    func keyboardSelectionArrowNavigationAndKeyViewLoopOrder() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let wc = BatchRenameWindowController(entries: entries)
        wc.announcementService = service
        defer { wc.close() }

        var secondRule = BatchRenameRule()
        secondRule.mode = .caseChange
        wc.addStepForTesting(secondRule)

        let window = try #require(wc.window)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()

        let step0 = try #require(wc.stepRowControlsForTesting(at: 0))
        let step1 = try #require(wc.stepRowControlsForTesting(at: 1))

        #expect(step0.row.requiresFullKeyboardAccess == false)
        #expect(step1.row.requiresFullKeyboardAccess == false)
        #expect(step0.row.canBecomeKeyView)
        #expect(step1.row.canBecomeKeyView)

        let loopViews = GotooKeyViewLoop.focusableViews(in: content)
        let idxRow0 = try #require(loopViews.firstIndex(where: { $0 === step0.row }))
        let idxRow1 = try #require(loopViews.firstIndex(where: { $0 === step1.row }))
        #expect(idxRow0 < idxRow1)

        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(step0.row.layer?.borderWidth == DesignTokens.strokeHairline)
        }

        #expect(window.makeFirstResponder(step0.row))
        step0.row.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(window.firstResponder === step1.row)

        step1.row.keyDown(with: try makeKeyEvent(keyCode: 126))
        #expect(window.firstResponder === step0.row)

        poster.posted.removeAll()
        step0.row.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(wc.selectedStepIndexForTesting == 0)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)

        step0.row.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(window.firstResponder === step1.row)
        poster.posted.removeAll()
        step1.row.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(wc.selectedStepIndexForTesting == 1)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)
    }

    @MainActor
    @Test("Pipeline add, reorder, and remove restore focus with boundary fallback and post announcements")
    func focusRestorationAndAnnouncementsAcrossStepMutations() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: poster, deduplicationWindow: 0)
        let wc = BatchRenameWindowController(entries: entries)
        wc.announcementService = service
        defer { wc.close() }

        let window = try #require(wc.window)

        // 1. Add step while focused on step 0 row -> focus restored to step 0 row, add announced
        let initialStep0 = try #require(wc.stepRowControlsForTesting(at: 0))
        #expect(window.makeFirstResponder(initialStep0.row))
        poster.posted.removeAll()
        wc.triggerAddRuleStepForTesting()
        #expect(wc.currentStepsForTesting.count == 2)
        let afterAddStep0 = try #require(wc.stepRowControlsForTesting(at: 0))
        #expect(window.firstResponder === afterAddStep0.row)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)

        // 2. Move step 1 up to index 0 while focused on upBtn -> upBtn disables at index 0, focus falls back to row 0
        let beforeMoveStep1 = try #require(wc.stepRowControlsForTesting(at: 1))
        #expect(beforeMoveStep1.upBtn.isEnabled)
        #expect(window.makeFirstResponder(beforeMoveStep1.upBtn))
        poster.posted.removeAll()
        wc.moveStepForTesting(from: 1, to: 0)
        let afterMoveStep0 = try #require(wc.stepRowControlsForTesting(at: 0))
        #expect(!afterMoveStep0.upBtn.isEnabled)
        #expect(window.firstResponder === afterMoveStep0.row)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)

        // 3. Remove step 0 down to single remaining step while focused on removeBtn -> removeBtn disables, focus falls back to remaining row
        #expect(afterMoveStep0.removeBtn.isEnabled)
        #expect(window.makeFirstResponder(afterMoveStep0.removeBtn))
        poster.posted.removeAll()
        wc.removeStepForTesting(at: 0)
        #expect(wc.currentStepsForTesting.count == 1)
        let remainingStep0 = try #require(wc.stepRowControlsForTesting(at: 0))
        #expect(!remainingStep0.removeBtn.isEnabled)
        #expect(window.firstResponder === remainingStep0.row)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)
    }

    @MainActor
    @Test("Step rows expose VoiceOver container semantics, contextual button labels, and AI template label association")
    func voiceOverContainerSemanticsContextualLabelsAndAIHintAssociation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }

        var secondRule = BatchRenameRule()
        secondRule.mode = .caseChange
        wc.addStepForTesting(secondRule)

        let step0 = try #require(wc.stepRowControlsForTesting(at: 0))
        let step1 = try #require(wc.stepRowControlsForTesting(at: 1))

        #expect(step0.row.isAccessibilityElement() == false)
        #expect(step0.row.accessibilityRole() == .row)
        #expect(step0.row.isAccessibilitySelected() == false)
        #expect(step1.row.isAccessibilitySelected() == true)

        let row0Label = try #require(step0.row.accessibilityLabel())
        let row1Label = try #require(step1.row.accessibilityLabel())
        #expect(row0Label.contains("1"))
        #expect(row0Label.contains(BatchRenameRule.Mode.addReplace.localizedTitle))
        #expect(row1Label.contains("2"))
        #expect(row1Label.contains(BatchRenameRule.Mode.caseChange.localizedTitle))

        let row0Children = try #require(step0.row.accessibilityChildren())
        #expect(row0Children.count == 4)

        for control: NSView in [step0.enableCheck, step0.upBtn, step0.downBtn, step0.removeBtn] {
            let label = try #require(control.accessibilityLabel())
            #expect(label.contains("1"))
            #expect(label.contains(BatchRenameRule.Mode.addReplace.localizedTitle))
        }
        for control: NSView in [step1.enableCheck, step1.upBtn, step1.downBtn, step1.removeBtn] {
            let label = try #require(control.accessibilityLabel())
            #expect(label.contains("2"))
            #expect(label.contains(BatchRenameRule.Mode.caseChange.localizedTitle))
        }

        #expect(step0.row.accessibilityPerformPress())
        #expect(wc.selectedStepIndexForTesting == 0)
        #expect(step0.row.isAccessibilitySelected() == true)

        wc.selectModeForTesting(.template)
        #expect((wc.templateFieldForTesting.accessibilityTitleUIElement() as? NSObject) === wc.templateLabelForTesting)

        wc.selectModeForTesting(.aiSemantic)
        #expect((wc.templateFieldForTesting.accessibilityTitleUIElement() as? NSObject) === wc.aiHintLabelForTesting)
    }

    @MainActor
    @Test("Checkboxes and step action buttons enforce 24pt minimum pointer targets and 4pt gaps at 1.0x text scale")
    func minimumPointerTargetSizesAndStepRowSpacingAtDefaultScale() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }

        var secondRule = BatchRenameRule()
        secondRule.mode = .range
        wc.addStepForTesting(secondRule)
        wc.applyTextScale()
        wc.window?.contentView?.layoutSubtreeIfNeeded()

        for check in wc.formCheckboxesForTesting {
            #expect(check.frame.height >= DesignTokens.minPointerTarget)
            #expect(check.frame.width >= DesignTokens.minPointerTarget)
        }

        for index in 0..<wc.currentStepsForTesting.count {
            let step = try #require(wc.stepRowControlsForTesting(at: index))
            step.row.layoutSubtreeIfNeeded()
            #expect(step.row.frame.height >= 32)
            #expect(step.enableCheck.frame.width >= DesignTokens.minPointerTarget)
            #expect(step.enableCheck.frame.height >= DesignTokens.minPointerTarget)
            for btn in [step.upBtn, step.downBtn, step.removeBtn] {
                #expect(btn.frame.width >= DesignTokens.minPointerTarget)
                #expect(btn.frame.height >= DesignTokens.minPointerTarget)
            }
            #expect(step.downBtn.frame.minX - step.upBtn.frame.maxX >= 4)
            #expect(step.removeBtn.frame.minX - step.downBtn.frame.maxX >= 4)
        }
    }

    @MainActor
    @Test("Preview cells expose non-color warning icons, text prefixes, and accessibility labels for validation errors")
    func previewCellsShowNonColorErrorIndicatorsAndAccessibilityLabels() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir, names: ["alpha.txt", "beta.txt"])

        // Invalid name error
        let invalidWC = BatchRenameWindowController(entries: entries)
        defer { invalidWC.close() }
        invalidWC.setFindReplaceForTesting(find: "alpha", replace: "bad/name")
        let invalidTable = invalidWC.previewTableForTesting
        let newCol = try #require(invalidTable.tableColumns.first(where: { $0.identifier.rawValue == "new" }))
        let invalidCell = try #require(invalidWC.tableView(invalidTable, viewFor: newCol, row: 0) as? NSTableCellView)
        let invalidIcon = try #require(invalidCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!invalidIcon.isHidden)
        let invalidText = try #require(invalidCell.textField?.stringValue)
        let invalidPrefix = GotooL10n.text("batchRename.preview.error.invalid", defaultValue: "Invalid")
        #expect(invalidText.contains(invalidPrefix))
        #expect(invalidCell.accessibilityLabel()?.contains(invalidPrefix) == true)

        // Duplicate name error
        let dupWC = BatchRenameWindowController(entries: entries)
        defer { dupWC.close() }
        dupWC.setFindReplaceForTesting(find: "alpha", replace: "beta")
        let dupTable = dupWC.previewTableForTesting
        let dupNewCol = try #require(dupTable.tableColumns.first(where: { $0.identifier.rawValue == "new" }))
        let dupCell = try #require(dupWC.tableView(dupTable, viewFor: dupNewCol, row: 0) as? NSTableCellView)
        let dupIcon = try #require(dupCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!dupIcon.isHidden)
        let dupPrefix = GotooL10n.text("batchRename.preview.error.duplicate", defaultValue: "Duplicate")
        #expect(dupCell.textField?.stringValue.contains(dupPrefix) == true)
        #expect(dupCell.accessibilityLabel()?.contains(dupPrefix) == true)

        // Collision error with existing sibling
        let cloudAccount = CloudDriveAccount(provider: .cloud123, displayName: "123 Pan")
        let cloudService = CloudDriveService()
        let collisionWC = BatchRenameWindowController(
            entries: [entries[0]],
            context: .cloud(account: cloudAccount, existingNames: ["existing.txt"], service: cloudService)
        )
        defer { collisionWC.close() }
        collisionWC.setFindReplaceForTesting(find: "alpha", replace: "existing")
        let colTable = collisionWC.previewTableForTesting
        let colNewCol = try #require(colTable.tableColumns.first(where: { $0.identifier.rawValue == "new" }))
        let colCell = try #require(collisionWC.tableView(colTable, viewFor: colNewCol, row: 0) as? NSTableCellView)
        let colIcon = try #require(colCell.subviews.first(where: { $0 is GotooCenteredSymbolView }))
        #expect(!colIcon.isHidden)
        let colPrefix = GotooL10n.text("batchRename.preview.error.collision", defaultValue: "Conflict")
        #expect(colCell.textField?.stringValue.contains(colPrefix) == true)
        #expect(colCell.accessibilityLabel()?.contains(colPrefix) == true)
    }

    @MainActor
    @Test("Dynamic horizontal layout prevents label clipping at 200% text scale while keeping fields bounded")
    func labelsDoNotClipAt200PercentTextScale() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(2.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeEntries(in: dir)

        let wc = BatchRenameWindowController(entries: entries)
        defer { wc.close() }
        wc.window?.setContentSize(NSSize(width: 660, height: 530))
        wc.applyTextScale()

        for mode in BatchRenameRule.Mode.allCases {
            wc.selectModeForTesting(mode)
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            for label in wc.formLabelsForTesting {
                guard !label.isHidden, !(label.superview?.isHidden ?? false) else { continue }
                #expect(label.frame.width >= ceil(label.intrinsicContentSize.width))
                #expect(label.frame.height >= ceil(label.intrinsicContentSize.height))
            }
            if mode == .template || mode == .aiSemantic {
                #expect(wc.templateFieldForTesting.frame.width >= 140)
            }
        }
    }
}
