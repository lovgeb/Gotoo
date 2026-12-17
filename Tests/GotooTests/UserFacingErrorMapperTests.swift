import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("UserFacingErrorMapper & AI Status Tests")
struct UserFacingErrorMapperTests {

    private func expectedActionMessage(action: String, reason: String) -> String {
        String(
            format: GotooAIL10n.text("error.format.actionFailedReason", defaultValue: "%@ failed: %@"),
            action,
            reason
        )
    }

    @Test("Maps permission denied errors to plain copy with recovery guidance")
    func mapsPermissionDenied() {
        let cocoaErr = CocoaError(.fileReadNoPermission)
        let mappedCocoa = UserFacingErrorMapper.map(cocoaErr, action: "打开文件")
        let permissionDeniedReason = GotooAIL10n.text(
            "error.permissionDenied.message",
            defaultValue: "You do not have permission to access or modify this item"
        )
        #expect(mappedCocoa.message == expectedActionMessage(action: "打开文件", reason: permissionDeniedReason))
        #expect(!mappedCocoa.message.contains("NSCocoaErrorDomain"))
        #expect(mappedCocoa.recoverySuggestion?.isEmpty == false)
        #expect(mappedCocoa.technicalDetail?.contains("NSCocoaErrorDomain") == true)

        let posixErr = POSIXError(.EACCES)
        let mappedPOSIX = UserFacingErrorMapper.map(posixErr)
        #expect(mappedPOSIX.message == permissionDeniedReason)
        #expect(!mappedPOSIX.message.contains("NSPOSIXErrorDomain"))
        #expect(mappedPOSIX.recoverySuggestion?.isEmpty == false)
        #expect(mappedPOSIX.technicalDetail?.contains("NSPOSIXErrorDomain") == true)
    }

    @Test("Maps file locked and read-only volume errors to plain copy with recovery guidance")
    func mapsFileLockedAndReadOnly() {
        let lockedErr = CocoaError(.fileLocking)
        let mappedLocked = UserFacingErrorMapper.map(lockedErr, action: "重命名文件")
        let lockedReason = GotooAIL10n.text(
            "error.cocoa.fileLocked.message",
            defaultValue: "The file is currently locked or in use by another app"
        )
        #expect(mappedLocked.message == expectedActionMessage(action: "重命名文件", reason: lockedReason))
        #expect(!mappedLocked.message.contains("NSCocoaErrorDomain"))
        #expect(mappedLocked.recoverySuggestion?.isEmpty == false)

        let readOnlyErr = CocoaError(.fileWriteVolumeReadOnly)
        let mappedRO = UserFacingErrorMapper.map(readOnlyErr)
        #expect(
            mappedRO.message
                == GotooAIL10n.text(
                    "error.volumeReadOnly.message",
                    defaultValue: "The destination volume is read-only and cannot be modified"
                )
        )
        #expect(mappedRO.recoverySuggestion?.isEmpty == false)

        let busyErr = POSIXError(.EBUSY)
        let mappedBusy = UserFacingErrorMapper.map(busyErr)
        #expect(
            mappedBusy.message
                == GotooAIL10n.text(
                    "error.posix.busy.message",
                    defaultValue: "The file or volume is in use by another app"
                )
        )
        #expect(mappedBusy.recoverySuggestion?.isEmpty == false)
    }

    @Test("Maps disk full errors to plain copy with recovery guidance")
    func mapsDiskFull() {
        let cocoaFull = CocoaError(.fileWriteOutOfSpace)
        let mappedCocoa = UserFacingErrorMapper.map(cocoaFull, action: "复制文件")
        let outOfSpaceReason = GotooAIL10n.text(
            "error.outOfSpace.message",
            defaultValue: "Not enough free disk space"
        )
        #expect(mappedCocoa.message == expectedActionMessage(action: "复制文件", reason: outOfSpaceReason))
        #expect(!mappedCocoa.message.contains("NSCocoaErrorDomain"))
        #expect(
            mappedCocoa.recoverySuggestion
                == GotooAIL10n.text(
                    "error.outOfSpace.recovery",
                    defaultValue: "Empty the Trash or free up some storage space, then try again."
                )
        )

        let posixFull = POSIXError(.ENOSPC)
        let mappedPOSIX = UserFacingErrorMapper.map(posixFull)
        #expect(mappedPOSIX.message == outOfSpaceReason)
        #expect(mappedPOSIX.recoverySuggestion?.isEmpty == false)
    }

    @Test("Maps missing file errors to plain copy with recovery guidance")
    func mapsMissingFile() {
        let cocoaMissing = CocoaError(.fileReadNoSuchFile)
        let mappedCocoa = UserFacingErrorMapper.map(cocoaMissing, action: "读取文件")
        let notFoundReason = GotooAIL10n.text(
            "error.notFound.message",
            defaultValue: "The target file or folder could not be found"
        )
        #expect(mappedCocoa.message == expectedActionMessage(action: "读取文件", reason: notFoundReason))
        #expect(!mappedCocoa.message.contains("NSCocoaErrorDomain"))
        #expect(mappedCocoa.recoverySuggestion?.isEmpty == false)

        let posixMissing = POSIXError(.ENOENT)
        let mappedPOSIX = UserFacingErrorMapper.map(posixMissing)
        #expect(mappedPOSIX.message == notFoundReason)
        #expect(mappedPOSIX.recoverySuggestion?.isEmpty == false)
    }

    @Test("Maps offline URLError to plain copy with recovery guidance")
    func mapsOfflineURLError() {
        let offline = URLError(.notConnectedToInternet)
        let mapped = UserFacingErrorMapper.map(offline, action: "连接云盘")
        let offlineReason = GotooAIL10n.text(
            "error.url.offline.message",
            defaultValue: "Not connected to the internet"
        )
        #expect(mapped.message == expectedActionMessage(action: "连接云盘", reason: offlineReason))
        #expect(!mapped.message.contains("NSURLErrorDomain"))
        #expect(
            mapped.recoverySuggestion
                == GotooAIL10n.text(
                    "error.url.offline.recovery",
                    defaultValue: "Check your Wi-Fi or wired network connection and try again."
                )
        )
        #expect(mapped.technicalDetail?.contains("NSURLErrorDomain") == true)
    }

    @Test("FileOpError.from populates recoverySuggestion and technicalDetail while preserving legacy init")
    func fileOpErrorFactoryAndBackwardsCompatibility() {
        let legacy = FileOpError(message: "自定义错误")
        #expect(legacy.message == "自定义错误")
        #expect(legacy.recoverySuggestion == nil)
        #expect(legacy.technicalDetail == nil)
        #expect(legacy.inlineSummary == "自定义错误")

        let wrapped = FileOpError.from(URLError(.timedOut), action: "下载文件")
        let timedOutReason = GotooAIL10n.text(
            "error.url.timedOut.message",
            defaultValue: "The network request timed out"
        )
        #expect(wrapped.message == expectedActionMessage(action: "下载文件", reason: timedOutReason))
        #expect(wrapped.recoverySuggestion?.isEmpty == false)
        #expect(wrapped.technicalDetail?.contains("NSURLErrorDomain") == true)
        #expect(wrapped.inlineSummary.contains(wrapped.message))
    }

    @Test("AIWorkspaceCoordinator delivers index activity events to multiple observers and supports removal")
    @MainActor
    func multiObserverIndexActivityNotifications() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ai-observer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleFile = dir.appendingPathComponent("note.txt")
        try Data("hello gotoo semantic index".utf8).write(to: sampleFile)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("index.sqlite"))
        var eventsA: [Bool] = []
        var eventsB: [Bool] = []
        var removedEvents: [Bool] = []

        let idA = coordinator.addIndexActivityObserver { active in
            eventsA.append(active)
        }
        let idB = coordinator.addIndexActivityObserver { active in
            eventsB.append(active)
        }
        let idRemoved = coordinator.addIndexActivityObserver { active in
            removedEvents.append(active)
        }
        coordinator.removeIndexActivityObserver(idRemoved)

        var settings = AISettings()
        settings.backgroundIndexingEnabled = true
        coordinator.scheduleBackgroundIndex(for: dir, settings: settings, force: true)

        for _ in 0..<80 {
            if eventsA.contains(false) && eventsB.contains(false) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        coordinator.removeIndexActivityObserver(idA)
        coordinator.removeIndexActivityObserver(idB)

        #expect(eventsA == [true, false])
        #expect(eventsB == [true, false])
        #expect(removedEvents.isEmpty)
    }

    @Test("probeEngineStatus omits BYOK and raw loopback jargon while keeping strictLocal block indicator")
    @MainActor
    func probeEngineStatusUsesPlainCopy() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-probe-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("probe.sqlite"))

        var strictAI = AISettings()
        strictAI.privacyMode = .strictLocal
        strictAI.ollamaBaseURL = "http://192.0.2.1:11434/v1"
        let strictStatus = await coordinator.probeEngineStatus(settings: strictAI, cloudAPIKey: nil)
        #expect(strictStatus.contains("已拦截"))
        #expect(!strictStatus.contains("回环"))
        #expect(!strictStatus.contains("BYOK"))

        var hybridAI = AISettings()
        hybridAI.privacyMode = .hybridOptIn
        hybridAI.ollamaBaseURL = "http://127.0.0.1:1/v1"
        let hybridStatus = await coordinator.probeEngineStatus(settings: hybridAI, cloudAPIKey: nil)
        #expect(!hybridStatus.contains("BYOK"))
        #expect(hybridStatus.contains("云端模型"))
    }

    @Test("PreferencesCatalog preserves power-user search keywords while using plain visible copy")
    func preferencesCatalogKeepsSearchKeywords() {
        let aiEntries = PreferenceSearchIndex.entries.filter { $0.pageID == .ai }
        let allKeywords = Set(aiEntries.flatMap { $0.keywords.map { $0.lowercased() } })
        #expect(allKeywords.contains("mcp"))
        #expect(allKeywords.contains("oauth"))
        #expect(allKeywords.contains("fts5"))
        #expect(allKeywords.contains("byok"))

        for entry in aiEntries {
            #expect(!entry.sectionTitle.contains("BYOK"))
            #expect(!entry.itemTitle.contains("BYOK"))
            #expect(!entry.subtitle.contains("FTS5"))
            #expect(!entry.subtitle.contains("stdio MCP"))
        }
    }

    @Test("PreferenceSearchIndex indexes Global Text Scale on .interface, Diagnostics Export on .developer, and omits stale Service Hub diagnostics")
    func preferenceSearchIndexConsolidation() {
        let textScaleEnglishHits = PreferenceSearchIndex.search("text scale")
        #expect(textScaleEnglishHits.contains { $0.pageID == .interface })

        let textScaleChineseHits = PreferenceSearchIndex.search("文字缩放")
        #expect(textScaleChineseHits.contains { $0.pageID == .interface })

        let diagnosticsExportHits = PreferenceSearchIndex.search("diagnostics")
        #expect(diagnosticsExportHits.contains { $0.pageID == .developer })
        #expect(!diagnosticsExportHits.contains { $0.pageID == .serviceHub })

        let diagnosticsLogHits = PreferenceSearchIndex.search("logs")
        #expect(diagnosticsLogHits.contains { $0.pageID == .developer })

        let diagnosticsChineseHits = PreferenceSearchIndex.search("诊断包")
        #expect(diagnosticsChineseHits.contains { $0.pageID == .developer })
        #expect(!diagnosticsChineseHits.contains { $0.pageID == .serviceHub })

        let serviceHubEntries = PreferenceSearchIndex.entries.filter { $0.pageID == .serviceHub }
        #expect(serviceHubEntries.count == 1)
        let serviceHubKeywords = Set(serviceHubEntries.flatMap { $0.keywords.map { $0.lowercased() } })
        #expect(!serviceHubKeywords.contains("diagnostics"))
        #expect(!serviceHubKeywords.contains("application support"))
        #expect(!serviceHubKeywords.contains("ghost-diff"))
    }
}
