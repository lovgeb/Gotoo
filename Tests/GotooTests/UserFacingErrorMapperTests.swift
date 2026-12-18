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

    @Test("Maps PluginValidationError cases to plain copy with recovery guidance and filters raw system errors")
    func mapsPluginValidationErrors() {
        let decodeErr = PluginValidationError.manifestDecodeFailed(
            "Error Domain=NSCocoaErrorDomain Code=3840 \"The data couldn't be read because it isn't in the correct format.\""
        )
        let mappedDecode = UserFacingErrorMapper.map(decodeErr, action: "安装插件")
        let expectedDecodeReason = GotooL10n.text(
            "errorMapper.plugin.manifestDecodeFailed.message",
            defaultValue: "The plugin manifest (manifest.json) is invalid or unreadable"
        )
        #expect(mappedDecode.message.contains(expectedDecodeReason))
        #expect(!mappedDecode.message.contains("NSCocoaErrorDomain"))
        #expect(!mappedDecode.message.contains("Code=3840"))
        #expect(mappedDecode.recoverySuggestion?.isEmpty == false)
        #expect(mappedDecode.technicalDetail?.contains("NSCocoaErrorDomain") == true)

        let rawIOErr = PluginValidationError.ioError(
            "The operation couldn’t be completed. (NSPOSIXErrorDomain error 13 - Permission denied)"
        )
        let mappedIO = UserFacingErrorMapper.map(rawIOErr)
        #expect(
            mappedIO.message
                == GotooL10n.text(
                    "errorMapper.plugin.ioError.message",
                    defaultValue: "Could not read or write plugin files"
                )
        )
        #expect(!UserFacingErrorCore.looksLikeRawSystemError(mappedIO.inlineSummary))
        #expect(mappedIO.recoverySuggestion?.isEmpty == false)
        #expect(mappedIO.technicalDetail?.contains("NSPOSIXErrorDomain") == true)

        let rawInstallErr = PluginValidationError.installFailed(
            "Error Domain=NSCocoaErrorDomain Code=513 \"You don’t have permission to save the file.\""
        )
        let mappedInstall = UserFacingErrorMapper.map(rawInstallErr)
        #expect(
            mappedInstall.message
                == GotooL10n.text(
                    "errorMapper.plugin.installFailed.message",
                    defaultValue: "Could not install the plugin"
                )
        )
        #expect(!UserFacingErrorCore.looksLikeRawSystemError(mappedInstall.inlineSummary))
        #expect(mappedInstall.recoverySuggestion?.isEmpty == false)
        #expect(mappedInstall.technicalDetail?.contains("NSCocoaErrorDomain") == true)

        let checksumErr = PluginValidationError.checksumMismatch(expected: "aaa", actual: "bbb")
        let mappedChecksum = UserFacingErrorMapper.map(checksumErr)
        #expect(
            mappedChecksum.message
                == GotooL10n.text(
                    "errorMapper.plugin.checksumMismatch.message",
                    defaultValue: "The plugin package failed integrity verification"
                )
        )
        #expect(mappedChecksum.recoverySuggestion?.isEmpty == false)
        #expect(mappedChecksum.technicalDetail == "expected=aaa, actual=bbb")

        let archiveErr = PluginValidationError.unsafeArchive("../evil")
        let mappedArchive = UserFacingErrorMapper.map(archiveErr)
        #expect(
            mappedArchive.message
                == GotooL10n.text(
                    "errorMapper.plugin.unsafeArchive.message",
                    defaultValue: "The plugin archive failed security checks"
                )
        )
        #expect(mappedArchive.recoverySuggestion?.isEmpty == false)
    }

    @Test("Maps PluginBridgeError codes to plain copy and filters raw system error strings")
    func mapsPluginBridgeErrors() {
        let rawIOBridge = PluginBridgeError(
            code: "io_error",
            message: "Error Domain=NSCocoaErrorDomain Code=513 \"Permission denied\""
        )
        let mappedIO = UserFacingErrorMapper.map(rawIOBridge)
        #expect(
            mappedIO.message
                == GotooL10n.text(
                    "errorMapper.pluginBridge.ioError.message",
                    defaultValue: "Could not read or write plugin data"
                )
        )
        #expect(!UserFacingErrorCore.looksLikeRawSystemError(mappedIO.inlineSummary))
        #expect(mappedIO.recoverySuggestion?.isEmpty == false)
        #expect(mappedIO.technicalDetail?.contains("NSCocoaErrorDomain") == true)

        let storageLimit = PluginBridgeError(code: "storage_limit_exceeded", message: "limit exceeded")
        let mappedLimit = UserFacingErrorMapper.map(storageLimit)
        #expect(
            mappedLimit.message
                == GotooL10n.text(
                    "errorMapper.pluginBridge.storageLimit.message",
                    defaultValue: "Plugin local storage has reached its 4 MB limit"
                )
        )
        #expect(mappedLimit.recoverySuggestion?.isEmpty == false)

        let overwriteErr = PluginBridgeError(code: "overwrite_not_authorized", message: "denied")
        let mappedOverwrite = UserFacingErrorMapper.map(overwriteErr)
        #expect(
            mappedOverwrite.message
                == GotooL10n.text(
                    "errorMapper.pluginBridge.overwriteDenied.message",
                    defaultValue: "Saving over this file is not authorized"
                )
        )
        #expect(mappedOverwrite.recoverySuggestion?.isEmpty == false)

        let unknownRaw = PluginBridgeError(
            code: "unexpected_failure",
            message: "The operation couldn't be completed. (NSURLErrorDomain error -1009.)"
        )
        let mappedUnknown = UserFacingErrorMapper.map(unknownRaw)
        #expect(
            mappedUnknown.message
                == GotooL10n.text(
                    "errorMapper.pluginBridge.generic.message",
                    defaultValue: "The plugin action could not be completed"
                )
        )
        #expect(!UserFacingErrorCore.looksLikeRawSystemError(mappedUnknown.inlineSummary))
        #expect(mappedUnknown.technicalDetail?.contains("NSURLErrorDomain") == true)
    }

    @Test("PluginManifest.loadAndValidate maps malformed JSON decode errors without exposing raw system strings")
    func pluginManifestDecodeErrorUsesPlainCopy() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bad-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manifestURL = dir.appendingPathComponent("manifest.json")
        try Data("{ invalid json".utf8).write(to: manifestURL)

        let result = PluginManifest.loadAndValidate(from: dir)
        if case .failure(let err) = result {
            if case .manifestDecodeFailed(let detail) = err {
                #expect(!UserFacingErrorCore.looksLikeRawSystemError(detail))
            } else {
                Issue.record("Expected manifestDecodeFailed, got \(err)")
            }
            let mapped = UserFacingErrorMapper.map(err)
            #expect(!UserFacingErrorCore.looksLikeRawSystemError(mapped.inlineSummary))
            #expect(mapped.recoverySuggestion?.isEmpty == false)
        } else {
            Issue.record("Expected manifest decode failure for malformed JSON")
        }
    }

    @Test("PluginBridgeHandler maps storage I/O failures without exposing raw OS error domains")
    @MainActor
    func pluginBridgeIOErrorUsesPlainCopy() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bridge-io-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Place a regular file where pluginDataDirectory expects a directory so createDirectory fails.
        let blockingFile = tempRoot.appendingPathComponent("not-a-directory", isDirectory: false)
        try Data("occupied".utf8).write(to: blockingFile)

        let manifest = PluginManifest(
            id: "com.gotoo.test.io",
            name: "IO Test Plugin",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [.storageLocal]
        )
        let loaded = LoadedPlugin(
            manifest: manifest,
            rootURL: tempRoot,
            source: .localDev,
            isEnabled: true
        )
        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: nil,
            pluginDataDirectory: blockingFile
        )

        let res = await bridge.handleRequest(method: "storage.set", params: ["key": "draft", "value": "1"])
        if case .failure(let err) = res {
            #expect(err.code == "io_error")
            #expect(!err.message.isEmpty)
            #expect(!UserFacingErrorCore.looksLikeRawSystemError(err.message))
            #expect(!err.message.contains("NSCocoaErrorDomain"))
            #expect(!err.message.contains("NSPOSIXErrorDomain"))
        } else {
            Issue.record("Expected io_error when pluginDataDirectory is blocked by a regular file")
        }
    }
}
