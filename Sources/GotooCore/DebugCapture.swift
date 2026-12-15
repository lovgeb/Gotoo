import AppKit
import CoreGraphics
import Foundation
import GotooAI
import ImageIO
import UniformTypeIdentifiers

/// 无头截图与自动化界面回归验证（设置环境变量 GOTOO_SNAPSHOT=/tmp/gotoo-verify 时运行）。
/// 采用链式 asyncAfter 调度保证主 GCD 队列在每个步骤间充分释放，让后台目录统计、哈希计算与缩略图回调全部就绪后截图。
@MainActor
public enum DebugCapture {

    @MainActor
    private final class Context {
        var report: [String] = ["=== Gotoo v1.1 运行时回归报告 ==="]
        let fm = FileManager.default
        let home = FileManager.default.homeDirectoryForCurrentUser
        let state = AppState.shared
        let originalSettings: UserSettings
        let targetRoot: URL
        let samplePNG: URL?
        var transientWindow: NSWindowController?
        var tempDBURL: URL?
        var tempInboxDBURL: URL?
        var tempExtrasDir: URL?

        init() {
            self.originalSettings = state.settings
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            self.targetRoot = fm.fileExists(atPath: cwd.appendingPathComponent("Package.swift").path) ? cwd : home
            self.samplePNG = DebugCapture.createSamplePNG()
        }
    }

    public static func runVerificationAndCapture(controller: MainWindowController, prefix: String) {
        controller.previewPanel.disableLiveQuickLookView = true
        let ctx = Context()

        let steps: [(delay: TimeInterval, action: @MainActor @Sendable () -> Void)] = [
            // 1. Classic Light + List View + 选中 Package.swift 展示代码内联预览与权限
            (
                0.60,
                {
                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.setSidebarExpanded(true)
                    controller.navigate(to: ctx.targetRoot)
                    if let textTarget = ctx.state.activePane?.entries.first(where: { $0.name == "Package.swift" || $0.name == "README.md" })
                        ?? ctx.state.activePane?.entries.first(where: { !$0.isDirectory })
                        ?? ctx.state.activePane?.entries.first
                    {
                        controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.selectURLs([textTarget.url])
                        controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.focusContentView()
                        controller.previewPanel.setEntries([textTarget])
                    }
                }
            ),
            (
                0.28,
                {
                    captureWindow(controller.window, to: "\(prefix)-01-classic-light-list.png")
                    ctx.report.append("01-classic-light-list: tabs=\(ctx.state.tabs.count) entries=\(ctx.state.activePane?.entries.count ?? 0)")

                    // 2. Classic Dark + Vertical Dual Pane + Stash Shelf
                    ctx.state.applyTheme(preset: .classic, appearance: .dark)
                    controller.setPaneLayout(.vertical)
                    if let panes = ctx.state.activeTab?.panes, panes.count >= 2 {
                        let docs = ctx.home.appendingPathComponent("Documents")
                        if ctx.fm.fileExists(atPath: docs.path) {
                            controller.navigatePane(panes[1].id, to: docs)
                        }
                    }
                    if let sample = ctx.state.activePane?.entries.prefix(2) {
                        ctx.state.addToStash(Array(sample))
                    }
                }
            ),
            (
                0.28,
                {
                    captureWindow(controller.window, to: "\(prefix)-02-classic-dark-dual.png")
                    ctx.report.append("02-classic-dark-dual: layout=\(ctx.state.activeTab?.layout.rawValue ?? "-") stash=\(ctx.state.stashEntries.count)")

                    // 3. Ivory Light + Quartered 4-Pane 布局
                    ctx.state.clearStash()
                    controller.toggleStashShelf()
                    ctx.state.applyTheme(preset: .ivory, appearance: .light)
                    controller.setPaneLayout(.quartered)
                    if let panes = ctx.state.activeTab?.panes, panes.count >= 4 {
                        let candidates = [
                            ctx.targetRoot,
                            ctx.home.appendingPathComponent("Documents"),
                            ctx.home.appendingPathComponent("Downloads"),
                            ctx.home.appendingPathComponent("Desktop"),
                        ]
                        for (i, dir) in candidates.enumerated() where ctx.fm.fileExists(atPath: dir.path) {
                            controller.navigatePane(panes[i].id, to: dir)
                        }
                    }
                }
            ),
            (
                0.30,
                {
                    captureWindow(controller.window, to: "\(prefix)-03-ivory-quartered.png")
                    ctx.report.append("03-ivory-quartered: panes=\(ctx.state.activeTab?.layout.paneCount ?? 0)")

                    // 4. Nordic Dark + Icons View
                    controller.setPaneLayout(.single)
                    controller.navigate(to: ctx.targetRoot)
                    ctx.state.applyTheme(preset: .nordic, appearance: .dark)
                    controller.setViewMode(.icons)
                    if let first = ctx.state.activePane?.entries.first {
                        controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.selectURLs([first.url])
                    }
                }
            ),
            (
                0.45,
                {
                    captureWindow(controller.window, to: "\(prefix)-04-nordic-icons.png")
                    ctx.report.append("04-nordic-icons: mode=\(ctx.state.activePane?.viewMode.rawValue ?? "-")")

                    // 5. Neutral Dark + Gallery View
                    ctx.state.applyTheme(preset: .neutral, appearance: .dark)
                    controller.setViewMode(.gallery)
                }
            ),
            (
                0.35,
                {
                    captureWindow(controller.window, to: "\(prefix)-05-neutral-gallery.png")
                    ctx.report.append("05-neutral-gallery: mode=\(ctx.state.activePane?.viewMode.rawValue ?? "-")")

                    // 6. Abyssal Dark + Miller Columns View（第 0 列选中高亮 + 第 1 列子目录 + 目录大小完成）
                    ctx.state.applyTheme(preset: .abyssal, appearance: .dark)
                    controller.setViewMode(.columns)
                    if let firstDir = ctx.state.activePane?.entries.first(where: \.isDirectory) {
                        controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.selectURLs([firstDir.url])
                    }
                }
            ),
            (
                0.45,
                {
                    captureWindow(controller.window, to: "\(prefix)-06-abyssal-columns.png")
                    ctx.report.append("06-abyssal-columns: mode=\(ctx.state.activePane?.viewMode.rawValue ?? "-")")

                    // 7. Command Palette 浮层截图
                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.setViewMode(.list)
                    controller.openPalette()
                    controller.palette.applyFilter(query: "窗格")
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.palette, to: "\(prefix)-07-palette.png")
                    let filteredCnt = controller.palette.filteredCount
                    controller.palette.dismiss()
                    ctx.report.append("07-palette: filteredCount=\(filteredCnt)")

                    // 8. Preferences 窗口（通用页签）
                    controller.showPreferences(page: .general)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentPreferencesWindow?.window, to: "\(prefix)-08-preferences.png")
                    controller.currentPreferencesWindow?.close()
                    ctx.report.append("08-preferences: ok")

                    // 9. Batch Rename 窗口（含范围截取控件）
                    let entries = ctx.state.activePane?.entries ?? []
                    if !entries.isEmpty {
                        controller.showBatchRename(entries: Array(entries.prefix(6)))
                    }
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentBatchRenameWindow?.window, to: "\(prefix)-09-batch-rename.png")
                    controller.currentBatchRenameWindow?.close()
                    ctx.report.append("09-batch-rename: ok")

                    // 10. File Info 窗口
                    let entries = ctx.state.activePane?.entries ?? []
                    if let infoTarget = entries.first(where: { !$0.isDirectory }) ?? entries.first {
                        controller.showInfoDialog(for: infoTarget)
                    }
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentFileInfoWindow?.window, to: "\(prefix)-10-file-info.png")
                    controller.currentFileInfoWindow?.close()
                    ctx.report.append("10-file-info: ok")

                    // 11. Hash Inspector 窗口（打开后释放主队列等待 6 项哈希完成）
                    let entries = ctx.state.activePane?.entries ?? []
                    if let hashTarget = entries.first(where: { !$0.isDirectory }) {
                        controller.showHashWindow(for: hashTarget)
                    }
                }
            ),
            (
                0.35,
                {
                    let entries = ctx.state.activePane?.entries ?? []
                    if let hashTarget = entries.first(where: { !$0.isDirectory }),
                        case .success(let hashes) = FileService.computeHashes(for: hashTarget.url)
                    {
                        controller.currentHashWindow?.setCompareText(hashes.sha256)
                    }
                }
            ),
            (
                0.15,
                {
                    captureWindow(controller.currentHashWindow?.window, to: "\(prefix)-11-hash-inspector.png")
                    controller.currentHashWindow?.close()
                    ctx.report.append("11-hash-inspector: ok")

                    // 12. Image Convert 窗口
                    if let pngURL = ctx.samplePNG {
                        let imgEntry = FileService.makeEntry(for: pngURL)
                        controller.showConvertImages(entries: [imgEntry])
                    }
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentConvertImageWindow?.window, to: "\(prefix)-12-image-convert.png")
                    controller.currentConvertImageWindow?.close()
                    ctx.report.append("12-image-convert: ok")

                    // 13. 第五视图 (⌘5) Spatial Smart Clusters
                    ctx.state.applyTheme(preset: .nordic, appearance: .dark)
                    controller.setViewMode(.spatial)
                    controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.spatialView.setSubmode(.smartClusters)
                }
            ),
            (
                0.30,
                {
                    captureWindow(controller.window, to: "\(prefix)-13-spatial-clusters.png")
                    ctx.report.append("13-spatial-clusters: mode=\(ctx.state.activePane?.viewMode.rawValue ?? "-")")

                    // 14. 第五视图 (⌘5) Spatial Relation Map
                    ctx.state.applyTheme(preset: .abyssal, appearance: .dark)
                    controller.workspaceGrid.activePaneView(for: ctx.state.activeTab)?.browserView.spatialView.setSubmode(.relationMap)
                }
            ),
            (
                0.30,
                {
                    captureWindow(controller.window, to: "\(prefix)-14-spatial-relation-map.png")
                    ctx.report.append("14-spatial-relation-map: ok")

                    // 15. Ghost-Diff Staging Canvas 浮层预览（样本静态规划，零落盘风险）
                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.setViewMode(.list)
                    let docA = ctx.targetRoot.appendingPathComponent("Package.swift")
                    let docB = ctx.targetRoot.appendingPathComponent("README.md")
                    let docC = ctx.targetRoot.appendingPathComponent("TODO.md")
                    let demoDir = ctx.targetRoot.appendingPathComponent("Docs", isDirectory: true)
                    let demoPlan = AIActionPlan(
                        origin: .mcpAgent(clientName: "Claude Agent"),
                        title: "按项目模块重构并归档文档",
                        summary: "由 MCP Agent 提案，演示冲突检测、置信度评估与逐条可控审批",
                        providerName: "Claude + Gotoo PrivacyGuard",
                        isCloudSuggestion: false,
                        operations: [
                            AIFileOperation(kind: .createDirectory, destinationURL: demoDir, rationale: "新建文档归档目录", confidence: 0.98, isApproved: true),
                            AIFileOperation(
                                kind: .move, sourceURL: docB, destinationURL: demoDir.appendingPathComponent("README.md"),
                                rationale: "归入文档目录（已有 Docs/README 标记冲突演示）", confidence: 0.87, hasConflict: true, isApproved: false),
                            AIFileOperation(
                                kind: .rename, sourceURL: docA, destinationURL: ctx.targetRoot.appendingPathComponent("Package.manifest.swift"),
                                rationale: "语义规范重命名清单文件", confidence: 0.93, isApproved: true),
                            AIFileOperation(
                                kind: .updateFinderTags, sourceURL: docC, commentOrTags: ["重要"], rationale: "标记核心待办清单标签", confidence: 0.91, isApproved: true),
                        ]
                    )
                    let diffCtrl = GhostDiffWindowController(plan: demoPlan)
                    diffCtrl.showWindow(nil)
                    diffCtrl.window?.makeKeyAndOrderFront(nil)
                    ctx.transientWindow = diffCtrl
                }
            ),
            (
                0.28,
                {
                    captureWindow(ctx.transientWindow?.window, to: "\(prefix)-15-ghost-diff.png")
                    ctx.transientWindow?.close()
                    ctx.transientWindow = nil
                    ctx.report.append("15-ghost-diff: ok")

                    // 16. 事务操作时间轴窗口（真实临时文件演示：已提交 + 已回滚）
                    let tmpJournalDBURL = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-snap-tx-\(UUID().uuidString).sqlite")
                    if let db = try? SQLiteDatabase(url: tmpJournalDBURL) {
                        ctx.tempDBURL = tmpJournalDBURL
                        let j = TransactionJournal(database: db)
                        let scratchSrc = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-rb-src-\(UUID().uuidString).png")
                        let scratchDst = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-rb-dst-\(UUID().uuidString).png")
                        try? Data("demo".utf8).write(to: scratchDst)
                        let txOld = try? j.recordTransaction(
                            origin: PlanOrigin.dedupeStudio.displayTitle,
                            title: "整理重复截图（演示回滚态）",
                            ops: [
                                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: scratchSrc.path, dstPath: scratchDst.path)
                            ]
                        )
                        if let txOld { _ = j.rollback(transactionID: txOld.id) }
                        try? FileManager.default.removeItem(at: scratchSrc)
                        try? FileManager.default.removeItem(at: scratchDst)
                        _ = try? j.recordTransaction(
                            origin: PlanOrigin.intentOmnibar.displayTitle,
                            title: "整理 12 份财务发票并按年份归档",
                            ops: [
                                TransactionOpRecord(txID: UUID(), seq: 0, kind: .createDirectory, srcPath: nil, dstPath: "/tmp/Finance/2026"),
                                TransactionOpRecord(
                                    txID: UUID(), seq: 1, kind: .move, srcPath: "/tmp/inv_01.pdf", dstPath: "/tmp/Finance/2026/2026-08_Acme_发票.pdf"),
                                TransactionOpRecord(
                                    txID: UUID(), seq: 2, kind: .moveToTrash, srcPath: "/tmp/shot_dup.png", dstPath: nil,
                                    trashedPath: "/tmp/.Trash/shot_dup.png"),
                            ]
                        )
                        let tlCtrl = TransactionTimelineWindowController(journal: j, embedded: true)
                        controller.showTransactionTimeline()
                        controller.bottomAIPanel.mountContentView(tlCtrl.rootView, for: .timeline)
                        controller.bottomAIPanel.mountHeaderAccessory(tlCtrl.embeddedHeaderAccessoryView, for: .timeline)
                        controller.bottomAIPanel.setMode(.timeline, notify: false)
                        controller.window?.contentView?.layoutSubtreeIfNeeded()
                        ctx.transientWindow = tlCtrl
                    }
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.window, to: "\(prefix)-16-transaction-timeline.png")
                    controller.hideBottomAIPanel()
                    ctx.transientWindow = nil
                    ctx.report.append("16-transaction-timeline: ok")

                    // 17. 双层视觉与字节去重工作室
                    let demoGroups = [
                        DuplicateGroup(
                            kind: .visualSimilar,
                            title: "连拍 UI 截图 (3 张)",
                            items: [
                                DuplicateGroup.Item(
                                    url: URL(fileURLWithPath: "/tmp/Hero_v3_Retina.png"), sizeBytes: 1_840_000, pixelWidth: 2880, pixelHeight: 1800,
                                    similarity: 1.0, isRecommendedKeeper: true, selectedForTrash: false),
                                DuplicateGroup.Item(
                                    url: URL(fileURLWithPath: "/tmp/Hero_v3_copy.png"), sizeBytes: 920_000, pixelWidth: 1440, pixelHeight: 900,
                                    similarity: 0.94, isRecommendedKeeper: false, selectedForTrash: true),
                                DuplicateGroup.Item(
                                    url: URL(fileURLWithPath: "/tmp/Hero_v2_blur.png"), sizeBytes: 780_000, pixelWidth: 1440, pixelHeight: 900,
                                    similarity: 0.89, isRecommendedKeeper: false, selectedForTrash: true),
                            ]
                        )
                    ]
                    controller.showDedupeStudio(directory: ctx.targetRoot, precomputedGroups: demoGroups)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.window, to: "\(prefix)-17-dedupe-studio.png")
                    controller.hideBottomAIPanel()
                    ctx.report.append("17-dedupe-studio: ok")

                    // 18. 自然语言智能收件箱与监控规则窗
                    let inboxDBURL = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-snap-inbox-\(UUID().uuidString).sqlite")
                    if let idb = try? SQLiteDatabase(url: inboxDBURL) {
                        ctx.tempInboxDBURL = inboxDBURL
                        let eng = AutoInboxEngine(database: idb)
                        let rule1 = WatchRuleCompiler.compile(prompt: "监控 ~/Downloads 中的 PDF 发票并重命名归档到 ~/Documents/Finance/{YYYY}")
                        _ = try? eng.saveRule(rule1)
                        var rule2 = WatchRuleCompiler.compile(prompt: "监控 ~/Downloads 中的屏幕截图并归档到 ~/Pictures/Screenshots")
                        rule2.isEnabled = false
                        _ = try? eng.saveRule(rule2)
                        let inboxCtrl = AutoInboxRulesWindowController(engine: eng, embedded: true)
                        inboxCtrl.switchTab(1)
                        controller.showAutoInbox(tabIndex: 1)
                        controller.bottomAIPanel.mountContentView(inboxCtrl.rootView, for: .inbox)
                        controller.bottomAIPanel.mountHeaderAccessory(inboxCtrl.embeddedHeaderAccessoryView, for: .inbox)
                        controller.bottomAIPanel.setMode(.inbox, notify: false)
                        controller.window?.contentView?.layoutSubtreeIfNeeded()
                        ctx.transientWindow = inboxCtrl
                    }
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.window, to: "\(prefix)-18-auto-inbox.png")
                    controller.hideBottomAIPanel()
                    ctx.transientWindow = nil
                    ctx.report.append("18-auto-inbox: ok")

                    // 19. 偏好设置 — AI 与智能页签
                    controller.showPreferences(page: .ai)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentPreferencesWindow?.window, to: "\(prefix)-19-ai-preferences.png")
                    ctx.report.append("19-ai-preferences: ok")

                    // 20. 偏好设置 — 快捷键自定义编辑器 + 暗色外观与位置页签专项截图
                    controller.currentPreferencesWindow?.showPage(.shortcuts)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentPreferencesWindow?.window, to: "\(prefix)-20-shortcuts-editor.png")
                    ctx.report.append("20-shortcuts-editor: ok")

                    ctx.state.applyTheme(preset: .nordic, appearance: .dark)
                    controller.currentPreferencesWindow?.applyTheme()
                    controller.currentPreferencesWindow?.showPage(.serviceHub)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentPreferencesWindow?.window, to: "\(prefix)-24-preferences-service-hub-dark.png")
                    ctx.report.append("24-preferences-service-hub-dark: ok")

                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.currentPreferencesWindow?.applyTheme()
                    controller.currentPreferencesWindow?.showPage(.locations)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentPreferencesWindow?.window, to: "\(prefix)-25-preferences-locations.png")
                    controller.currentPreferencesWindow?.close()
                    ctx.report.append("25-preferences-locations: ok")

                    // 21. 连接远程服务器 — SFTP ~/.ssh/ 私钥选择器（v1.1）
                    let connCtrl = ConnectServerWindowController()
                    connCtrl.selectProtocol(.sftp)
                    connCtrl.showWindow(nil)
                    connCtrl.window?.makeKeyAndOrderFront(nil)
                    ctx.transientWindow = connCtrl
                }
            ),
            (
                0.25,
                {
                    captureWindow(ctx.transientWindow?.window, to: "\(prefix)-21-connect-sftp-key.png")
                    ctx.transientWindow?.close()
                    ctx.transientWindow = nil
                    ctx.report.append("21-connect-sftp-key: ok")

                    // 22. 连接云盘窗口（Google Drive 主推 + 123云盘 次选，零网络调用）
                    controller.openConnectCloudDrive()
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentCloudDriveWindow?.window, to: "\(prefix)-22-connect-cloud-drive.png")
                    controller.currentCloudDriveWindow?.close()
                    ctx.report.append("22-connect-cloud-drive: ok")

                    // 23. 拆分侧栏（云端存储 / 磁盘卷 / 远程服务器）与位置颜色/用量条（纯离线状态）
                    let demoAccID = UUID()
                    let demoAcc = CloudDriveAccount(
                        id: demoAccID,
                        provider: .googleDrive,
                        displayName: "Work Google Drive",
                        accountIdentifier: "demo@example.com",
                        lastQuota: CloudQuotaInfo(usedBytes: 6_400_000_000, totalBytes: 15_000_000_000, accountEmailOrName: "demo@example.com")
                    )
                    ctx.state.updateSettings { s in
                        s.showCloudLocations = true
                        s.showVolumesSection = true
                        s.showRemoteLocations = true
                        s.volumeSpaceDisplay = .usageBar
                        s.locationIndicationMode = .softGlow
                        s.cloudAccounts.append(demoAcc)
                        s.locationColors["cloud:\(demoAccID.uuidString)"] = "#3B82F6"
                    }
                    ctx.state.cloudQuotas[demoAccID] = demoAcc.lastQuota
                    ctx.state.rebuildSidebarNodes()
                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.setSidebarExpanded(true)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.window, to: "\(prefix)-23-sidebar-drives-cloud.png")
                    let hasCloudSec = ctx.state.sidebarNodes.contains(where: { $0.id == "sec-cloud" })
                    let hasVolSec = ctx.state.sidebarNodes.contains(where: { $0.id == "sec-vol" })
                    let hasSrvSec = ctx.state.sidebarNodes.contains(where: { $0.id == "sec-srv" })
                    ctx.report.append("23-sidebar-drives-cloud: cloud=\(hasCloudSec) vol=\(hasVolSec) srv=\(hasSrvSec)")

                    // 26. 文件夹同步工作室（单向/双向对比）
                    let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-snap-extras-\(UUID().uuidString)", isDirectory: true)
                    ctx.tempExtrasDir = tmpRoot
                    let syncLeft = tmpRoot.appendingPathComponent("LeftFolder", isDirectory: true)
                    let syncRight = tmpRoot.appendingPathComponent("RightFolder", isDirectory: true)
                    try? ctx.fm.createDirectory(at: syncLeft, withIntermediateDirectories: true)
                    try? ctx.fm.createDirectory(at: syncRight, withIntermediateDirectories: true)
                    try? Data("report v2".utf8).write(to: syncLeft.appendingPathComponent("Design_Spec.md"))
                    try? Data("old".utf8).write(to: syncLeft.appendingPathComponent("Shared.txt"))
                    try? Data("updated-longer-right".utf8).write(to: syncRight.appendingPathComponent("Shared.txt"))
                    try? Data("only right".utf8).write(to: syncRight.appendingPathComponent("Backup.log"))
                    controller.showFolderSync(left: syncLeft, right: syncRight)
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentFolderSyncWindow?.window, to: "\(prefix)-26-folder-sync.png")
                    controller.currentFolderSyncWindow?.close()
                    ctx.report.append("26-folder-sync: ok")

                    // 27. 增强归档浏览器（免解压浏览 ZIP + 内联文本预览）
                    let base = ctx.tempExtrasDir ?? FileManager.default.temporaryDirectory
                    let srcDir = base.appendingPathComponent("ArchiveSrc", isDirectory: true)
                    let subDir = srcDir.appendingPathComponent("docs", isDirectory: true)
                    try? ctx.fm.createDirectory(at: subDir, withIntermediateDirectories: true)
                    try? Data("# Gotoo 归档免解压浏览\n\n支持 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ 层级树与文本图片实时预览。\n".utf8)
                        .write(to: srcDir.appendingPathComponent("README.md"))
                    try? Data("{\n  \"engine\": \"Gotoo Archive Inspector\",\n  \"zeroCopyPreview\": true\n}\n".utf8)
                        .write(to: subDir.appendingPathComponent("manifest.json"))
                    let zipURL = base.appendingPathComponent("release-bundle.zip")
                    let entries = [
                        FileService.makeEntry(for: srcDir.appendingPathComponent("README.md")),
                        FileService.makeEntry(for: subDir),
                    ]
                    _ = FileService.compress(entries, to: zipURL, format: .zip)
                    controller.showArchiveInspector(for: zipURL)
                    _ = controller.currentArchiveInspectorWindow?.selectEntry(named: "README.md")
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.currentArchiveInspectorWindow?.window, to: "\(prefix)-27-archive-inspector.png")
                    controller.currentArchiveInspectorWindow?.close()
                    ctx.report.append("27-archive-inspector: ok")

                    // 28. 文件动态着色列表视图 (经典晴蓝浅色)
                    ctx.state.updateSettings { s in
                        s.fileColoringEnabled = true
                    }
                    ctx.state.applyTheme(preset: .classic, appearance: .light)
                    controller.navigate(to: ctx.targetRoot)
                    controller.setViewMode(.list)
                    controller.reloadAllVisiblePanes()
                }
            ),
            (
                0.25,
                {
                    captureWindow(controller.window, to: "\(prefix)-28-file-coloring-list.png")
                    ctx.report.append("28-file-coloring-list: coloring=\(ctx.state.settings.fileColoringEnabled)")

                    // 标签页生命周期验证 + 清理临时资源 + 恢复原用户设置
                    let beforeTabs = ctx.state.tabs.count
                    controller.newTab()
                    let afterAdd = ctx.state.tabs.count
                    controller.closeCurrentTab()
                    let afterClose = ctx.state.tabs.count
                    ctx.report.append("tabs-lifecycle: \(beforeTabs) -> \(afterAdd) -> \(afterClose)")

                    if let samplePNG = ctx.samplePNG { try? ctx.fm.removeItem(at: samplePNG) }
                    if let u = ctx.tempDBURL { try? ctx.fm.removeItem(at: u) }
                    if let u = ctx.tempInboxDBURL { try? ctx.fm.removeItem(at: u) }
                    if let u = ctx.tempExtrasDir { try? ctx.fm.removeItem(at: u) }
                    ctx.state.replaceSettings(ctx.originalSettings)
                    SettingsStore.save(ctx.originalSettings)
                    try? ctx.report.joined(separator: "\n").write(toFile: "\(prefix)-report.txt", atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                }
            ),
        ]

        scheduleSteps(steps, index: 0)
    }

    private static func scheduleSteps(
        _ steps: [(delay: TimeInterval, action: @MainActor @Sendable () -> Void)],
        index: Int
    ) {
        guard index < steps.count else { return }
        let step = steps[index]
        DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) {
            MainActor.assumeIsolated {
                step.action()
                scheduleSteps(steps, index: index + 1)
            }
        }
    }

    private static func createSamplePNG() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sample-\(UUID().uuidString).png")
        let width = 120
        let height = 80
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        ctx.setFillColor(red: 0.18, green: 0.48, blue: 0.96, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            return nil
        }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? url : nil
    }

    private static func captureWindow(_ window: NSWindow?, to path: String) {
        guard let window, let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        window.display()
        view.displayIfNeeded()
        CATransaction.flush()

        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                return
            }
        }

        if let layer = view.layer {
            let scale = max(1.0, window.backingScaleFactor)
            let w = Int(view.bounds.width * scale)
            let h = Int(view.bounds.height * scale)
            guard w > 0, h > 0,
                let ctx = CGContext(
                    data: nil,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return }
            ctx.scaleBy(x: scale, y: scale)
            layer.render(in: ctx)
            if let img = ctx.makeImage() {
                let rep = NSBitmapImageRep(cgImage: img)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: path))
                }
            }
        }
    }
}
