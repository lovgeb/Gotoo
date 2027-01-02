import AppKit
import Foundation
import GotooAI
import Testing
import WebKit
@testable import GotooCore

@Suite("Plugin Runtime System Tests", .serialized)
struct PluginSystemTests {

    private final class RecordedNotificationDelivery: NotificationDelivering, @unchecked Sendable {
        private let lock = NSLock()
        private var _delivered: [NotificationPayload] = []

        var delivered: [NotificationPayload] {
            lock.withLock { _delivered }
        }

        func requestAuthorizationIfNeeded() async {}

        func deliver(_ payload: NotificationPayload) async {
            lock.withLock { _delivered.append(payload) }
        }
    }

    @MainActor
    private final class MockPluginHostContext: PluginHostContext {
        var activeDir: URL?
        var selectedEntries: [FileEntry] = []
        var chosenFolderToReturn: URL?
        var chooseFolderAsyncDelay: Duration = .zero
        var lastChooseFolderDefault: URL?
        var lastChooseFolderTitle: String?
        var revealedURLs: [URL] = []
        var statusMessages: [(message: String, severity: StatusSeverity)] = []
        var clipboardTexts: [String] = []
        var notificationService: NotificationService?

        func activeLocalDirectory() -> URL? { activeDir }

        func activeSelectedEntries() -> [FileEntry] { selectedEntries }

        func chooseFolder(defaultDirectory: URL?, title: String?) async -> URL? {
            lastChooseFolderDefault = defaultDirectory
            lastChooseFolderTitle = title
            if chooseFolderAsyncDelay > .zero {
                try? await Task.sleep(for: chooseFolderAsyncDelay)
            }
            return chosenFolderToReturn
        }

        func revealFileInMiddlePane(at fileURL: URL) {
            revealedURLs.append(fileURL)
        }

        func showStatus(message: String, severity: StatusSeverity) {
            statusMessages.append((message, severity))
        }

        func writeClipboardText(_ text: String) {
            clipboardTexts.append(text)
        }

        func notifyPluginReminder(
            pluginID: String,
            pluginName: String,
            title: String,
            body: String,
            revealURL: URL?,
            urgent: Bool
        ) -> PluginReminderDeliveryResult {
            guard let notificationService else {
                return PluginReminderDeliveryResult(delivered: false, reason: "no_service")
            }
            return notificationService.notifyPluginReminder(
                pluginID: pluginID,
                pluginName: pluginName,
                title: title,
                body: body,
                revealURL: revealURL,
                urgent: urgent
            )
        }

        func pluginReminderPolicy() -> PluginReminderPolicySnapshot {
            notificationService?.pluginReminderPolicy()
                ?? PluginReminderPolicySnapshot(allowPluginReminders: true, style: .bubbleAndSystem, inQuietHours: false)
        }
    }

    private final class SettingsBox: @unchecked Sendable {
        var value: PluginSystemSettings
        init(_ value: PluginSystemSettings) {
            self.value = value
        }
    }

    private final class NotificationSettingsBox: @unchecked Sendable {
        var value: NotificationSettings
        init(_ value: NotificationSettings) {
            self.value = value
        }
    }

    private static func makeTempWorkspace(prefix: String = "gotoo-plugin-test") throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func writePluginFixture(
        at directory: URL,
        id: String = "com.gotoo.sample",
        name: String = "Sample Plugin",
        version: String = "1.0.0",
        slots: [String] = ["slot.rightPanel.tab"],
        permissions: [String] = ["theme.read", "storage.local"],
        entry: String = "ui/index.html",
        tabTitle: String? = "Sample",
        symbolName: String? = "plus.forwardslash.minus",
        preferredMinWidth: Double? = 220,
        schemaVersion: Int = 1,
        createEntryFile: Bool = true,
        fileAssociations: [[String: Any]]? = nil
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if createEntryFile {
            let entryURL = directory.appendingPathComponent(entry)
            try fm.createDirectory(at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("<!doctype html><html><body>ok</body></html>".utf8).write(to: entryURL)
        }
        var widgetDict: [String: Any] = ["entry": entry]
        if let tabTitle { widgetDict["tabTitle"] = tabTitle }
        if let symbolName { widgetDict["symbolName"] = symbolName }
        if let preferredMinWidth { widgetDict["preferredMinWidth"] = preferredMinWidth }

        var manifestDict: [String: Any] = [
            "schemaVersion": schemaVersion,
            "id": id,
            "name": name,
            "version": version,
            "kind": ["widget"],
            "slots": slots,
            "widget": widgetDict,
            "permissions": permissions,
            "settingsSchema": [],
        ]
        if let symbolName {
            manifestDict["symbolName"] = symbolName
        }
        if let fileAssociations {
            manifestDict["fileAssociations"] = fileAssociations
        }

        let data = try JSONSerialization.data(withJSONObject: manifestDict, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("manifest.json"))
    }

    private static func createZipFromDirectory(_ sourceDir: URL, to zipURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import os, sys, zipfile
            src, dst = sys.argv[1], sys.argv[2]
            with zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED) as zf:
                for root, _, files in os.walk(src):
                    for f in files:
                        full = os.path.join(root, f)
                        rel = os.path.relpath(full, src)
                        zf.write(full, rel)
            """,
            sourceDir.path,
            zipURL.path,
        ]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private static func createMaliciousZipSlipArchive(to zipURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import sys, zipfile
            with zipfile.ZipFile(sys.argv[1], 'w') as zf:
                zf.writestr('../escaped.txt', 'pwned')
                zf.writestr('manifest.json', '{}')
            """,
            zipURL.path,
        ]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private static func createTarArchive(from sourceDir: URL, to archiveURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import os, sys, tarfile
            src, dst = sys.argv[1], sys.argv[2]
            with tarfile.open(dst, 'w') as tf:
                for root, _, files in os.walk(src):
                    for f in files:
                        full = os.path.join(root, f)
                        rel = os.path.relpath(full, src)
                        tf.add(full, arcname=rel)
            """,
            sourceDir.path,
            archiveURL.path,
        ]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }

    private static func utcDate(hour: Int, minute: Int = 0) -> Date {
        let cal = utcCalendar()
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 16
        comps.hour = hour
        comps.minute = minute
        return cal.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - 1. SettingsStore 向后兼容与插件开关

    @Test("PluginSystemSettings decodes legacy payloads and tracks per-plugin enablement")
    func pluginSystemSettingsBackwardCompatibility() throws {
        let legacyJSON = """
            {
              "enabled": true,
              "allowCommunityPlugins": false,
              "developerModeEnabled": true,
              "localDevPluginPaths": ["/tmp/dev-a", "/tmp/dev-a"]
            }
            """
        let decoded = try JSONDecoder().decode(PluginSystemSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.enabled)
        #expect(!decoded.allowCommunityPlugins)
        #expect(decoded.developerModeEnabled)
        #expect(decoded.disabledPluginIDs.isEmpty)
        #expect(decoded.activeRightPanelPluginID == nil)
        #expect(decoded.approvedPermissionsByPluginID.isEmpty)
        #expect(decoded.localDevPluginPaths == ["/tmp/dev-a"])
        #expect(decoded.isPluginEnabled("com.gotoo.calculator"))

        var mutable = decoded
        mutable.setPluginEnabled("com.gotoo.calculator", isEnabled: false)
        mutable.setPluginEnabled("com.gotoo.calculator", isEnabled: false)
        #expect(mutable.disabledPluginIDs == ["com.gotoo.calculator"])
        #expect(!mutable.isPluginEnabled("com.gotoo.calculator"))

        mutable.setPluginEnabled("com.gotoo.calculator", isEnabled: true)
        #expect(mutable.disabledPluginIDs.isEmpty)
        #expect(mutable.isPluginEnabled("com.gotoo.calculator"))

        mutable.enabled = false
        #expect(!mutable.isPluginEnabled("com.gotoo.calculator"))

        #expect(SettingsStore.defaultPluginDataDirectory.lastPathComponent == "PluginData")
    }

    // MARK: - 2. PluginManifest 校验与路径穿越 / 符号链接逃逸拦截

    @Test("PluginManifest validates calculator schema and rejects malformed IDs, traversal, and symlink escapes")
    func manifestValidationAndContainment() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-manifest-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 合法内置计算器规格清单
        let calcDir = workspace.appendingPathComponent("soulver-calculator", isDirectory: true)
        try Self.writePluginFixture(
            at: calcDir,
            id: "com.gotoo.calculator",
            name: "灵算计算器",
            version: "1.0.0",
            slots: ["slot.rightPanel.tab", "slot.commandPalette.actions"],
            permissions: [
                "theme.read", "workspace.read.metadata", "workspace.chooseFolder", "workspace.saveFile", "storage.local", "clipboard.write", "ui.status",
            ],
            entry: "ui/index.html",
            tabTitle: "计算器",
            symbolName: "plus.forwardslash.minus",
            preferredMinWidth: 220
        )

        let validResult = PluginManifest.loadAndValidate(from: calcDir)
        guard case .success(let manifest) = validResult else {
            Issue.record("Expected valid calculator manifest, got \(validResult)")
            return
        }
        #expect(manifest.id == "com.gotoo.calculator")
        #expect(manifest.resolvedTabTitle == "计算器")
        #expect(manifest.resolvedSymbolName == "plus.forwardslash.minus")
        #expect(manifest.widget?.preferredMinWidth == 220)
        #expect(manifest.hasRightPanelTab)
        #expect(manifest.hasPermission(.workspaceSaveFile))

        // 非法 schemaVersion
        let badSchemaDir = workspace.appendingPathComponent("bad-schema", isDirectory: true)
        try Self.writePluginFixture(at: badSchemaDir, id: "com.gotoo.badschema", schemaVersion: 2)
        if case .failure(.unsupportedSchemaVersion(2)) = PluginManifest.loadAndValidate(from: badSchemaDir) {
            // expected
        } else {
            Issue.record("Expected unsupportedSchemaVersion(2)")
        }

        // 非法 reverse-DNS ID
        let badIDDir = workspace.appendingPathComponent("bad-id", isDirectory: true)
        try Self.writePluginFixture(at: badIDDir, id: "Invalid_Plugin")
        if case .failure(.invalidPluginID("Invalid_Plugin")) = PluginManifest.loadAndValidate(from: badIDDir) {
            // expected
        } else {
            Issue.record("Expected invalidPluginID")
        }

        // 路径穿越 entry
        let traversalDir = workspace.appendingPathComponent("traversal", isDirectory: true)
        try Self.writePluginFixture(at: traversalDir, id: "com.gotoo.traversal", entry: "../secret.html", createEntryFile: false)
        if case .failure(.unsafeRelativePath) = PluginManifest.loadAndValidate(from: traversalDir) {
            // expected
        } else {
            Issue.record("Expected unsafeRelativePath for ../secret.html")
        }

        // 符号链接逃逸 entry
        let outsideFile = workspace.appendingPathComponent("outside.html")
        try Data("secret".utf8).write(to: outsideFile)
        let symlinkDir = workspace.appendingPathComponent("symlink-plugin", isDirectory: true)
        try Self.writePluginFixture(at: symlinkDir, id: "com.gotoo.symlink", entry: "ui/index.html", createEntryFile: false)
        let uiFolder = symlinkDir.appendingPathComponent("ui", isDirectory: true)
        try FileManager.default.createDirectory(at: uiFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: uiFolder.appendingPathComponent("index.html"), withDestinationURL: outsideFile)
        if case .failure(.symlinkEscape) = PluginManifest.loadAndValidate(from: symlinkDir) {
            // expected
        } else {
            Issue.record("Expected symlinkEscape for symlink pointing outside plugin root")
        }
    }

    // MARK: - 3. PluginManager 优先级、SHA-256、Zip-Slip、目录/ZIP 安装与卸载

    @MainActor
    @Test("PluginManager reserves built-in IDs, prioritizes localDev > builtIn > installed, gates replacement, and isolates storage")
    func managerPriorityInstallAndUninstall() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-manager-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        let devDir = workspace.appendingPathComponent("LocalDevPlugin", isDirectory: true)

        try Self.writePluginFixture(at: builtInDir.appendingPathComponent("calc"), id: "com.gotoo.calc", name: "Calc BuiltIn", version: "1.0.0")
        try Self.writePluginFixture(
            at: builtInDir.appendingPathComponent("custom-builtin"),
            id: "org.official.builtin",
            name: "Custom BuiltIn",
            version: "1.0.0"
        )
        try Self.writePluginFixture(at: devDir, id: "com.gotoo.calc", name: "Calc LocalDev", version: "3.0.0-dev")

        let settingsBox = SettingsBox(
            PluginSystemSettings(
                enabled: true,
                developerModeEnabled: false,
                localDevPluginPaths: [devDir.path]
            )
        )

        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        var observerCalls = 0
        let token = manager.observe {
            observerCalls += 1
        }
        defer { manager.removeObserver(token) }

        manager.reloadAll()
        #expect(observerCalls == 1)
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .builtIn)
        #expect(manager.plugin(id: "com.gotoo.calc")?.manifest.version == "1.0.0")
        #expect(manager.plugin(id: "org.official.builtin")?.source == .builtIn)

        // 不允许卸载内置插件
        if case .failure(.uninstallNotAllowed) = manager.uninstallPlugin(id: "com.gotoo.calc") {
            // expected
        } else {
            Issue.record("Expected uninstallNotAllowed for built-in plugin")
        }

        // 拒绝安装与内置插件同 ID 或使用 com.gotoo.* 保留命名空间的第三方插件
        let hijackCalcFolder = workspace.appendingPathComponent("calc-hijack.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(at: hijackCalcFolder, id: "com.gotoo.calc", name: "Calc Hijack", version: "2.0.0")
        if case .failure(.reservedPluginID("com.gotoo.calc")) = await manager.installPluginAsync(from: hijackCalcFolder) {
            // expected
        } else {
            Issue.record("Expected reservedPluginID when installing package with built-in ID com.gotoo.calc")
        }

        let reservedNamespaceFolder = workspace.appendingPathComponent("gotoo-ns.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(at: reservedNamespaceFolder, id: "com.gotoo.thirdparty", name: "Fake Official", version: "1.0.0")
        if case .failure(.reservedPluginID("com.gotoo.thirdparty")) = await manager.installPluginAsync(from: reservedNamespaceFolder) {
            // expected
        } else {
            Issue.record("Expected reservedPluginID for com.gotoo.* namespace")
        }

        let hijackNonGotooBuiltIn = workspace.appendingPathComponent("builtin-hijack.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(at: hijackNonGotooBuiltIn, id: "org.official.builtin", name: "Hijack Custom BuiltIn", version: "9.9.9")
        if case .failure(.reservedPluginID("org.official.builtin")) = await manager.installPluginAsync(from: hijackNonGotooBuiltIn) {
            // expected
        } else {
            Issue.record("Expected reservedPluginID when matching discovered non-com.gotoo built-in plugin ID")
        }

        // 即使直接落盘到 Installed 目录，reloadAll 仍保证 builtIn 优先于 installed 并拦截保留 ID
        try Self.writePluginFixture(
            at: installedDir.appendingPathComponent("com.gotoo.calc"),
            id: "com.gotoo.calc",
            name: "Dropped Calc Shadow",
            version: "9.0.0"
        )
        try Self.writePluginFixture(
            at: installedDir.appendingPathComponent("org.official.builtin"),
            id: "org.official.builtin",
            name: "Dropped Custom Shadow",
            version: "9.0.0"
        )
        manager.reloadAll()
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .builtIn)
        #expect(manager.plugin(id: "com.gotoo.calc")?.manifest.version == "1.0.0")
        #expect(manager.plugin(id: "org.official.builtin")?.source == .builtIn)
        #expect(manager.plugin(id: "org.official.builtin")?.manifest.version == "1.0.0")
        #expect(manager.diagnostics.contains { $0.source == .installed })

        // 开启开发者模式后 localDev 覆盖 builtIn；关闭后回退到 builtIn
        manager.setDeveloperModeEnabled(true)
        await manager.waitForPendingReload()
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .localDev)
        #expect(manager.plugin(id: "com.gotoo.calc")?.manifest.version == "3.0.0-dev")
        manager.setDeveloperModeEnabled(false)
        await manager.waitForPendingReload()
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .builtIn)

        // 合法第三方目录安装、未确认替换拦截、显式确认替换与卸载
        let demoV1Folder = workspace.appendingPathComponent("demo-v1.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(
            at: demoV1Folder,
            id: "com.example.demo",
            name: "Demo Plugin",
            version: "1.0.0",
            permissions: ["theme.read", "storage.local"]
        )
        let v1Install = await manager.installPluginAsync(from: demoV1Folder, approvedPermissions: [.themeRead, .storageLocal])
        guard case .success(let v1Res) = v1Install else {
            Issue.record("Expected third-party directory install to succeed, got \(v1Install)")
            return
        }
        #expect(v1Res.pluginID == "com.example.demo")
        #expect(v1Res.version == "1.0.0")
        #expect(!v1Res.replacedExisting)
        #expect(manager.plugin(id: "com.example.demo")?.source == .installed)
        #expect(settingsBox.value.approvedPermissions(for: "com.example.demo") == Set([.themeRead, .storageLocal]))

        let demoV2Folder = workspace.appendingPathComponent("demo-v2.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(
            at: demoV2Folder,
            id: "com.example.demo",
            name: "Demo Plugin",
            version: "2.0.0",
            permissions: ["theme.read", "storage.local", "network.outbound"]
        )
        // 默认 allowReplace == false 拒绝静默覆盖
        if case .failure(.pluginAlreadyInstalled("com.example.demo")) = await manager.installPluginAsync(from: demoV2Folder) {
            // expected
        } else {
            Issue.record("Expected pluginAlreadyInstalled when replacing without allowReplace: true")
        }
        #expect(manager.plugin(id: "com.example.demo")?.manifest.version == "1.0.0")

        // 预检报告替换信息与已有版本
        let inspectRes = await manager.inspectPluginPackageAsync(at: demoV2Folder)
        guard case .success(let inspection) = inspectRes else {
            Issue.record("Expected inspectPluginPackageAsync to succeed, got \(inspectRes)")
            return
        }
        #expect(inspection.willReplaceExisting)
        #expect(inspection.existingVersion == "1.0.0")
        #expect(inspection.manifest.version == "2.0.0")

        // 显式 allowReplace: true 替换成功
        let v2Install = await manager.installPluginAsync(
            from: demoV2Folder,
            allowReplace: true,
            approvedPermissions: [.themeRead, .storageLocal, .networkOutbound]
        )
        guard case .success(let v2Res) = v2Install else {
            Issue.record("Expected confirmed replacement to succeed, got \(v2Install)")
            return
        }
        #expect(v2Res.replacedExisting)
        #expect(v2Res.version == "2.0.0")
        #expect(manager.plugin(id: "com.example.demo")?.manifest.version == "2.0.0")
        #expect(settingsBox.value.approvedPermissions(for: "com.example.demo").contains(.networkOutbound))

        // 卸载后清除已批准权限记录
        let uninstallRes = manager.uninstallPlugin(id: "com.example.demo")
        if case .failure(let err) = uninstallRes {
            Issue.record("Expected uninstall to succeed, got \(err)")
        }
        #expect(manager.plugin(id: "com.example.demo") == nil)
        #expect(settingsBox.value.approvedPermissions(for: "com.example.demo").isEmpty)

        // ZIP 安装 + SHA-256 校验失败与成功
        let zipSourceDir = workspace.appendingPathComponent("zip-src", isDirectory: true)
        try Self.writePluginFixture(at: zipSourceDir, id: "com.example.zipdemo", name: "Zip Demo", version: "1.2.3")
        let validZip = workspace.appendingPathComponent("zipdemo.gotooplugin.zip")
        try Self.createZipFromDirectory(zipSourceDir, to: validZip)
        let realSHA = try PluginManager.computeSHA256(of: validZip)
        #expect(realSHA.count == 64)

        if case .failure(.checksumMismatch) = await manager.installPluginAsync(from: validZip, expectedSHA256: String(repeating: "0", count: 64)) {
            // expected
        } else {
            Issue.record("Expected checksumMismatch for wrong SHA-256")
        }

        let zipInstall = await manager.installPluginAsync(from: validZip, expectedSHA256: realSHA)
        guard case .success(let zipRes) = zipInstall else {
            Issue.record("Expected valid ZIP install to succeed, got \(zipInstall)")
            return
        }
        #expect(zipRes.sha256 == realSHA)
        #expect(manager.plugin(id: "com.example.zipdemo")?.source == .installed)

        // Zip-Slip 拦截
        let evilZip = workspace.appendingPathComponent("evil-slip.zip")
        try Self.createMaliciousZipSlipArchive(to: evilZip)
        if case .failure(.unsafeArchive) = await manager.installPluginAsync(from: evilZip) {
            // expected
        } else {
            Issue.record("Expected unsafeArchive for Zip-Slip payload")
        }

        // 含逃逸符号链接的目录安装被拦截
        let evilSymlinkDir = workspace.appendingPathComponent("evil-symlink-pkg", isDirectory: true)
        try Self.writePluginFixture(at: evilSymlinkDir, id: "com.example.evillink")
        try FileManager.default.createSymbolicLink(
            at: evilSymlinkDir.appendingPathComponent("leak.txt"),
            withDestinationURL: URL(fileURLWithPath: "/etc/hosts")
        )
        if case .failure(.symlinkEscape) = await manager.installPluginAsync(from: evilSymlinkDir) {
            // expected
        } else {
            Issue.record("Expected symlinkEscape when installing directory containing escaping symlink")
        }

        // 插件数据目录按来源命名空间隔离（builtIn 保持 PluginData/<id>，installed 位于 PluginData/installed/<id>）
        let builtInDataDir = try manager.pluginDataDirectory(for: "com.gotoo.calc", source: .builtIn)
        let installedDataDir = try manager.pluginDataDirectory(for: "com.example.zipdemo", source: .installed)
        let sameIDInstalledDataDir = try manager.pluginDataDirectory(for: "com.gotoo.calc", source: .installed)
        #expect(FileManager.default.fileExists(atPath: builtInDataDir.path))
        #expect(FileManager.default.fileExists(atPath: installedDataDir.path))
        #expect(builtInDataDir.lastPathComponent == "com.gotoo.calc")
        #expect(builtInDataDir.deletingLastPathComponent().lastPathComponent == "PluginData")
        #expect(installedDataDir.deletingLastPathComponent().lastPathComponent == "installed")
        #expect(builtInDataDir.path != sameIDInstalledDataDir.path)
        #expect(throws: PluginValidationError.self) {
            _ = try manager.pluginDataDirectory(for: "../escape")
        }
    }

    @MainActor
    @Test("Installed plugins require user approval for CSP network.outbound and bridge permissions, and confirmation prompt discloses sensitive capabilities")
    func installedPluginPermissionApprovalAndConfirmationPrompt() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-perm-gate-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("thirdparty", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.example.netwidget",
            name: "Net Widget",
            version: "2.1.0",
            permissions: [
                "theme.read",
                "storage.local",
                "workspace.read.metadata",
                "workspace.saveFile",
                "network.outbound",
            ]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let installedPlugin = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .installed, isEnabled: true)

        var settings = UserSettings()
        settings.pluginSystem = PluginSystemSettings(enabled: true)

        // 未批准权限时：CSP 强制 connect-src 'none'，桥接拒绝所有声明权限
        let schemeHandler = PluginSchemeHandler(plugin: installedPlugin, pluginSystemSettings: settings.pluginSystem)
        #expect(schemeHandler.contentSecurityPolicy().contains("connect-src 'none'"))

        let dataDir = workspace.appendingPathComponent("PluginData/installed/com.example.netwidget", isDirectory: true)
        let bridge = PluginBridgeHandler(
            plugin: installedPlugin,
            hostContext: MockPluginHostContext(),
            pluginDataDirectory: dataDir,
            settings: settings
        )
        for method in ["theme.getCurrent", "storage.get", "workspace.getActiveSelection", "workspace.saveFile"] {
            let res = await bridge.handleRequest(method: method, params: ["key": "k"])
            if case .failure(let err) = res {
                #expect(err.code == "permission_denied")
            } else {
                Issue.record("Expected permission_denied for unapproved installed plugin method \(method)")
            }
        }

        // 批准部分权限（不含 network.outbound）时：存储与主题可用，但 CSP 仍阻断外联
        settings.pluginSystem.setApprovedPermissions([.themeRead, .storageLocal], for: installedPlugin.id)
        schemeHandler.updatePluginSystemSettings(settings.pluginSystem)
        bridge.updatePluginSystemSettings(settings.pluginSystem)
        #expect(schemeHandler.contentSecurityPolicy().contains("connect-src 'none'"))
        _ = try await bridge.handleRequest(method: "storage.set", params: ["key": "k", "value": "ok"]).get()
        let readBack = try await bridge.handleRequest(method: "storage.get", params: ["key": "k"]).get()
        #expect((readBack["value"] as? String) == "ok")

        // 批准 network.outbound 后：CSP 放行 https:
        settings.pluginSystem.setApprovedPermissions([.themeRead, .storageLocal, .networkOutbound], for: installedPlugin.id)
        schemeHandler.updatePluginSystemSettings(settings.pluginSystem)
        #expect(schemeHandler.contentSecurityPolicy().contains("connect-src gotoo-plugin://com.example.netwidget https:"))

        // 安装确认弹窗文案包含插件 ID、替换警告、槽位与敏感权限高亮
        let inspection = PluginInstallInspection(
            manifest: manifest,
            willReplaceExisting: true,
            existingVersion: "1.0.0"
        )
        let prompt = PreferencesWindowController.makePluginInstallConfirmationPrompt(for: inspection)
        #expect(prompt.isWarning)
        #expect(prompt.isDestructive)
        #expect(prompt.message.contains("com.example.netwidget"))
        #expect(prompt.message.contains("1.0.0"))
        #expect(prompt.message.contains("network.outbound"))
        #expect(prompt.message.contains("workspace.saveFile"))
        #expect(prompt.message.contains("workspace.read.metadata"))
    }

    @MainActor
    @Test("PluginManager rejects non-ZIP TAR archive masquerading as .zip before extraction")
    func managerFailingZipExtractionReturnsInstallFailed() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-manager-unzip-fail-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        let sourceDir = workspace.appendingPathComponent("tar-src", isDirectory: true)
        try Self.writePluginFixture(at: sourceDir, id: "com.gotoo.badzip", name: "Bad Zip", version: "1.0.0")

        // Valid tar archive with a .zip suffix must be rejected fail-closed by ZIP header validation before extraction.
        let nonZipArchive = workspace.appendingPathComponent("not-a-zip.gotooplugin.zip")
        try Self.createTarArchive(from: sourceDir, to: nonZipArchive)

        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        let result = await manager.installPluginAsync(from: nonZipArchive)
        if case .failure(.unsafeArchive(let message)) = result {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected unsafeArchive when non-ZIP archive has .zip suffix, got \(result)")
        }
    }

    // MARK: - 4. PluginSchemeHandler 资源加载、防穿越与 CSP

    @MainActor
    @Test("PluginSchemeHandler serves local assets with CSP and blocks host mismatch and traversal")
    func schemeHandlerSecurityAndCSP() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-scheme-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("plugin", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.calculator",
            permissions: ["theme.read"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)
        let handler = PluginSchemeHandler(plugin: loaded)

        let entryURL = try #require(PluginSchemeHandler.entryURL(for: loaded))
        let okResp = try handler.resolveResource(for: entryURL).get()
        #expect(okResp.statusCode == 200)
        #expect(okResp.mimeType == "text/html; charset=utf-8")
        #expect(okResp.headers["Cache-Control"] == "no-store")
        #expect(okResp.headers["Content-Security-Policy"]?.contains("connect-src 'none'") == true)

        // 跨插件 host 拦截
        let otherHost = try #require(URL(string: "gotoo-plugin://com.other.evil/ui/index.html"))
        if case .failure(.hostMismatch) = handler.resolveResource(for: otherHost) {
            // expected
        } else {
            Issue.record("Expected hostMismatch")
        }

        // 编码路径穿越拦截
        let encodedTraversal = try #require(URL(string: "gotoo-plugin://com.gotoo.calculator/ui/%2e%2e/manifest.json"))
        if case .failure(.unsafePath) = handler.resolveResource(for: encodedTraversal) {
            // expected
        } else {
            Issue.record("Expected unsafePath for percent-encoded traversal")
        }

        // 非法协议拦截
        let httpsURL = try #require(URL(string: "https://example.com/ui/index.html"))
        if case .failure(.invalidScheme) = handler.resolveResource(for: httpsURL) {
            // expected
        } else {
            Issue.record("Expected invalidScheme for https URL")
        }
    }

    // MARK: - 5. PluginBridgeHandler 权限门控、存储、saveFile 安全与重名递增

    @MainActor
    @Test("PluginBridgeHandler enforces permissions, persists storage, filters sensitive selection, and protects saveFile boundaries")
    func bridgePermissionsStorageAndSaveFile() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-bridge-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.calculator",
            name: "灵算计算器",
            permissions: [
                "theme.read",
                "workspace.read.metadata",
                "workspace.chooseFolder",
                "workspace.saveFile",
                "storage.local",
                "clipboard.write",
                "ui.status",
            ]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        // 最小权限插件（无存储与保存权限）
        let restrictedDir = workspace.appendingPathComponent("restricted", isDirectory: true)
        try Self.writePluginFixture(at: restrictedDir, id: "com.gotoo.restricted", permissions: [])
        let restrictedManifest = try PluginManifest.loadAndValidate(from: restrictedDir).get()
        let restrictedPlugin = LoadedPlugin(manifest: restrictedManifest, rootURL: restrictedDir, source: .builtIn, isEnabled: true)

        let dataDir = workspace.appendingPathComponent("data/com.gotoo.calculator", isDirectory: true)
        let saveDir = workspace.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = saveDir

        let restrictedBridge = PluginBridgeHandler(
            plugin: restrictedPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/com.gotoo.restricted", isDirectory: true)
        )
        for method in ["theme.getCurrent", "storage.get", "workspace.saveFile", "clipboard.writeText", "ui.showStatus", "reminders.notify"] {
            let denied = await restrictedBridge.handleRequest(method: method, params: [:])
            if case .failure(let err) = denied {
                #expect(err.code == "permission_denied")
            } else {
                Issue.record("Expected permission_denied for \(method)")
            }
        }

        let theme = ResolvedTheme.resolve(preset: .nordic, isDark: true)
        var userSettings = UserSettings()
        userSettings.textScale = 1.15
        userSettings.motionSpeed = .natural

        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: dataDir,
            theme: theme,
            settings: userSettings,
            reduceMotionProvider: { false }
        )

        // 1) theme.getCurrent 校验完整锁定字段
        let themePayload = try await bridge.handleRequest(method: "theme.getCurrent", params: [:]).get()
        let requiredThemeKeys = [
            "preset",
            "isDark",
            "isIncreasedContrast",
            "differentiateWithoutColor",
            "textScale",
            "motionSpeed",
            "reduceMotion",
            "uiFontFamily",
            "monoFontFamily",
            "accentHex",
            "surfaceHex",
            "surfaceRaisedHex",
            "canvasHex",
            "inkPrimaryHex",
            "inkSecondaryHex",
            "inkTertiaryHex",
            "borderHex",
            "dangerHex",
            "successHex",
            "colors",
        ]
        for key in requiredThemeKeys {
            #expect(themePayload[key] != nil, "Missing theme key: \(key)")
        }
        #expect((themePayload["preset"] as? String) == "nordic")
        #expect((themePayload["isDark"] as? Bool) == true)
        #expect((themePayload["canvasHex"] as? String)?.hasPrefix("#") == true)

        // 2) storage 读写持久化与删除
        _ = try await bridge.handleRequest(method: "storage.set", params: ["key": "draft", "value": "477.5 * 2"]).get()
        let secondBridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: dataDir,
            theme: theme,
            settings: userSettings
        )
        let fetched = try await secondBridge.handleRequest(method: "storage.get", params: ["key": "draft"]).get()
        #expect((fetched["value"] as? String) == "477.5 * 2")
        _ = try await secondBridge.handleRequest(method: "storage.remove", params: ["key": "draft"]).get()
        let afterRemove = try await secondBridge.handleRequest(method: "storage.get", params: ["key": "draft"]).get()
        #expect(afterRemove["value"] is NSNull)

        let oversizedValue = String(repeating: "a", count: PluginBridgeHandler.maxStorageBytes + 64)
        let limitResult = await bridge.handleRequest(method: "storage.set", params: ["key": "huge", "value": oversizedValue])
        if case .failure(let err) = limitResult {
            #expect(err.code == "storage_limit_exceeded")
        } else {
            Issue.record("Expected storage_limit_exceeded for > 4 MB payload")
        }

        // 2.5) workspace.chooseFolder 正常选择（含异步挂起）与取消
        hostContext.chosenFolderToReturn = saveDir
        hostContext.chooseFolderAsyncDelay = .milliseconds(1)
        let chosenRes = try await bridge.handleRequest(
            method: "workspace.chooseFolder",
            params: ["defaultPath": saveDir.path, "title": "选择保存目录"]
        ).get()
        #expect((chosenRes["cancelled"] as? Bool) == false)
        #expect((chosenRes["path"] as? String)?.hasSuffix("/notes") == true)
        #expect(hostContext.lastChooseFolderTitle == "选择保存目录")

        hostContext.chosenFolderToReturn = nil
        hostContext.chooseFolderAsyncDelay = .zero
        let cancelledRes = try await bridge.handleRequest(method: "workspace.chooseFolder", params: [:]).get()
        #expect((cancelledRes["cancelled"] as? Bool) == true)
        #expect(cancelledRes["path"] is NSNull)

        // 3) workspace.getActiveSelection 过滤 PrivacyGuard 敏感文件
        let safeDoc = saveDir.appendingPathComponent("budget.md")
        let envFile = saveDir.appendingPathComponent(".env")
        let keyFile = saveDir.appendingPathComponent("server.pem")
        try Data("ok".utf8).write(to: safeDoc)
        try Data("SECRET=1".utf8).write(to: envFile)
        try Data("KEY".utf8).write(to: keyFile)
        hostContext.selectedEntries = [
            FileEntry(url: safeDoc, isDirectory: false),
            FileEntry(url: envFile, isDirectory: false),
            FileEntry(url: keyFile, isDirectory: false),
        ]
        let selection = try await bridge.handleRequest(method: "workspace.getActiveSelection", params: [:]).get()
        let selectedFiles = try #require(selection["selectedFiles"] as? [[String: Any]])
        #expect(selectedFiles.count == 1)
        #expect((selectedFiles.first?["name"] as? String) == "budget.md")

        // 4) workspace.saveFile 正常保存、冲突递增 `name (2).md`、`fail` 策略与中栏定位回调
        let save1 = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": saveDir.path,
                "suggestedFileName": "伯虎十二月.md",
                "content": "# 伯虎十二月\n700.11\n",
                "revealInMiddlePane": true,
            ]
        ).get()
        #expect((save1["saved"] as? Bool) == true)
        #expect((save1["fileName"] as? String) == "伯虎十二月.md")
        #expect((save1["renamedFromConflict"] as? Bool) == false)
        #expect((save1["revealed"] as? Bool) == true)
        #expect(hostContext.revealedURLs.count == 1)
        #expect(hostContext.revealedURLs.last?.lastPathComponent == "伯虎十二月.md")

        let save2 = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": saveDir.path,
                "suggestedFileName": "伯虎十二月.md",
                "content": "# 第二份\n",
            ]
        ).get()
        #expect((save2["fileName"] as? String) == "伯虎十二月 (2).md")
        #expect((save2["renamedFromConflict"] as? Bool) == true)
        #expect((save2["revealed"] as? Bool) == true)
        #expect(hostContext.revealedURLs.last?.lastPathComponent == "伯虎十二月 (2).md")

        // 原文件内容未被覆盖
        let firstContent = try String(contentsOf: saveDir.appendingPathComponent("伯虎十二月.md"), encoding: .utf8)
        #expect(firstContent.contains("700.11"))

        // revealInMiddlePane == false 不触发中栏定位回调
        let revealCountBefore = hostContext.revealedURLs.count
        let saveNoReveal = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": saveDir.path,
                "suggestedFileName": "quiet-note.txt",
                "content": "silent",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((saveNoReveal["revealed"] as? Bool) == false)
        #expect(hostContext.revealedURLs.count == revealCountBefore)

        // workspace.revealInGotoo 正常定位与敏感路径拦截
        _ = try await bridge.handleRequest(
            method: "workspace.revealInGotoo",
            params: ["path": saveDir.appendingPathComponent("quiet-note.txt").path]
        ).get()
        #expect(hostContext.revealedURLs.count == revealCountBefore + 1)

        let sensitiveReveal = await bridge.handleRequest(method: "workspace.revealInGotoo", params: ["path": envFile.path])
        if case .failure(let err) = sensitiveReveal {
            #expect(err.code == "unsafe_path")
        } else {
            Issue.record("Expected unsafe_path when revealing sensitive .env file")
        }

        // conflictPolicy == "fail" 拒绝覆盖
        let failResult = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": saveDir.path,
                "suggestedFileName": "伯虎十二月.md",
                "content": "overwrite",
                "conflictPolicy": "fail",
            ]
        )
        if case .failure(let err) = failResult {
            #expect(err.code == "file_exists")
        } else {
            Issue.record("Expected file_exists error for conflictPolicy == fail")
        }

        // 非法文件名与可执行扩展名拦截
        for badName in ["../escape.md", "sub/a.md", ".hidden.md", "script.sh", "run.command", "a\\b.txt"] {
            let res = await bridge.handleRequest(
                method: "workspace.saveFile",
                params: [
                    "directory": saveDir.path,
                    "suggestedFileName": badName,
                    "content": "test",
                ]
            )
            if case .failure(let err) = res {
                #expect(err.code == "unsafe_path", "Unexpected error code for \(badName): \(err.code)")
            } else {
                Issue.record("Expected unsafe_path for bad filename \(badName)")
            }
        }

        // 系统目录与 /System/Volumes/Data 前缀、符号链接穿越拦截
        let symlinkToEtc = workspace.appendingPathComponent("link-to-etc", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkToEtc, withDestinationURL: URL(fileURLWithPath: "/etc"))
        let blockedDirs = [
            "/System",
            "/usr",
            "/Library",
            "/Applications",
            "/etc",
            "/private/var",
            "/System/Volumes/Data/Library",
            "/System/Volumes/Data/private/var",
            symlinkToEtc.path,
        ]
        for dirPath in blockedDirs {
            let res = await bridge.handleRequest(
                method: "workspace.saveFile",
                params: [
                    "directory": dirPath,
                    "suggestedFileName": "safe.md",
                    "content": "hello",
                ]
            )
            if case .failure(let err) = res {
                #expect(err.code == "unsafe_path", "Expected unsafe_path for \(dirPath), got \(err.code)")
            } else {
                Issue.record("Expected unsafe_path for system/symlink dir \(dirPath)")
            }
        }

        // 4.5) 目录白名单授权：未选择目录被 directory_not_authorized 拦截；chooseFolder 授权后放行；切栏后仍允许原地覆写已打开文件
        let unchosenDir = workspace.appendingPathComponent("unchosen", isDirectory: true)
        try FileManager.default.createDirectory(at: unchosenDir, withIntermediateDirectories: true)

        let deniedUnchosen = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": unchosenDir.path,
                "suggestedFileName": "blocked.md",
                "content": "should not write",
            ]
        )
        if case .failure(let err) = deniedUnchosen {
            #expect(err.code == "directory_not_authorized")
        } else {
            Issue.record("Expected directory_not_authorized for unchosen directory outside activeDir")
        }
        #expect(!FileManager.default.fileExists(atPath: unchosenDir.appendingPathComponent("blocked.md").path))

        hostContext.chosenFolderToReturn = unchosenDir
        _ = try await bridge.handleRequest(
            method: "workspace.chooseFolder",
            params: ["defaultPath": unchosenDir.path]
        ).get()
        hostContext.chosenFolderToReturn = nil

        let savedAfterChoose = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": unchosenDir.path,
                "suggestedFileName": "authorized.md",
                "content": "ok after chooseFolder",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((savedAfterChoose["saved"] as? Bool) == true)
        #expect(try String(contentsOf: unchosenDir.appendingPathComponent("authorized.md"), encoding: .utf8) == "ok after chooseFolder")

        // 宿主打开另一个未授权目录中的文件后，切走 activeDir，原地 overwrite 该文件仍放行，但在同目录新建文件被拒
        let openedOnlyDir = workspace.appendingPathComponent("opened-only", isDirectory: true)
        try FileManager.default.createDirectory(at: openedOnlyDir, withIntermediateDirectories: true)
        let hostOpenedFile = openedOnlyDir.appendingPathComponent("ledger.calc.md")
        try Data("1 + 1\n".utf8).write(to: hostOpenedFile)
        let hostOpenedPayload = try #require(PluginBridgeHandler.makeOpenedFilePayload(for: hostOpenedFile))
        bridge.registerHostOpenedFile(canonicalURL: hostOpenedFile, payload: hostOpenedPayload)

        let otherActiveDir = workspace.appendingPathComponent("other-active", isDirectory: true)
        try FileManager.default.createDirectory(at: otherActiveDir, withIntermediateDirectories: true)
        let symlinkToOtherActive = workspace.appendingPathComponent("link-to-other-active", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkToOtherActive, withDestinationURL: otherActiveDir)
        hostContext.activeDir = symlinkToOtherActive

        let inPlaceAfterSwitch = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": openedOnlyDir.path,
                "suggestedFileName": "ledger.calc.md",
                "content": "2 + 2\n",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((inPlaceAfterSwitch["overwritten"] as? Bool) == true)
        #expect(try String(contentsOf: hostOpenedFile, encoding: .utf8) == "2 + 2\n")

        let newFileInOpenedOnlyDir = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": openedOnlyDir.path,
                "suggestedFileName": "sneaky.md",
                "content": "blocked",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        )
        if case .failure(let err) = newFileInOpenedOnlyDir {
            #expect(err.code == "directory_not_authorized")
        } else {
            Issue.record("Expected directory_not_authorized when creating new file in non-authorized opened-file parent dir")
        }
        #expect(!FileManager.default.fileExists(atPath: openedOnlyDir.appendingPathComponent("sneaky.md").path))

        // 符号链接 activeDir 与真实路径 canonicalDir 匹配放行
        let savedViaCanonicalActive = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": otherActiveDir.path,
                "suggestedFileName": "via-symlink-active.md",
                "content": "symlink ok",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((savedViaCanonicalActive["saved"] as? Bool) == true)

        // 恢复原 activeDir
        hostContext.activeDir = saveDir

        // clipboard & ui.showStatus
        _ = try await bridge.handleRequest(method: "clipboard.writeText", params: ["text": "700.11"]).get()
        #expect(hostContext.clipboardTexts == ["700.11"])
        _ = try await bridge.handleRequest(method: "ui.showStatus", params: ["message": "已保存", "severity": "success"]).get()
        #expect(hostContext.statusMessages.last?.message == "已保存")
        #expect(hostContext.statusMessages.last?.severity == .success)
    }

    // MARK: - 6. 通知策略与免打扰 / 样式路由

    @MainActor
    @Test("NotificationService and Bridge route plugin reminders respecting allowPluginReminders, quiet hours, urgent override, and delivery styles")
    func pluginReminderPolicyAndRouting() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-reminder-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let delivery = RecordedNotificationDelivery()
        let cal = Self.utcCalendar()
        let notifBox = NotificationSettingsBox(
            NotificationSettings(
                allowPluginReminders: true,
                reminderDeliveryStyle: .bubbleAndSystem,
                quietHoursEnabled: true,
                quietHoursStartHour: 22,
                quietHoursEndHour: 8
            )
        )
        var currentTime = Self.utcDate(hour: 14)

        let service = NotificationService(
            delivery: delivery,
            settingsProvider: { notifBox.value },
            calendar: cal,
            nowProvider: { currentTime }
        )

        var inAppReminders: [(pluginID: String, title: String, body: String)] = []
        service.onPluginInAppReminder = { pluginID, _, title, body, _ in
            inAppReminders.append((pluginID, title, body))
        }

        let pluginDir = workspace.appendingPathComponent("reminder-plugin", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.gotoo.reminder", name: "Reminder", permissions: ["reminders.schedule"])
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let hostContext = MockPluginHostContext()
        hostContext.notificationService = service

        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/com.gotoo.reminder", isDirectory: true)
        )

        // 1) 白天 bubbleAndSystem：应用内 + 系统通知均触发
        let policyDay = try await bridge.handleRequest(method: "reminders.getPolicy", params: [:]).get()
        #expect((policyDay["allowPluginReminders"] as? Bool) == true)
        #expect((policyDay["style"] as? String) == "bubbleAndSystem")
        #expect((policyDay["inQuietHours"] as? Bool) == false)

        let res1 = try await bridge.handleRequest(method: "reminders.notify", params: ["title": "喝水", "body": "起身活动一下"]).get()
        #expect((res1["delivered"] as? Bool) == true)
        #expect(inAppReminders.count == 1)

        // 2) bubbleOnly：仅触发应用内回调，不发系统通知
        notifBox.value.reminderDeliveryStyle = .bubbleOnly
        let res2 = try await bridge.handleRequest(method: "reminders.notify", params: ["title": "仅气泡", "body": "内容"]).get()
        #expect((res2["delivered"] as? Bool) == true)
        #expect(inAppReminders.count == 2)

        // 3) systemOnly：仅发系统通知，不触发应用内回调
        notifBox.value.reminderDeliveryStyle = .systemOnly
        let res3 = try await bridge.handleRequest(method: "reminders.notify", params: ["title": "仅系统", "body": "横幅"]).get()
        #expect((res3["delivered"] as? Bool) == true)
        #expect(inAppReminders.count == 2)

        // 4) 免打扰时段拦截非紧急提醒，紧急提醒允许穿透
        currentTime = Self.utcDate(hour: 23)
        let quietRes = try await bridge.handleRequest(method: "reminders.notify", params: ["title": "夜间", "body": "静默"]).get()
        #expect((quietRes["delivered"] as? Bool) == false)
        #expect((quietRes["reason"] as? String) == "quiet_hours")

        let urgentRes = try await bridge.handleRequest(
            method: "reminders.notify",
            params: ["title": "紧急", "body": "立即查看", "urgent": true]
        ).get()
        #expect((urgentRes["delivered"] as? Bool) == true)

        // 5) 关闭插件提醒总开关后拒绝投递
        notifBox.value.allowPluginReminders = false
        currentTime = Self.utcDate(hour: 15)
        let disabledRes = try await bridge.handleRequest(method: "reminders.notify", params: ["title": "已关闭", "body": "测试"]).get()
        #expect((disabledRes["delivered"] as? Bool) == false)
        #expect((disabledRes["reason"] as? String) == "disabled_by_user")

        for _ in 0..<25 where delivery.delivered.count < 3 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivery.delivered.count == 3)
        #expect(delivery.delivered.map(\.title) == ["喝水", "仅系统", "紧急"])
    }

    // MARK: - 7. PluginWebViewHost 快捷键透传与审查器开关同步

    @MainActor
    @Test("PluginWebViewHost intercepts plugin shortcuts without hijacking standard editing keys and syncs inspector flag")
    func webViewHostShortcutInterceptionAndInspectorSync() throws {
        // 需透传的插件快捷键
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "s", modifiers: [.command])
                == PluginShortcutPayload(key: "s", metaKey: true, shiftKey: false, altKey: false, ctrlKey: false)
        )
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "S", modifiers: [.command, .shift])
                == PluginShortcutPayload(key: "s", metaKey: true, shiftKey: true, altKey: false, ctrlKey: false)
        )
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "c", modifiers: [.command, .option])
                == PluginShortcutPayload(key: "c", metaKey: true, shiftKey: false, altKey: true, ctrlKey: false)
        )
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "t", modifiers: [.command])
                == PluginShortcutPayload(key: "t", metaKey: true, shiftKey: false, altKey: false, ctrlKey: false)
        )
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "l", modifiers: [.command, .option])
                == PluginShortcutPayload(key: "l", metaKey: true, shiftKey: false, altKey: true, ctrlKey: false)
        )
        #expect(
            PluginWebViewHost.interceptedShortcutPayload(key: "n", modifiers: [.command])
                == PluginShortcutPayload(key: "n", metaKey: true, shiftKey: false, altKey: false, ctrlKey: false)
        )

        // 标准编辑键必须放行给 WebView 原生处理
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "c", modifiers: [.command]) == nil)
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "v", modifiers: [.command]) == nil)
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "x", modifiers: [.command]) == nil)
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "a", modifiers: [.command]) == nil)
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "z", modifiers: [.command]) == nil)
        #expect(PluginWebViewHost.interceptedShortcutPayload(key: "z", modifiers: [.command, .shift]) == nil)

        // Inspector 开关实时同步
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-host-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.gotoo.calculator", permissions: ["theme.read"])
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        var settings = UserSettings()
        settings.pluginSystem.developerModeEnabled = false
        settings.pluginSystem.enableWebViewInspector = true

        let host = PluginWebViewHost(
            plugin: loaded,
            hostContext: nil,
            pluginDataDirectory: workspace.appendingPathComponent("data", isDirectory: true),
            theme: ResolvedTheme.resolve(preset: .classic, isDark: false),
            settings: settings,
            frame: NSRect(x: 0, y: 0, width: 280, height: 500)
        )
        defer { host.teardown() }

        #expect(!host.webView.isInspectable)

        settings.pluginSystem.developerModeEnabled = true
        host.applyPluginSystemSettings(settings.pluginSystem)
        #expect(host.webView.isInspectable)

        settings.pluginSystem.enableWebViewInspector = false
        host.applyPluginSystemSettings(settings.pluginSystem)
        #expect(!host.webView.isInspectable)
    }

    // MARK: - 8. fileAssociations 解析、合法性拦截与最长后缀优先路由

    @MainActor
    @Test("PluginManifest validates fileAssociations suffixes and PluginManager matches longest suffix with source priority")
    func fileAssociationsValidationAndLongestSuffixRouting() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-fileassoc-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1) 缺省向后兼容 & 正常大写规范化 + 最长后缀匹配
        let validDir = workspace.appendingPathComponent("valid-assoc", isDirectory: true)
        try Self.writePluginFixture(
            at: validDir,
            id: "com.gotoo.calcassoc",
            name: "灵算",
            permissions: ["theme.read", "storage.local", "workspace.read.metadata"],
            fileAssociations: [
                [
                    "suffixes": [".MD", ".CALC.MD"],
                    "displayName": "灵算计算表",
                ]
            ]
        )
        let validManifest = try PluginManifest.loadAndValidate(from: validDir).get()
        #expect(validManifest.fileAssociations.count == 1)
        let assoc = try #require(validManifest.fileAssociations.first)
        #expect(assoc.suffixes == [".md", ".calc.md"])
        #expect(assoc.autoOpenOnSelect == true)
        #expect(assoc.displayName == "灵算计算表")
        #expect(assoc.matchedSuffix(forFileName: "伯虎十二月.CALC.MD") == ".calc.md")
        #expect(assoc.matchedSuffix(forFileName: "notes.MD") == ".md")
        #expect(assoc.matchedSuffix(forFileName: "photo.png") == nil)

        // 2) 非法后缀全部抛出 invalidSlotConfiguration
        let invalidSuffixCases: [[String]] = [
            [],
            ["calc.md"],
            ["."],
            ["..md"],
            [".a/b"],
            [".a\\b"],
            [".a\0b"],
            [" .calc.md"],
            [".calc .md"],
            [".calc."],
        ]
        for (idx, badSuffixes) in invalidSuffixCases.enumerated() {
            let badDir = workspace.appendingPathComponent("bad-suffix-\(idx)", isDirectory: true)
            try Self.writePluginFixture(
                at: badDir,
                id: "com.gotoo.badsuffix\(idx)",
                permissions: ["theme.read", "workspace.read.metadata"],
                fileAssociations: [["suffixes": badSuffixes]]
            )
            if case .failure(.invalidSlotConfiguration) = PluginManifest.loadAndValidate(from: badDir) {
                // expected
            } else {
                Issue.record("Expected invalidSlotConfiguration for suffixes \(badSuffixes)")
            }
        }

        // 3) 声明 fileAssociations 但缺少 slot.rightPanel.tab 时拦截
        let noRightSlotDir = workspace.appendingPathComponent("no-right-slot", isDirectory: true)
        try Self.writePluginFixture(
            at: noRightSlotDir,
            id: "com.gotoo.norightslot",
            slots: ["slot.commandPalette.actions"],
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".calc.md"]]]
        )
        if case .failure(.invalidSlotConfiguration) = PluginManifest.loadAndValidate(from: noRightSlotDir) {
            // expected
        } else {
            Issue.record("Expected invalidSlotConfiguration when fileAssociations lacks slot.rightPanel.tab")
        }

        // 4) PluginManager.pluginForFile：最长后缀优先 + 同长度按 localDev > installed > builtIn 优先级 + 开关尊重
        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        let devDir = workspace.appendingPathComponent("DevPlugin", isDirectory: true)

        try Self.writePluginFixture(
            at: builtInDir.appendingPathComponent("md-viewer"),
            id: "com.gotoo.mdviewer",
            name: "Alpha Markdown",
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".md"], "autoOpenOnSelect": true]]
        )
        try Self.writePluginFixture(
            at: builtInDir.appendingPathComponent("calc-builtin"),
            id: "com.gotoo.calcbuiltin",
            name: "Beta Calc",
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )
        try Self.writePluginFixture(
            at: builtInDir.appendingPathComponent("manual-only"),
            id: "com.gotoo.manualonly",
            name: "Manual Viewer",
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".manual.txt"], "autoOpenOnSelect": false]]
        )
        try Self.writePluginFixture(
            at: installedDir.appendingPathComponent("com.example.calcinstalled"),
            id: "com.example.calcinstalled",
            name: "Zeta Installed Calc",
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )
        try Self.writePluginFixture(
            at: devDir,
            id: "com.gotoo.calcdev",
            name: "ZZ LocalDev Calc",
            permissions: ["theme.read", "workspace.read.metadata"],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )

        let settingsBox = SettingsBox(
            PluginSystemSettings(
                enabled: true,
                developerModeEnabled: true,
                localDevPluginPaths: [devDir.path]
            )
        )
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )
        manager.reloadAll()

        let sampleCalcFile = workspace.appendingPathComponent("伯虎十二月.calc.md")
        let sampleMdFile = workspace.appendingPathComponent("readme.md")
        let sampleManualFile = workspace.appendingPathComponent("sheet.manual.txt")
        let folderNamedCalc = workspace.appendingPathComponent("dir.calc.md", isDirectory: true)
        try Data("1 + 1\n".utf8).write(to: sampleCalcFile)
        try Data("# hi\n".utf8).write(to: sampleMdFile)
        try Data("x\n".utf8).write(to: sampleManualFile)
        try FileManager.default.createDirectory(at: folderNamedCalc, withIntermediateDirectories: true)

        // 同长度 .calc.md：localDev 优先于 installed 与 builtIn（即便名称排序靠后）
        #expect(manager.pluginForFile(at: sampleCalcFile)?.id == "com.gotoo.calcdev")
        // 普通 .md 仍命中 .md 插件
        #expect(manager.pluginForFile(at: sampleMdFile)?.id == "com.gotoo.mdviewer")
        // 目录绝不命中
        #expect(manager.pluginForFile(at: folderNamedCalc) == nil)
        // autoOpenOnSelect == false 仅在 requireAutoOpen == false 时命中
        #expect(manager.pluginForFile(at: sampleManualFile, requireAutoOpen: true) == nil)
        #expect(manager.pluginForFile(at: sampleManualFile, requireAutoOpen: false)?.id == "com.gotoo.manualonly")

        // 关闭开发者模式 -> installed 胜出 builtIn（即使 installed 名称排序在 builtIn 之后）
        manager.setDeveloperModeEnabled(false)
        await manager.waitForPendingReload()
        #expect(manager.pluginForFile(at: sampleCalcFile)?.id == "com.example.calcinstalled")

        // 禁用 installed 插件 -> builtIn .calc.md 胜出 .md（最长后缀优先）
        manager.setPluginEnabled("com.example.calcinstalled", enabled: false)
        #expect(manager.pluginForFile(at: sampleCalcFile)?.id == "com.gotoo.calcbuiltin")

        // 关闭插件总开关 -> 返回 nil
        manager.setPluginSystemEnabled(false)
        #expect(manager.pluginForFile(at: sampleCalcFile) == nil)
    }

    // MARK: - 9. 受控文件载荷、原地覆写授权门控、.calc.md 重名递增与冷启动推送

    @MainActor
    @Test("PluginBridgeHandler guards opened file payloads, enforces overwrite authorization, and increments compound .calc.md names")
    func openedFileGuardsOverwriteAuthorizationAndCompoundRename() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-openfile-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.calculator",
            name: "灵算计算器",
            permissions: [
                "theme.read",
                "workspace.read.metadata",
                "workspace.chooseFolder",
                "workspace.saveFile",
                "storage.local",
            ],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        // 1) makeOpenedFilePayload 正常载荷与只读标识
        let calcFile = docsDir.appendingPathComponent("伯虎十二月.calc.md")
        try Data("# 伯虎十二月\n477.5 * 2\n".utf8).write(to: calcFile)
        let payload = try #require(PluginBridgeHandler.makeOpenedFilePayload(for: calcFile))
        #expect((payload["fileName"] as? String) == "伯虎十二月.calc.md")
        #expect((payload["content"] as? String) == "# 伯虎十二月\n477.5 * 2\n")
        #expect((payload["readOnly"] as? Bool) == false)
        #expect((payload["path"] as? String)?.hasSuffix("/docs/伯虎十二月.calc.md") == true)
        #expect((payload["directory"] as? String)?.hasSuffix("/docs") == true)
        #expect((payload["modifiedAt"] as? String)?.isEmpty == false)

        let readOnlyFile = docsDir.appendingPathComponent("readonly.calc.md")
        try Data("1 + 1\n".utf8).write(to: readOnlyFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnlyFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: readOnlyFile.path) }
        let readOnlyPayload = try #require(PluginBridgeHandler.makeOpenedFilePayload(for: readOnlyFile))
        #expect((readOnlyPayload["readOnly"] as? Bool) == true)

        // 2) makeOpenedFilePayload 安全拦截：敏感文件、系统目录、超限体积、非 UTF-8、目录
        let envFile = docsDir.appendingPathComponent(".env")
        try Data("SECRET=1\n".utf8).write(to: envFile)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: envFile) == nil)

        let pemFile = docsDir.appendingPathComponent("cert.pem")
        try Data("PRIVATE KEY".utf8).write(to: pemFile)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: pemFile) == nil)

        let symlinkToEnv = docsDir.appendingPathComponent("trick.calc.md")
        try FileManager.default.createSymbolicLink(at: symlinkToEnv, withDestinationURL: envFile)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: symlinkToEnv) == nil)

        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: URL(fileURLWithPath: "/etc/hosts")) == nil)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: docsDir) == nil)

        let oversizedFile = docsDir.appendingPathComponent("huge.calc.md")
        try Data(repeating: 0x41, count: PluginBridgeHandler.maxOpenFileBytes + 16).write(to: oversizedFile)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: oversizedFile) == nil)

        let binaryFile = docsDir.appendingPathComponent("binary.calc.md")
        try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: binaryFile)
        #expect(PluginBridgeHandler.makeOpenedFilePayload(for: binaryFile) == nil)

        // 3) Bridge: getOpenedFile 初始为空；未授权 overwrite 被拒；宿主打开后授权原地覆写成功
        let hostContext = MockPluginHostContext()
        hostContext.activeDir = docsDir
        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/com.gotoo.calculator", isDirectory: true)
        )

        let bootstrapJS = bridge.makeBootstrapScriptSource()
        #expect(bootstrapJS.contains("openFile:"))
        #expect(bootstrapJS.contains("onOpenFile:"))
        #expect(bootstrapJS.contains("getOpenedFile:"))
        #expect(bootstrapJS.contains("lastOpenedFile"))

        let initialOpened = try await bridge.handleRequest(method: "workspace.getOpenedFile", params: [:]).get()
        #expect(initialOpened["file"] is NSNull)

        let unauthorizedTarget = docsDir.appendingPathComponent("unopened.calc.md")
        try Data("original content".utf8).write(to: unauthorizedTarget)
        let deniedOverwrite = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "unopened.calc.md",
                "content": "hacked",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        )
        if case .failure(let err) = deniedOverwrite {
            #expect(err.code == "overwrite_not_authorized")
        } else {
            Issue.record("Expected overwrite_not_authorized for unopened file")
        }
        #expect(try String(contentsOf: unauthorizedTarget, encoding: .utf8) == "original content")

        // 宿主登记打开 calcFile 后，getOpenedFile 返回内容且 overwrite 放行原地更新（不产生 (2) 副本）
        let canonicalCalc = try #require(PrivacyGuard.canonicalFileURL(calcFile))
        bridge.registerHostOpenedFile(canonicalURL: canonicalCalc, payload: payload)
        let openedAfterRegister = try await bridge.handleRequest(method: "workspace.getOpenedFile", params: [:]).get()
        let openedDict = try #require(openedAfterRegister["file"] as? [String: Any])
        #expect((openedDict["fileName"] as? String) == "伯虎十二月.calc.md")

        let overwriteRes = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "伯虎十二月.calc.md",
                "content": "# 伯虎十二月\n955\n",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((overwriteRes["saved"] as? Bool) == true)
        #expect((overwriteRes["overwritten"] as? Bool) == true)
        #expect((overwriteRes["renamedFromConflict"] as? Bool) == false)
        #expect((overwriteRes["revealed"] as? Bool) == false)
        #expect((overwriteRes["fileName"] as? String) == "伯虎十二月.calc.md")
        #expect(try String(contentsOf: calcFile, encoding: .utf8) == "# 伯虎十二月\n955\n")
        #expect(!FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("伯虎十二月 (2).calc.md").path))
        #expect((bridge.currentOpenedFilePayload()?["content"] as? String) == "# 伯虎十二月\n955\n")

        // 4) 复合后缀 .calc.md 冲突递增 -> `伯虎十二月 (2).calc.md`，且新建后自动获得原地覆写授权
        let renameRes = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "伯虎十二月.calc.md",
                "content": "# 第二份\n100\n",
                "conflictPolicy": "rename",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((renameRes["fileName"] as? String) == "伯虎十二月 (2).calc.md")
        #expect((renameRes["renamedFromConflict"] as? Bool) == true)
        #expect((renameRes["overwritten"] as? Bool) == false)

        let overwriteCreated = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "伯虎十二月 (2).calc.md",
                "content": "# 第二份更新\n200\n",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        ).get()
        #expect((overwriteCreated["overwritten"] as? Bool) == true)
        #expect((overwriteCreated["fileName"] as? String) == "伯虎十二月 (2).calc.md")
        #expect(try String(contentsOf: docsDir.appendingPathComponent("伯虎十二月 (2).calc.md"), encoding: .utf8) == "# 第二份更新\n200\n")

        // 5) PluginWebViewHost.deliverOpenedFile 冷启动缓存待补发载荷并拦截敏感文件
        let host = PluginWebViewHost(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/host-test", isDirectory: true),
            frame: NSRect(x: 0, y: 0, width: 300, height: 500)
        )
        defer { host.teardown() }

        #expect(host.deliverOpenedFile(at: envFile) == false)
        #expect(host.deliverOpenedFile(at: calcFile) == true)
        #expect(host.hasPendingOpenedFileForTesting == true)
        #expect((host.bridgeHandler.currentOpenedFilePayload()?["fileName"] as? String) == "伯虎十二月.calc.md")
    }

    // MARK: - 10. 内置灵算计算器 fileAssociations 与真实 WKWebView 端到端闭环

    @MainActor
    @Test("Built-in calculator registers .calc.md association and completes real WKWebView cold-start open, edit, in-place save, and overwrite guard")
    func builtInCalculatorFileAssociationAndRealWebViewEndToEnd() async throws {
        _ = NSApplication.shared

        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-calc-e2e")
        let fm = FileManager.default

        defer {
            state.updateSettings { $0.pluginSystem = origPluginSettings }
            PluginManager.shared.reloadAll()
            try? fm.removeItem(at: workspace)
        }

        // 1) 验证真实内置 com.gotoo.calculator 零诊断加载且仅关联 .calc.md（不误匹配普通 .md）
        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
            $0.pluginSystem.developerModeEnabled = false
            $0.pluginSystem.localDevPluginPaths = []
        }
        PluginManager.shared.reloadAll()

        let builtInDiagnostics = PluginManager.shared.diagnostics.filter { $0.source == .builtIn }
        #expect(builtInDiagnostics.isEmpty, "Unexpected built-in plugin diagnostics: \(builtInDiagnostics)")

        let calcPlugin = try #require(PluginManager.shared.plugin(id: "com.gotoo.calculator"))
        #expect(calcPlugin.source == .builtIn)
        #expect(calcPlugin.manifest.fileAssociations.contains { $0.suffixes.contains(".calc.md") && $0.autoOpenOnSelect })
        #expect(
            PluginManager.shared.pluginForFile(at: URL(fileURLWithPath: "/tmp/伯虎十二月.calc.md"))?.id
                == "com.gotoo.calculator"
        )
        #expect(PluginManager.shared.pluginForFile(at: URL(fileURLWithPath: "/tmp/notes.md")) == nil)

        // 2) 准备真实磁盘 .calc.md 与同目录未打开对照文件
        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("data/com.gotoo.calculator", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let initialRaw = "伯虎十二月\n-36.78 智谱两日卡\n477.5 * 2 App Store"
        let initialMarkdown = """
            # 伯虎十二月

            > 总计：**918.22**（2 项 · 均值 459.11） · 保存于 2026-12-16 18:00

            | 行 | 表达式与说明 | 结果 |
            |---:|---|---:|
            | 1 | 伯虎十二月 |  |
            | 2 | -36.78 智谱两日卡 | -36.78 |
            | 3 | 477.5 * 2 App Store | 955 |
            | **总计** | **共 2 项有效计算** | **918.22** |

            <!-- gotoo-calculator-raw
            \(initialRaw)
            -->
            """
        let calcFile = docsDir.appendingPathComponent("伯虎十二月.calc.md")
        let unopenedFile = docsDir.appendingPathComponent("unopened.calc.md")
        try Data(initialMarkdown.utf8).write(to: calcFile)
        try Data("DO NOT OVERWRITE\n".utf8).write(to: unopenedFile)

        // 3) 冷启动创建真实 PluginWebViewHost（挂入离屏 NSWindow 驱动真实 WebContent），立即 deliverOpenedFile
        let hostContext = MockPluginHostContext()
        hostContext.activeDir = docsDir
        let host = PluginWebViewHost(
            plugin: calcPlugin,
            hostContext: hostContext,
            pluginDataDirectory: dataDir,
            theme: ResolvedTheme.resolve(preset: .classic, isDark: false),
            settings: state.settings,
            frame: NSRect(x: 0, y: 0, width: 340, height: 540)
        )
        let window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 340, height: 540),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        defer {
            host.teardown()
            window.orderOut(nil)
        }

        #expect(host.deliverOpenedFile(at: calcFile) == true)

        func evalJS(_ script: String) async throws -> Any? {
            try await host.webView.evaluateJavaScript(script)
        }

        @MainActor
        func pumpRunLoop(_ seconds: TimeInterval) {
            CFRunLoopRunInMode(.defaultMode, seconds, false)
        }

        func pumpUntil(timeout: TimeInterval = 8.0, condition: () async throws -> Bool) async throws -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                pumpRunLoop(0.02)
                if try await condition() {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return try await condition()
        }

        // 4) 等待真实 WebView 冷启动完成并无损载入算式、进入绑定文件模式
        let loadedAndBound = try await pumpUntil {
            guard
                let ready = try? await evalJS(
                    """
                    (function() {
                      const app = document.getElementById("app");
                      const ed = document.getElementById("editor");
                      const total = document.getElementById("total-value");
                      const pill = document.getElementById("file-pill");
                      return Boolean(
                        app && app.classList.contains("is-bound-file") &&
                        ed && ed.value.includes("477.5 * 2 App Store") &&
                        total && total.textContent === "918.22" &&
                        pill && !pill.hidden
                      );
                    })();
                    """
                ) as? Bool
            else {
                return false
            }
            return ready
        }
        #expect(loadedAndBound, "Real WKWebView should finish cold-start load and bind delivered .calc.md file")

        let initialState = try #require(
            try await evalJS(
                """
                ({
                  editorValue: document.getElementById("editor").value,
                  total: document.getElementById("total-value").textContent,
                  filePillName: document.getElementById("file-pill-name").textContent,
                  filePillHidden: document.getElementById("file-pill").hidden,
                  folderPillHidden: document.getElementById("folder-pill").hidden,
                  dirtyDotHidden: document.getElementById("file-dirty-dot").hidden,
                  saveBtnDirty: document.getElementById("btn-save").classList.contains("is-dirty")
                })
                """
            ) as? [String: Any]
        )
        #expect((initialState["editorValue"] as? String) == initialRaw)
        #expect((initialState["total"] as? String) == "918.22")
        #expect((initialState["filePillName"] as? String) == "伯虎十二月.calc.md")
        #expect((initialState["filePillHidden"] as? Bool) == false)
        #expect((initialState["folderPillHidden"] as? Bool) == true)
        #expect((initialState["dirtyDotHidden"] as? Bool) == true)
        #expect((initialState["saveBtnDirty"] as? Bool) == false)

        // 5) 修改算式 -> 验证总计实时更新、未保存圆点与按钮高亮出现
        let editedState = try #require(
            try await evalJS(
                """
                (function() {
                  const ed = document.getElementById("editor");
                  ed.value = ed.value + "\\n-18.22 咖啡";
                  ed.setSelectionRange(ed.value.length, ed.value.length);
                  ed.dispatchEvent(new Event("input", { bubbles: true }));
                  return {
                    total: document.getElementById("total-value").textContent,
                    dirtyDotHidden: document.getElementById("file-dirty-dot").hidden,
                    saveBtnDirty: document.getElementById("btn-save").classList.contains("is-dirty"),
                    caret: ed.selectionStart
                  };
                })();
                """
            ) as? [String: Any]
        )
        #expect((editedState["total"] as? String) == "900")
        #expect((editedState["dirtyDotHidden"] as? Bool) == false)
        #expect((editedState["saveBtnDirty"] as? Bool) == true)
        let caretBeforeSave = try #require(editedState["caret"] as? Int)

        // 6) 点击保存按钮触发 workspace.saveFile(conflictPolicy: "overwrite") -> 验证原地覆写、无 (2) 副本、未保存标记清除
        _ = try await evalJS(#"document.getElementById("btn-save").click(); true;"#)

        let savedCleanly = try await pumpUntil {
            guard
                let stateDict = try? await evalJS(
                    """
                    ({
                      dirtyDotHidden: document.getElementById("file-dirty-dot").hidden,
                      saveBtnDirty: document.getElementById("btn-save").classList.contains("is-dirty"),
                      isSaving: document.getElementById("btn-save").classList.contains("is-saving")
                    })
                    """
                ) as? [String: Any]
            else {
                return false
            }
            return (stateDict["dirtyDotHidden"] as? Bool) == true
                && (stateDict["saveBtnDirty"] as? Bool) == false
                && (stateDict["isSaving"] as? Bool) == false
        }
        #expect(savedCleanly, "In-place save should complete over WKWebView bridge and clear dirty state")

        let diskContentAfterSave = try String(contentsOf: calcFile, encoding: .utf8)
        #expect(diskContentAfterSave.contains("-18.22 咖啡"))
        #expect(diskContentAfterSave.contains("**900**"))
        #expect(diskContentAfterSave.contains("<!-- gotoo-calculator-raw\n\(initialRaw)\n-18.22 咖啡\n-->"))
        #expect(!fm.fileExists(atPath: docsDir.appendingPathComponent("伯虎十二月 (2).calc.md").path))
        let dirNames = try fm.contentsOfDirectory(atPath: docsDir.path).sorted()
        #expect(dirNames == ["unopened.calc.md", "伯虎十二月.calc.md"])
        #expect(hostContext.revealedURLs.isEmpty)

        // 7) 幂等防丢光标校验：再次推送同路径同内容不重置编辑器或光标位置
        #expect(host.deliverOpenedFile(at: calcFile) == true)
        pumpRunLoop(0.08)
        let caretAfterIdempotentPush = try await evalJS(#"document.getElementById("editor").selectionStart"#) as? Int
        #expect(caretAfterIdempotentPush == caretBeforeSave)

        // 8) 切文件未保存保护（dirtyBuffersByPath）+ 无隐藏注释块表格兜底回读
        _ = try await evalJS(
            """
            (function() {
              const ed = document.getElementById("editor");
              ed.value = ed.value + "\\n100 未保存改动";
              ed.dispatchEvent(new Event("input", { bubbles: true }));
              return true;
            })();
            """
        )
        let externalFile = docsDir.appendingPathComponent("外部账单.calc.md")
        let externalTableOnlyMarkdown = """
            # 外部账单

            | 行 | 表达式与说明 | 结果 |
            |---:|---|---:|
            | 1 | 250 + 50 交通 | 300 |
            | **总计** | **共 1 项有效计算** | **300** |
            """
        try Data(externalTableOnlyMarkdown.utf8).write(to: externalFile)
        #expect(host.deliverOpenedFile(at: externalFile) == true)

        let switchedToExternal = try await pumpUntil {
            guard let name = try? await evalJS(#"document.getElementById("file-pill-name").textContent"#) as? String,
                let total = try? await evalJS(#"document.getElementById("total-value").textContent"#) as? String,
                let dirtyHidden = try? await evalJS(#"document.getElementById("file-dirty-dot").hidden"#) as? Bool
            else {
                return false
            }
            return name == "外部账单.calc.md" && total == "300" && dirtyHidden
        }
        #expect(switchedToExternal, "Externally edited table-only .calc.md should recover cleanly")

        #expect(host.deliverOpenedFile(at: calcFile) == true)
        let restoredDirty = try await pumpUntil {
            guard let name = try? await evalJS(#"document.getElementById("file-pill-name").textContent"#) as? String,
                let total = try? await evalJS(#"document.getElementById("total-value").textContent"#) as? String,
                let dirtyHidden = try? await evalJS(#"document.getElementById("file-dirty-dot").hidden"#) as? Bool
            else {
                return false
            }
            return name == "伯虎十二月.calc.md" && total == "1000" && !dirtyHidden
        }
        #expect(restoredDirty, "Switching back should restore cached unsaved edits and dirty indicator")

        // 9) 真实 WebView 内尝试覆写同目录未打开文件 -> 被 overwrite_not_authorized 拦截且磁盘原样未改
        let unauthorizedMessage =
            try await host.webView.callAsyncJavaScript(
                """
                try {
                  await window.gotoo.workspace.saveFile({
                    directory: dirPath,
                    suggestedFileName: "unopened.calc.md",
                    content: "HACKED",
                    conflictPolicy: "overwrite",
                    revealInMiddlePane: false
                  });
                  return "UNEXPECTED_SUCCESS";
                } catch (err) {
                  return String(err && err.message ? err.message : err);
                }
                """,
                arguments: ["dirPath": docsDir.path],
                in: nil,
                contentWorld: .page
            ) as? String
        #expect(unauthorizedMessage?.contains("overwrite_not_authorized") == true, "Got: \(String(describing: unauthorizedMessage))")
        #expect(try String(contentsOf: unopenedFile, encoding: .utf8) == "DO NOT OVERWRITE\n")
    }

    // MARK: - 12. 乐观冲突检测、内容哈希、脏态通道与关闭/退出/重载守卫

    @MainActor
    @Test("PluginBridgeHandler reports contentHash, enforces optimistic file_conflict checks, refreshes opened file, and tracks dirty state")
    func bridgeContentHashConflictDetectionRefreshAndDirtyState() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-conflict-bridge-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc-plugin", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.calculator",
            permissions: ["theme.read", "storage.local", "workspace.read.metadata", "workspace.saveFile"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let calcFile = docsDir.appendingPathComponent("budget.calc.md")
        let siblingFile = docsDir.appendingPathComponent("unopened.calc.md")
        let initialContent = "# budget\n\n<!-- gotoo-calculator-raw\n100 + 200\n-->\n"
        try Data(initialContent.utf8).write(to: calcFile)
        try Data("KEEP ME\n".utf8).write(to: siblingFile)

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = docsDir
        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data", isDirectory: true)
        )

        // 1) makeOpenedFileEntry 返回 SHA-256 contentHash 与 modifiedAt
        let openedEntry = try #require(PluginBridgeHandler.makeOpenedFileEntry(for: calcFile))
        let expectedInitialHash = PluginBridgeHandler.sha256Hex(of: Data(initialContent.utf8))
        let initialHash = try #require(openedEntry.payload["contentHash"] as? String)
        let initialModifiedAt = try #require(openedEntry.payload["modifiedAt"] as? String)
        #expect(initialHash == expectedInitialHash)
        #expect(!initialModifiedAt.isEmpty)

        bridge.registerHostOpenedFile(canonicalURL: openedEntry.canonicalURL, payload: openedEntry.payload)

        // 2) 匹配 expectedContentHash + expectedModifiedAt 的覆写成功并返回新哈希与修改时间
        let v2Content = "# budget\n\n<!-- gotoo-calculator-raw\n100 + 250\n-->\n"
        let saveV2 = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "budget.calc.md",
                "content": v2Content,
                "conflictPolicy": "overwrite",
                "expectedModifiedAt": initialModifiedAt,
                "expectedContentHash": initialHash,
                "revealInMiddlePane": false,
            ]
        ).get()
        let v2Hash = try #require(saveV2["contentHash"] as? String)
        let v2ModifiedAt = try #require(saveV2["modifiedAt"] as? String)
        #expect(v2Hash == PluginBridgeHandler.sha256Hex(of: Data(v2Content.utf8)))
        #expect(v2Hash != initialHash)
        #expect(!v2ModifiedAt.isEmpty)

        // 3) 外部进程修改磁盘文件后，携带旧 expectedContentHash/expectedModifiedAt 的覆写必须返回 file_conflict 且不破坏磁盘
        let externalContent = "# budget\n\n<!-- gotoo-calculator-raw\n999 + 1\n-->\n"
        try Data(externalContent.utf8).write(to: calcFile)
        let conflictResult = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "budget.calc.md",
                "content": "LOCAL STALE OVERWRITE",
                "conflictPolicy": "overwrite",
                "expectedModifiedAt": v2ModifiedAt,
                "expectedContentHash": v2Hash,
                "revealInMiddlePane": false,
            ]
        )
        if case .failure(let err) = conflictResult {
            #expect(err.code == "file_conflict")
        } else {
            Issue.record("Expected file_conflict when disk content diverged from expectedContentHash")
        }
        #expect(try String(contentsOf: calcFile, encoding: .utf8) == externalContent)

        // 4) workspace.getOpenedFile(refresh: true) 重新读取磁盘最新内容与哈希
        let refreshedPayload = try await bridge.handleRequest(
            method: "workspace.getOpenedFile",
            params: ["refresh": true]
        ).get()
        let refreshedFile = try #require(refreshedPayload["file"] as? [String: Any])
        #expect((refreshedFile["content"] as? String) == externalContent)
        #expect((refreshedFile["contentHash"] as? String) == PluginBridgeHandler.sha256Hex(of: Data(externalContent.utf8)))

        // 5) 未授权的同目录兄弟文件即使在显式覆写模式下仍被 overwrite_not_authorized 拦截
        let unauthorized = await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "unopened.calc.md",
                "content": "BAD",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        )
        if case .failure(let err) = unauthorized {
            #expect(err.code == "overwrite_not_authorized")
        } else {
            Issue.record("Expected overwrite_not_authorized for unopened sibling file")
        }
        #expect(try String(contentsOf: siblingFile, encoding: .utf8) == "KEEP ME\n")

        // 6) workspace.setDirtyState 更新 bridge.dirtyState 并回调 onDirtyStateChanged
        var observedStates: [PluginDirtyState] = []
        bridge.onDirtyStateChanged = { observedStates.append($0) }

        _ = try await bridge.handleRequest(
            method: "workspace.setDirtyState",
            params: [
                "isDirty": true,
                "dirtyFiles": [calcFile.path],
                "activeFilePath": calcFile.path,
                "activeFileName": "budget.calc.md",
            ]
        ).get()
        #expect(bridge.dirtyState.isDirty)
        #expect(bridge.dirtyState.dirtyFiles == [calcFile.path])
        #expect(bridge.dirtyState.activeFileName == "budget.calc.md")
        #expect(observedStates.last == bridge.dirtyState)

        _ = try await bridge.handleRequest(
            method: "workspace.setDirtyState",
            params: [
                "isDirty": false,
                "dirtyFiles": [],
                "activeFilePath": calcFile.path,
                "activeFileName": "budget.calc.md",
            ]
        ).get()
        #expect(!bridge.dirtyState.isDirty)
        #expect(observedStates.count == 2)
    }

    @MainActor
    @Test("RightPanelContainerView guards dirty plugin teardown on syncPlugins and reloadActivePluginIfNeeded")
    func rightPanelDirtyGuardsForSyncAndReload() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-rightpanel-dirty-guard")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.gotoo.calculator", name: "灵算", permissions: ["theme.read"])
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let previewPanel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let terminalPanel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let container = RightPanelContainerView(
            previewPanel: previewPanel,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )
        defer {
            WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = nil
            container.teardownAllPluginHosts()
        }

        let settings = PluginSystemSettings()
        container.syncPlugins([loaded], pluginSystemSettings: settings, notifyOnFallback: false)
        #expect(container.showPlugin(id: loaded.id, notify: false))
        let host = try #require(container.activePluginWebViewHost)

        // 标记插件存在未保存绑定文件改动
        host.bridgeHandler.updateDirtyState(
            PluginDirtyState(
                isDirty: true,
                dirtyFiles: ["/tmp/budget.calc.md"],
                activeFilePath: "/tmp/budget.calc.md",
                activeFileName: "budget.calc.md"
            )
        )
        #expect(container.hasDirtyPluginHosts)
        #expect(container.dirtyPluginFileNames == ["budget.calc.md"])

        // 1) syncPlugins 停用插件时选择 Cancel -> 保留脏宿主不被销毁
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .cancel }
        container.syncPlugins([], pluginSystemSettings: settings, notifyOnFallback: false)
        await container.pendingDirtyPluginGuardTaskForTesting?.value
        #expect(container.cachedPluginHostCountForTesting == 1)
        #expect(container.hasDirtyPluginHosts)

        // 2) reloadActivePluginIfNeeded 选择 Cancel -> 不重载、保持脏态
        var discardCalled = false
        host.discardDirtyOverrideForTesting = {
            discardCalled = true
            host.bridgeHandler.updateDirtyState(PluginDirtyState())
        }
        container.reloadActivePluginIfNeeded()
        await container.pendingDirtyPluginGuardTaskForTesting?.value
        #expect(!discardCalled)
        #expect(container.hasDirtyPluginHosts)

        // 3) syncPlugins 选择 Save -> 调用 saveDirtyBoundFiles 并在成功后销毁宿主
        var saveCalled = false
        host.saveDirtyOverrideForTesting = {
            saveCalled = true
            host.bridgeHandler.updateDirtyState(PluginDirtyState())
            return .saved
        }
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .save }
        container.syncPlugins([], pluginSystemSettings: settings, notifyOnFallback: false)
        await container.pendingDirtyPluginGuardTaskForTesting?.value
        #expect(saveCalled)
        #expect(container.cachedPluginHostCountForTesting == 0)
        #expect(!container.hasDirtyPluginHosts)
    }

    @MainActor
    @Test("MainWindowController protects dirty auto-opened calculator, opens .calc.md into hidden right panel, and guards close/quit")
    func mainWindowDirtyGuardsAutoOpenOpenEntryAndAppTerminate() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-mwc-dirty-guard")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let calcFile = workspace.appendingPathComponent("travel.calc.md")
        let otherFile = workspace.appendingPathComponent("notes.txt")
        try Data("# travel\n\n<!-- gotoo-calculator-raw\n50 + 25\n-->\n".utf8).write(to: calcFile)
        try Data("plain text\n".utf8).write(to: otherFile)

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.bootstrap()
        let appDelegate = AppDelegate()
        appDelegate.setMainControllerForTesting(controller)
        defer {
            WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = nil
            appDelegate.replyToApplicationShouldTerminateOverrideForTesting = nil
            appDelegate.setMainControllerForTesting(nil)
            controller.rightPanelContainer.teardownAllPluginHosts()
            controller.close()
        }

        // 1) 右栏隐藏时通过 openEntry 打开 .calc.md -> 自动展开右栏并切到灵算插件
        controller.setRightPanelVisible(false)
        #expect(!controller.isRightPanelVisible)
        let activePaneID = try #require(controller.state.activePane?.id)
        controller.openEntry(FileEntry(url: calcFile, isDirectory: false), inPane: activePaneID)
        #expect(controller.isRightPanelVisible)
        let host = try #require(controller.rightPanelContainer.activePluginWebViewHost)

        // 2) 在已展开的检查器右栏中选中 .calc.md 自动切入灵算插件后，一旦插件变脏，清空 rightPanelAutoOpenedFromFileSelection，点击其他文件不再自动回退
        controller.setRightPanelVisible(true)
        controller.rightPanelContainer.setMode(.preview, notify: true)
        controller.handleSelectionChangedForTesting(
            paneID: activePaneID,
            entries: [FileEntry(url: calcFile, isDirectory: false)]
        )
        #expect(controller.isRightPanelVisible)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting)

        let autoHost = try #require(controller.rightPanelContainer.activePluginWebViewHost)
        autoHost.bridgeHandler.updateDirtyState(
            PluginDirtyState(
                isDirty: true,
                dirtyFiles: [calcFile.path],
                activeFilePath: calcFile.path,
                activeFileName: "travel.calc.md"
            )
        )
        #expect(!controller.rightPanelAutoOpenedFromFileSelectionForTesting)

        controller.handleSelectionChangedForTesting(
            paneID: activePaneID,
            entries: [FileEntry(url: otherFile, isDirectory: false)]
        )
        #expect(controller.isRightPanelVisible, "Dirty calculator must stay visible when another file is selected")
        #expect(controller.rightPanelContainer.mode == .plugin)
        _ = host

        // 3) windowShouldClose 在存在未保存改动时拦截关闭并尊重 Cancel
        let window = try #require(controller.window)
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .cancel }
        let immediateClose = controller.windowShouldClose(window)
        #expect(!immediateClose)
        await controller.pendingCloseConfirmationTaskForTesting?.value
        #expect(controller.hasDirtyPluginEdits)

        // 4) AppDelegate.applicationShouldTerminate 在存在未保存改动时返回 .terminateLater 并执行保存确认
        var terminateReplies: [Bool] = []
        appDelegate.replyToApplicationShouldTerminateOverrideForTesting = { terminateReplies.append($0) }
        var saveInvokedOnQuit = false
        autoHost.saveDirtyOverrideForTesting = {
            saveInvokedOnQuit = true
            autoHost.bridgeHandler.updateDirtyState(PluginDirtyState())
            return .saved
        }
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .save }

        let reply = appDelegate.applicationShouldTerminate(NSApp)
        #expect(reply == .terminateLater)
        await appDelegate.pendingTerminationTaskForTesting?.value
        #expect(saveInvokedOnQuit)
        #expect(terminateReplies == [true])

        // 5) 清理干净后再次退出立即返回 .terminateNow
        #expect(!controller.hasDirtyPluginEdits)
        #expect(appDelegate.applicationShouldTerminate(NSApp) == .terminateNow)
    }

    // MARK: - 13. Manifest Localizations & Host Locale Bridge

    @MainActor
    @Test("PluginManifest decodes optional localizations map and resolves en/zh-Hans with schemaVersion 1 compatibility")
    func pluginManifestLocalizationsResolution() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-plugin-l10n")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let entryURL = workspace.appendingPathComponent("ui/index.html")
        try FileManager.default.createDirectory(at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<!doctype html><html><body>ok</body></html>".utf8).write(to: entryURL)

        let manifestJSON = """
            {
              "schemaVersion": 1,
              "id": "com.gotoo.localized-sample",
              "name": "示例插件",
              "version": "1.0.0",
              "description": "默认中文描述",
              "kind": ["widget"],
              "slots": ["slot.rightPanel.tab"],
              "widget": {
                "entry": "ui/index.html",
                "tabTitle": "示例",
                "symbolName": "sparkles"
              },
              "fileAssociations": [
                {
                  "suffixes": [".demo.md"],
                  "autoOpenOnSelect": true,
                  "displayName": "示例文档"
                }
              ],
              "permissions": ["theme.read", "workspace.read.metadata"],
              "settingsSchema": [
                {
                  "key": "precision",
                  "title": "小数精度",
                  "type": "number",
                  "description": "保留的小数位数"
                }
              ],
              "localizations": {
                "en": {
                  "name": "Sample Plugin",
                  "description": "English plugin description",
                  "widget": {
                    "tabTitle": "Sample"
                  },
                  "fileAssociations": {
                    ".demo.md": "Sample Document"
                  },
                  "settingsSchema": {
                    "precision": {
                      "title": "Decimal Precision",
                      "description": "Number of decimal places to keep"
                    }
                  }
                },
                "zh-Hans": {
                  "name": "示例插件",
                  "description": "简体中文描述",
                  "widget": {
                    "tabTitle": "示例"
                  },
                  "fileAssociations": {
                    ".demo.md": "示例文档"
                  },
                  "settingsSchema": {
                    "precision": {
                      "title": "小数精度",
                      "description": "保留的小数位数"
                    }
                  }
                }
              }
            }
            """
        try Data(manifestJSON.utf8).write(to: workspace.appendingPathComponent("manifest.json"))

        let manifest = try PluginManifest.loadAndValidate(from: workspace).get()
        #expect(manifest.localizedName(for: "en") == "Sample Plugin")
        #expect(manifest.localizedName(for: "zh-Hans") == "示例插件")
        #expect(manifest.localizedName(for: "en-US") == "Sample Plugin")
        #expect(manifest.localizedName(for: "zh-CN") == "示例插件")
        #expect(manifest.localizedDescription(for: "en") == "English plugin description")
        #expect(manifest.localizedDescription(for: "zh-Hans") == "简体中文描述")
        #expect(manifest.resolvedTabTitle(for: "en") == "Sample")
        #expect(manifest.resolvedTabTitle(for: "zh-Hans") == "示例")

        let assoc = try #require(manifest.fileAssociations.first)
        #expect(manifest.localizedDisplayName(for: assoc, localeIdentifier: "en") == "Sample Document")
        #expect(manifest.localizedDisplayName(for: assoc, localeIdentifier: "zh-Hans") == "示例文档")

        let setting = try #require(manifest.settingsSchema.first)
        #expect(manifest.localizedSettingTitle(for: setting, localeIdentifier: "en") == "Decimal Precision")
        #expect(manifest.localizedSettingDescription(for: setting, localeIdentifier: "en") == "Number of decimal places to keep")
        #expect(manifest.localizedSettingTitle(for: setting, localeIdentifier: "zh-Hans") == "小数精度")

        // Built-in soulver-calculator manifest must resolve both en and zh-Hans
        let builtInCalc = try #require(PluginManager.shared.plugin(id: "com.gotoo.calculator"))
        #expect(builtInCalc.manifest.localizedName(for: "en") == "Soulver Calculator")
        #expect(builtInCalc.manifest.localizedName(for: "zh-Hans") == "灵算计算器")
        #expect(builtInCalc.manifest.resolvedTabTitle(for: "en") == "Calculator")
        #expect(builtInCalc.manifest.resolvedTabTitle(for: "zh-Hans") == "计算器")
    }

    @MainActor
    @Test("PluginBridgeHandler injects resolved locale and runtime locale dispatcher into bootstrap script")
    func pluginBridgeBootstrapInjectsLocale() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-plugin-locale-bridge")
        defer { try? FileManager.default.removeItem(at: workspace) }

        try Self.writePluginFixture(at: workspace, id: "com.gotoo.locale.test", name: "Locale Test")
        let manifest = try PluginManifest.loadAndValidate(from: workspace).get()
        let plugin = LoadedPlugin(manifest: manifest, rootURL: workspace, source: .localDev, isEnabled: true)
        let storageRoot = workspace.appendingPathComponent("PluginData", isDirectory: true)
        let host = MockPluginHostContext()

        let enBridge = PluginBridgeHandler(
            plugin: plugin,
            hostContext: host,
            pluginDataDirectory: storageRoot,
            locale: "en"
        )
        let enScript = enBridge.makeBootstrapScriptSource()
        #expect(enScript.contains(#"let currentLocale = "en";"#))
        #expect(enScript.contains("root.lang = resolved;"))
        #expect(enScript.contains("get locale() {"))
        #expect(enScript.contains("return currentLocale;"))
        #expect(enScript.contains("gotoo-locale"))
        #expect(enScript.contains("i18n: Object.freeze"))

        let zhBridge = PluginBridgeHandler(
            plugin: plugin,
            hostContext: host,
            pluginDataDirectory: storageRoot,
            locale: "zh-Hans-CN"
        )
        #expect(zhBridge.localeIdentifier == "zh-Hans")
        let zhScript = zhBridge.makeBootstrapScriptSource()
        #expect(zhScript.contains(#"let currentLocale = "zh-Hans";"#))

        zhBridge.updateLocale("en-US")
        #expect(zhBridge.localeIdentifier == "en")
    }

    @MainActor
    @Test("Opened file access, fileAssociations validation, and file routing require workspace.read.metadata permission")
    func openedFileAccessRequiresWorkspacePermission() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-openfile-perm-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let sampleFile = docsDir.appendingPathComponent("workspace-notes.calc.md")
        try Data("# Workspace Notes\n42 * 2\n".utf8).write(to: sampleFile)
        let canonicalSample = try #require(PrivacyGuard.canonicalFileURL(sampleFile))
        let entry = try #require(PluginBridgeHandler.makeOpenedFileEntry(for: sampleFile))

        // 1) Manifest declaring fileAssociations with permissions: [] fails validation
        let emptyPermAssocDir = workspace.appendingPathComponent("empty-perm-assoc", isDirectory: true)
        try Self.writePluginFixture(
            at: emptyPermAssocDir,
            id: "com.gotoo.unauthorized.assoc",
            name: "Unauthorized Assoc",
            permissions: [],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )
        if case .failure(.invalidSlotConfiguration) = PluginManifest.loadAndValidate(from: emptyPermAssocDir) {
            // expected
        } else {
            Issue.record("Expected invalidSlotConfiguration when fileAssociations lacks workspace.read.metadata")
        }

        // 2) Valid plugin with permissions: [] (no fileAssociations) is rejected by bridge, WebView host, and RightPanelContainerView
        let sandboxDir = workspace.appendingPathComponent("sandbox-only", isDirectory: true)
        try Self.writePluginFixture(
            at: sandboxDir,
            id: "com.gotoo.sandbox.only",
            name: "Sandbox Only",
            permissions: []
        )
        let sandboxManifest = try PluginManifest.loadAndValidate(from: sandboxDir).get()
        let sandboxPlugin = LoadedPlugin(manifest: sandboxManifest, rootURL: sandboxDir, source: .installed, isEnabled: true)

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = docsDir
        let bridge = PluginBridgeHandler(
            plugin: sandboxPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/sandbox", isDirectory: true)
        )

        let bootstrapJS = bridge.makeBootstrapScriptSource()
        #expect(bootstrapJS.contains("const CAN_READ_WORKSPACE = false;"))
        #expect(bootstrapJS.contains("if (!CAN_READ_WORKSPACE) { return; }"))
        #expect(bootstrapJS.contains("if (!CAN_READ_WORKSPACE || typeof cb !== \"function\")"))

        let getOpenedResult = await bridge.handleRequest(method: "workspace.getOpenedFile", params: [:])
        if case .failure(let err) = getOpenedResult {
            #expect(err.code == "permission_denied")
        } else {
            Issue.record("Expected permission_denied from workspace.getOpenedFile without workspace.read.metadata")
        }

        bridge.registerHostOpenedFile(canonicalURL: canonicalSample, payload: entry.payload)
        #expect(bridge.currentOpenedFilePayload() == nil)
        #expect(bridge.refreshOpenedFilePayloadFromDisk() == nil)

        // Ensure registerHostOpenedFile does not grant overwrite authorization when workspace.read.metadata is absent
        let saveOnlyDir = workspace.appendingPathComponent("save-only", isDirectory: true)
        try Self.writePluginFixture(
            at: saveOnlyDir,
            id: "com.gotoo.save.only",
            name: "Save Only",
            permissions: ["workspace.saveFile"]
        )
        let saveOnlyManifest = try PluginManifest.loadAndValidate(from: saveOnlyDir).get()
        let saveOnlyPlugin = LoadedPlugin(manifest: saveOnlyManifest, rootURL: saveOnlyDir, source: .installed, isEnabled: true)
        var saveOnlySettings = UserSettings()
        saveOnlySettings.pluginSystem.setApprovedPermissions([.workspaceSaveFile], for: saveOnlyPlugin.id)
        let saveOnlyBridge = PluginBridgeHandler(
            plugin: saveOnlyPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/saveonly", isDirectory: true),
            settings: saveOnlySettings
        )
        saveOnlyBridge.registerHostOpenedFile(canonicalURL: canonicalSample, payload: entry.payload)
        #expect(saveOnlyBridge.currentOpenedFilePayload() == nil)
        let deniedOverwrite = await saveOnlyBridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "workspace-notes.calc.md",
                "content": "overwritten",
                "conflictPolicy": "overwrite",
                "revealInMiddlePane": false,
            ]
        )
        if case .failure(let err) = deniedOverwrite {
            #expect(err.code == "overwrite_not_authorized")
        } else {
            Issue.record("Expected overwrite_not_authorized when registerHostOpenedFile is rejected")
        }
        #expect(try String(contentsOf: sampleFile, encoding: .utf8) == "# Workspace Notes\n42 * 2\n")

        // 3) PluginWebViewHost rejects deliverOpenedFile and deliverOpenedFileEntry without buffering
        let webHost = PluginWebViewHost(
            plugin: sandboxPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/webhost", isDirectory: true),
            frame: NSRect(x: 0, y: 0, width: 300, height: 500)
        )
        defer { webHost.teardown() }

        #expect(webHost.deliverOpenedFile(at: sampleFile) == false)
        #expect(webHost.deliverOpenedFileEntry(entry) == false)
        #expect(webHost.hasPendingOpenedFileForTesting == false)
        #expect(webHost.bridgeHandler.currentOpenedFilePayload() == nil)

        // 4) RightPanelContainerView.openFileInPlugin rejects unauthorized plugin without creating a host
        let previewPanel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let terminalPanel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let container = RightPanelContainerView(
            previewPanel: previewPanel,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )
        defer { container.teardownAllPluginHosts() }

        container.syncPlugins([sandboxPlugin], pluginSystemSettings: PluginSystemSettings(), notifyOnFallback: false)
        #expect(container.openFileInPlugin(at: sampleFile, pluginID: sandboxPlugin.id) == false)
        #expect(container.cachedPluginHostCountForTesting == 0)

        // 4b) Installed plugin declaring workspace.read.metadata still requires user approval before receiving opened files
        let unapprovedDir = workspace.appendingPathComponent("unapproved-reader", isDirectory: true)
        try Self.writePluginFixture(
            at: unapprovedDir,
            id: "com.example.unapproved.reader",
            name: "Unapproved Reader",
            permissions: ["workspace.read.metadata"]
        )
        let unapprovedManifest = try PluginManifest.loadAndValidate(from: unapprovedDir).get()
        let unapprovedPlugin = LoadedPlugin(manifest: unapprovedManifest, rootURL: unapprovedDir, source: .installed, isEnabled: true)
        let unapprovedHost = PluginWebViewHost(
            plugin: unapprovedPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/unapproved", isDirectory: true),
            frame: NSRect(x: 0, y: 0, width: 300, height: 500)
        )
        defer { unapprovedHost.teardown() }
        #expect(unapprovedHost.deliverOpenedFile(at: sampleFile) == false)
        #expect(unapprovedHost.bridgeHandler.currentOpenedFilePayload() == nil)
        container.syncPlugins([unapprovedPlugin], pluginSystemSettings: PluginSystemSettings(enabled: true), notifyOnFallback: false)
        #expect(container.openFileInPlugin(at: sampleFile, pluginID: unapprovedPlugin.id) == false)
        #expect(container.cachedPluginHostCountForTesting == 0)

        var approvedSettings = PluginSystemSettings(enabled: true)
        approvedSettings.setApprovedPermissions([.workspaceReadMetadata], for: unapprovedPlugin.id)
        container.syncPlugins([unapprovedPlugin], pluginSystemSettings: approvedSettings, notifyOnFallback: false)
        #expect(container.openFileInPlugin(at: sampleFile, pluginID: unapprovedPlugin.id) == true)
        #expect(container.cachedPluginHostCountForTesting == 1)

        // 5) PluginManager.pluginForFile skips unauthorized plugins (both via reloadAll and in-memory defense-in-depth)
        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        try Self.writePluginFixture(
            at: installedDir.appendingPathComponent("com.gotoo.unauthorized.assoc"),
            id: "com.gotoo.unauthorized.assoc",
            name: "Unauthorized Assoc",
            permissions: [],
            fileAssociations: [["suffixes": [".calc.md"], "autoOpenOnSelect": true]]
        )
        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )
        manager.reloadAll()
        #expect(manager.pluginForFile(at: sampleFile) == nil)
        #expect(!manager.diagnostics.isEmpty)

        let inMemoryUnauthorizedManifest = PluginManifest(
            id: "com.gotoo.inmemory.unauth",
            name: "In-Memory Unauthorized",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: PluginWidgetConfig(entry: "ui/index.html"),
            permissions: [],
            fileAssociations: [PluginFileAssociation(suffixes: [".calc.md"], autoOpenOnSelect: true)]
        )
        let inMemoryUnauthorized = LoadedPlugin(
            manifest: inMemoryUnauthorizedManifest,
            rootURL: sandboxDir,
            source: .localDev,
            isEnabled: true
        )
        manager.setPluginsForTesting([inMemoryUnauthorized])
        #expect(manager.pluginForFile(at: sampleFile, requireAutoOpen: true) == nil)
        #expect(manager.pluginForFile(at: sampleFile, requireAutoOpen: false) == nil)
    }

    // MARK: - 14. Visibility-Gated Selection Broadcast & Reveal Catch-Up Sync

    @MainActor
    @Test("RightPanelContainerView gates selection broadcast to visible active plugin host and syncs on reveal")
    func rightPanelGatesSelectionBroadcastByVisibilityAndSyncsOnReveal() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-selection-gate")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let dirA = workspace.appendingPathComponent("folder-a", isDirectory: true)
        let dirB = workspace.appendingPathComponent("folder-b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let safeDoc = dirA.appendingPathComponent("report.txt")
        let envFile = dirA.appendingPathComponent(".env")
        let secondDoc = dirB.appendingPathComponent("notes.md")
        try Data("hello".utf8).write(to: safeDoc)
        try Data("SECRET=1".utf8).write(to: envFile)
        try Data("# notes".utf8).write(to: secondDoc)

        let bulkEntries: [FileEntry] = (0..<1_000).map { index in
            FileEntry(
                url: dirA.appendingPathComponent("item-\(index).txt"),
                isDirectory: false
            )
        }

        let pluginSpecs: [(id: String, name: String)] = [
            ("com.gotoo.gate.alpha", "Alpha"),
            ("com.gotoo.gate.beta", "Beta"),
            ("com.gotoo.gate.gamma", "Gamma"),
        ]
        var loadedPlugins: [LoadedPlugin] = []
        for spec in pluginSpecs {
            let pluginDir = workspace.appendingPathComponent(spec.id, isDirectory: true)
            try Self.writePluginFixture(
                at: pluginDir,
                id: spec.id,
                name: spec.name,
                permissions: ["theme.read", "workspace.read.metadata"]
            )
            let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
            loadedPlugins.append(LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .localDev, isEnabled: true))
        }

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = dirA
        hostContext.selectedEntries = [FileEntry(url: safeDoc, isDirectory: false)]

        let previewPanel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let terminalPanel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let container = RightPanelContainerView(
            previewPanel: previewPanel,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )
        container.pluginHostContext = hostContext
        defer { container.teardownAllPluginHosts() }

        container.syncPlugins(loadedPlugins, pluginSystemSettings: PluginSystemSettings(), notifyOnFallback: false)
        for plugin in loadedPlugins {
            #expect(container.showPlugin(id: plugin.id, notify: false))
        }
        #expect(container.cachedPluginHostCountForTesting == 3)

        let hostAlpha = try #require(container.cachedPluginHostForTesting(id: "com.gotoo.gate.alpha"))
        let hostBeta = try #require(container.cachedPluginHostForTesting(id: "com.gotoo.gate.beta"))
        let hostGamma = try #require(container.cachedPluginHostForTesting(id: "com.gotoo.gate.gamma"))
        let allHosts = [hostAlpha, hostBeta, hostGamma]

        var payloadBuildCounts: [String: Int] = [:]
        var entriesProcessedCounts: [String: Int] = [:]
        var dispatchedScripts: [String: [String]] = [:]

        for host in allHosts {
            let pluginID = host.plugin.id
            host.selectionPayloadBuilderForTesting = { activeDir, selectedEntries in
                payloadBuildCounts[pluginID, default: 0] += 1
                entriesProcessedCounts[pluginID, default: 0] += selectedEntries.count
                return PluginBridgeHandler.makeSelectionPayload(
                    activeDirectory: activeDir,
                    selectedEntries: selectedEntries
                )
            }
            host.onSelectionJavaScriptDispatchedForTesting = { js in
                dispatchedScripts[pluginID, default: []].append(js)
            }
            host.markInitialLoadFinishedForTesting()
        }

        func resetInstrumentation() {
            payloadBuildCounts.removeAll()
            entriesProcessedCounts.removeAll()
            dispatchedScripts.removeAll()
        }

        func totalPayloadBuilds() -> Int {
            payloadBuildCounts.values.reduce(0, +)
        }

        func totalEntriesProcessed() -> Int {
            entriesProcessedCounts.values.reduce(0, +)
        }

        func totalJSDispatches() -> Int {
            dispatchedScripts.values.reduce(0) { $0 + $1.count }
        }

        // 1) .preview mode: O(0) payload builds, O(0) entries processed, zero JS dispatches
        container.setMode(.preview, notify: false)
        resetInstrumentation()
        container.notifyWorkspaceSelectionChanged(activeDirectory: dirA, selectedEntries: bulkEntries)
        #expect(totalPayloadBuilds() == 0)
        #expect(totalEntriesProcessed() == 0)
        #expect(totalJSDispatches() == 0)
        for host in allHosts {
            #expect(!host.isPanelVisibleForTesting)
            #expect(host.needsSelectionSyncOnRevealForTesting)
        }

        // 2) .terminal mode: zero payload builds and zero JS dispatches
        container.setMode(.terminal, notify: false)
        container.notifyWorkspaceSelectionChanged(activeDirectory: dirA, selectedEntries: bulkEntries)
        #expect(totalPayloadBuilds() == 0)
        #expect(totalEntriesProcessed() == 0)
        #expect(totalJSDispatches() == 0)

        // 3) .plugin mode while container is hidden (setContainerVisible(false) and isHidden = true)
        container.setContainerVisible(false)
        #expect(container.showPlugin(id: hostAlpha.plugin.id, notify: false))
        #expect(!hostAlpha.isPanelVisibleForTesting)
        container.notifyWorkspaceSelectionChanged(activeDirectory: dirA, selectedEntries: bulkEntries)
        #expect(totalPayloadBuilds() == 0)
        #expect(totalEntriesProcessed() == 0)
        #expect(totalJSDispatches() == 0)

        container.isHidden = true
        container.setContainerVisible(true)
        #expect(!hostAlpha.isPanelVisibleForTesting)
        container.notifyWorkspaceSelectionChanged(activeDirectory: dirA, selectedEntries: bulkEntries)
        #expect(totalPayloadBuilds() == 0)
        #expect(totalEntriesProcessed() == 0)
        #expect(totalJSDispatches() == 0)

        // 4) Reveal container -> active host Alpha pulls latest PluginHostContext and sends one catch-up payload
        hostContext.activeDir = dirA
        hostContext.selectedEntries = [
            FileEntry(url: safeDoc, isDirectory: false),
            FileEntry(url: envFile, isDirectory: false),
        ]
        container.isHidden = false
        #expect(hostAlpha.isPanelVisibleForTesting)
        #expect(!hostAlpha.needsSelectionSyncOnRevealForTesting)
        #expect(payloadBuildCounts[hostAlpha.plugin.id] == 1)
        #expect(dispatchedScripts[hostAlpha.plugin.id]?.count == 1)
        #expect(payloadBuildCounts[hostBeta.plugin.id, default: 0] == 0)
        #expect(payloadBuildCounts[hostGamma.plugin.id, default: 0] == 0)
        #expect(hostBeta.needsSelectionSyncOnRevealForTesting)
        #expect(hostGamma.needsSelectionSyncOnRevealForTesting)

        let alphaRevealJS = try #require(dispatchedScripts[hostAlpha.plugin.id]?.first)
        #expect(alphaRevealJS.contains("window.__gotooHostDispatch.selection("))
        #expect(alphaRevealJS.contains("report.txt"))
        #expect(!alphaRevealJS.contains(".env"))

        // 5) Visible .plugin mode with 3 cached hosts and 1,000 selected entries -> O(S) instead of O(P * S)
        resetInstrumentation()
        container.notifyWorkspaceSelectionChanged(activeDirectory: dirA, selectedEntries: bulkEntries)
        #expect(totalPayloadBuilds() == 1)
        #expect(payloadBuildCounts[hostAlpha.plugin.id] == 1)
        #expect(payloadBuildCounts[hostBeta.plugin.id, default: 0] == 0)
        #expect(payloadBuildCounts[hostGamma.plugin.id, default: 0] == 0)
        #expect(totalEntriesProcessed() == 1_000)
        #expect(totalJSDispatches() == 1)
        #expect(hostBeta.needsSelectionSyncOnRevealForTesting)
        #expect(hostGamma.needsSelectionSyncOnRevealForTesting)

        // 6) Switch from Alpha to cached Beta -> Beta delivers one catch-up payload reflecting latest hostContext
        hostContext.activeDir = dirB
        hostContext.selectedEntries = [FileEntry(url: secondDoc, isDirectory: false)]
        resetInstrumentation()
        #expect(container.showPlugin(id: hostBeta.plugin.id, notify: false))
        #expect(payloadBuildCounts[hostBeta.plugin.id] == 1)
        #expect(dispatchedScripts[hostBeta.plugin.id]?.count == 1)
        #expect(payloadBuildCounts[hostAlpha.plugin.id, default: 0] == 0)
        #expect(payloadBuildCounts[hostGamma.plugin.id, default: 0] == 0)
        #expect(!hostBeta.needsSelectionSyncOnRevealForTesting)

        let betaRevealJS = try #require(dispatchedScripts[hostBeta.plugin.id]?.first)
        #expect(betaRevealJS.contains("folder-b"))
        #expect(betaRevealJS.contains("notes.md"))

        // 7) Toggling visibility without intervening selection/directory change emits zero duplicate events
        resetInstrumentation()
        container.setMode(.preview, notify: false)
        #expect(container.showPlugin(id: hostBeta.plugin.id, notify: false))
        container.setContainerVisible(false)
        container.setContainerVisible(true)
        #expect(totalPayloadBuilds() == 0)
        #expect(totalJSDispatches() == 0)

        // 8) Pull requests (workspace.getActiveDirectory / workspace.getActiveSelection) remain functional while hidden
        container.setMode(.preview, notify: false)
        #expect(!hostBeta.isPanelVisibleForTesting)
        let dirResult = try await hostBeta.bridgeHandler.handleRequest(
            method: "workspace.getActiveDirectory",
            params: [:]
        ).get()
        let canonicalDirB = try #require(PrivacyGuard.canonicalFileURL(dirB))
        #expect(dirResult["path"] as? String == canonicalDirB.path)

        let selectionResult = try await hostBeta.bridgeHandler.handleRequest(
            method: "workspace.getActiveSelection",
            params: [:]
        ).get()
        let selectedFiles = try #require(selectionResult["selectedFiles"] as? [[String: Any]])
        #expect(selectedFiles.count == 1)
        #expect(selectedFiles.first?["name"] as? String == "notes.md")
    }

    @MainActor
    @Test("PluginWebViewHost gates selection before initial load, when hidden, and without workspaceReadMetadata")
    func pluginWebViewHostGatesSelectionBeforeInitialLoadAndWithoutPermission() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-host-selection-gate")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let sampleFile = workspace.appendingPathComponent("draft.md")
        try Data("draft".utf8).write(to: sampleFile)

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = workspace
        hostContext.selectedEntries = [FileEntry(url: sampleFile, isDirectory: false)]

        // 1) Host with workspace.read.metadata: skips before initial load, then catches up once on didFinish
        let permittedDir = workspace.appendingPathComponent("permitted", isDirectory: true)
        try Self.writePluginFixture(
            at: permittedDir,
            id: "com.gotoo.gate.permitted",
            name: "Permitted",
            permissions: ["theme.read", "workspace.read.metadata"]
        )
        let permittedManifest = try PluginManifest.loadAndValidate(from: permittedDir).get()
        let permittedPlugin = LoadedPlugin(manifest: permittedManifest, rootURL: permittedDir, source: .localDev, isEnabled: true)
        let permittedHost = PluginWebViewHost(
            plugin: permittedPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data-permitted", isDirectory: true),
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )
        defer { permittedHost.teardown() }

        var permittedBuilds = 0
        var permittedDispatches: [String] = []
        permittedHost.selectionPayloadBuilderForTesting = { activeDir, selectedEntries in
            permittedBuilds += 1
            return PluginBridgeHandler.makeSelectionPayload(activeDirectory: activeDir, selectedEntries: selectedEntries)
        }
        permittedHost.onSelectionJavaScriptDispatchedForTesting = { js in
            permittedDispatches.append(js)
        }

        // Before initial load completes: skipped, marked stale
        permittedHost.notifyWorkspaceSelectionChanged(activeDirectory: workspace, selectedEntries: hostContext.selectedEntries)
        #expect(permittedBuilds == 0)
        #expect(permittedDispatches.isEmpty)
        #expect(permittedHost.needsSelectionSyncOnRevealForTesting)

        // Initial load finishes while visible -> flushes one catch-up payload
        permittedHost.markInitialLoadFinishedForTesting()
        #expect(permittedBuilds == 1)
        #expect(permittedDispatches.count == 1)
        #expect(!permittedHost.needsSelectionSyncOnRevealForTesting)
        #expect(permittedDispatches.first?.contains("draft.md") == true)

        // Direct call while hidden -> skipped, then flushed once on reveal
        permittedHost.setPanelVisible(false)
        permittedHost.notifyWorkspaceSelectionChanged(activeDirectory: workspace, selectedEntries: hostContext.selectedEntries)
        #expect(permittedBuilds == 1)
        #expect(permittedDispatches.count == 1)
        #expect(permittedHost.needsSelectionSyncOnRevealForTesting)

        permittedHost.setPanelVisible(true)
        #expect(permittedBuilds == 2)
        #expect(permittedDispatches.count == 2)
        #expect(!permittedHost.needsSelectionSyncOnRevealForTesting)

        // 2) Host without workspace.read.metadata: never builds payload or dispatches JS
        let restrictedDir = workspace.appendingPathComponent("restricted", isDirectory: true)
        try Self.writePluginFixture(
            at: restrictedDir,
            id: "com.gotoo.gate.restricted",
            name: "Restricted",
            permissions: ["theme.read"]
        )
        let restrictedManifest = try PluginManifest.loadAndValidate(from: restrictedDir).get()
        let restrictedPlugin = LoadedPlugin(manifest: restrictedManifest, rootURL: restrictedDir, source: .localDev, isEnabled: true)
        let restrictedHost = PluginWebViewHost(
            plugin: restrictedPlugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data-restricted", isDirectory: true),
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )
        defer { restrictedHost.teardown() }

        var restrictedBuilds = 0
        var restrictedDispatches = 0
        restrictedHost.selectionPayloadBuilderForTesting = { activeDir, selectedEntries in
            restrictedBuilds += 1
            return PluginBridgeHandler.makeSelectionPayload(activeDirectory: activeDir, selectedEntries: selectedEntries)
        }
        restrictedHost.onSelectionJavaScriptDispatchedForTesting = { _ in
            restrictedDispatches += 1
        }

        restrictedHost.markWorkspaceSelectionNeedsSync()
        restrictedHost.notifyWorkspaceSelectionChanged(activeDirectory: workspace, selectedEntries: hostContext.selectedEntries)
        restrictedHost.markInitialLoadFinishedForTesting()
        restrictedHost.setPanelVisible(false)
        restrictedHost.setPanelVisible(true)
        #expect(!restrictedHost.needsSelectionSyncOnRevealForTesting)
        #expect(restrictedBuilds == 0)
        #expect(restrictedDispatches == 0)
    }

    // MARK: - 15. Async Plugin I/O, Canonical Containment, In-Memory Toggles & Main-Thread Benchmarks

    @Test("PluginManifest.isCanonicalPath enforces prefix boundaries and verifyDirectoryContainment rejects symlink escapes")
    func canonicalPathContainmentAndSymlinkEscapeParity() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-canonical-containment")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let rootA = URL(fileURLWithPath: "/private/tmp/plugin-root")
        let insideA = URL(fileURLWithPath: "/private/tmp/plugin-root/ui/index.html")
        let siblingPrefixCollision = URL(fileURLWithPath: "/private/tmp/plugin-root2/ui/index.html")
        let outside = URL(fileURLWithPath: "/etc/hosts")

        #expect(PluginManifest.isCanonicalPath(rootA, containedWithinCanonicalRoot: rootA))
        #expect(PluginManifest.isCanonicalPath(insideA, containedWithinCanonicalRoot: rootA))
        #expect(!PluginManifest.isCanonicalPath(siblingPrefixCollision, containedWithinCanonicalRoot: rootA))
        #expect(!PluginManifest.isCanonicalPath(outside, containedWithinCanonicalRoot: rootA))
        #expect(PluginManifest.isCanonicalPath(outside, containedWithinCanonicalRoot: URL(fileURLWithPath: "/")))
        #expect(!PluginManifest.isCanonicalPath(URL(string: "https://example.com/a")!, containedWithinCanonicalRoot: rootA))

        let safeDir = workspace.appendingPathComponent("safe-plugin", isDirectory: true)
        try Self.writePluginFixture(at: safeDir, id: "com.gotoo.safe")
        try FileManager.default.createSymbolicLink(
            at: safeDir.appendingPathComponent("ui/internal-link.html"),
            withDestinationURL: safeDir.appendingPathComponent("ui/index.html")
        )
        if case .failure(let err) = PluginManager.verifyDirectoryContainment(rootURL: safeDir) {
            Issue.record("Expected internal symlink inside plugin root to pass, got \(err)")
        }

        let escapeDir = workspace.appendingPathComponent("escape-plugin", isDirectory: true)
        try Self.writePluginFixture(at: escapeDir, id: "com.gotoo.escape")
        try FileManager.default.createSymbolicLink(
            at: escapeDir.appendingPathComponent("ui/escape.txt"),
            withDestinationURL: URL(fileURLWithPath: "/etc/hosts")
        )
        if case .failure(.symlinkEscape) = PluginManager.verifyDirectoryContainment(rootURL: escapeDir) {
            // expected
        } else {
            Issue.record("Expected symlinkEscape for symlink pointing outside plugin root")
        }

        let brokenDir = workspace.appendingPathComponent("broken-plugin", isDirectory: true)
        try Self.writePluginFixture(at: brokenDir, id: "com.gotoo.broken")
        try FileManager.default.createSymbolicLink(
            at: brokenDir.appendingPathComponent("ui/dangling.txt"),
            withDestinationURL: brokenDir.appendingPathComponent("ui/does-not-exist.txt")
        )
        if case .failure(.symlinkEscape) = PluginManager.verifyDirectoryContainment(rootURL: brokenDir) {
            // expected
        } else {
            Issue.record("Expected symlinkEscape for dangling symlink")
        }
    }

    @MainActor
    @Test("setPluginSystemEnabled and setPluginEnabled mutate state in memory without disk rescans")
    func togglePluginEnablementMutatesInMemoryWithoutDiskScan() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-inmemory-toggle")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        let pluginDir = installedDir.appendingPathComponent("com.example.memtoggle", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.example.memtoggle", name: "Mem Toggle")

        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        var observerCount = 0
        let token = manager.observe {
            observerCount += 1
        }
        defer { manager.removeObserver(token) }

        await manager.reloadAllAsync()
        let generationAfterLoad = manager.reloadGeneration
        #expect(generationAfterLoad == 1)
        #expect(observerCount == 1)
        #expect(manager.enabledPlugins.map(\.id) == ["com.example.memtoggle"])

        // Delete the plugin from disk to prove toggles do not rescan the filesystem.
        try FileManager.default.removeItem(at: pluginDir)

        manager.setPluginEnabled("com.example.memtoggle", enabled: false)
        #expect(manager.reloadGeneration == generationAfterLoad)
        #expect(observerCount == 2)
        #expect(manager.plugins.map(\.id) == ["com.example.memtoggle"])
        #expect(manager.enabledPlugins.isEmpty)

        manager.setPluginEnabled("com.example.memtoggle", enabled: true)
        #expect(manager.reloadGeneration == generationAfterLoad)
        #expect(observerCount == 3)
        #expect(manager.enabledPlugins.map(\.id) == ["com.example.memtoggle"])

        manager.setPluginSystemEnabled(false)
        #expect(manager.reloadGeneration == generationAfterLoad)
        #expect(observerCount == 4)
        #expect(manager.enabledPlugins.isEmpty)

        manager.setPluginSystemEnabled(true)
        #expect(manager.reloadGeneration == generationAfterLoad)
        #expect(observerCount == 5)
        #expect(manager.enabledPlugins.map(\.id) == ["com.example.memtoggle"])
    }

    @MainActor
    @Test("reloadAllAsync, installPluginAsync, and uninstallPluginAsync execute off main thread and preserve security checks")
    func asyncLifecycleReloadInstallUninstallAndStaleGuard() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-async-lifecycle")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        try Self.writePluginFixture(at: builtInDir.appendingPathComponent("calc"), id: "com.gotoo.calc", name: "Calc BuiltIn", version: "1.0.0")

        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        var observerCalls = 0
        let token = manager.observe {
            observerCalls += 1
        }
        defer { manager.removeObserver(token) }

        // Overlapping reloads: monotonic request token prevents stale results from overwriting newer state.
        let firstTask = Task { @MainActor in
            await manager.reloadAllAsync()
        }
        let secondTask = Task { @MainActor in
            await manager.reloadAllAsync()
        }
        await firstTask.value
        await secondTask.value
        #expect(manager.reloadGeneration >= 1)
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .builtIn)
        #expect(observerCalls >= 1)

        // Reserved built-in ID rejection in async install
        let hijackSourceFolder = workspace.appendingPathComponent("async-hijack.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(at: hijackSourceFolder, id: "com.gotoo.calc", name: "Calc Hijack", version: "2.0.0")
        if case .failure(.reservedPluginID("com.gotoo.calc")) = await manager.installPluginAsync(from: hijackSourceFolder) {
            // expected
        } else {
            Issue.record("Expected reservedPluginID for com.gotoo.calc in installPluginAsync")
        }

        // Async directory install
        let sourceFolder = workspace.appendingPathComponent("async-dir.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(at: sourceFolder, id: "com.example.asyncdir", name: "Async Dir", version: "2.0.0")
        let dirRes = await manager.installPluginAsync(from: sourceFolder)
        guard case .success(let installedInfo) = dirRes else {
            Issue.record("Expected async directory install to succeed, got \(dirRes)")
            return
        }
        #expect(installedInfo.pluginID == "com.example.asyncdir")
        #expect(manager.plugin(id: "com.example.asyncdir")?.source == .installed)
        #expect(manager.plugin(id: "com.example.asyncdir")?.manifest.version == "2.0.0")

        // Async ZIP install with SHA-256 verification
        let zipSourceDir = workspace.appendingPathComponent("async-zip-src", isDirectory: true)
        try Self.writePluginFixture(at: zipSourceDir, id: "com.example.asynczip", name: "Async Zip", version: "1.5.0")
        let validZip = workspace.appendingPathComponent("asynczip.gotooplugin.zip")
        try Self.createZipFromDirectory(zipSourceDir, to: validZip)
        let expectedSHA = try PluginManager.computeSHA256(of: validZip)

        if case .failure(.checksumMismatch) = await manager.installPluginAsync(from: validZip, expectedSHA256: String(repeating: "f", count: 64)) {
            // expected
        } else {
            Issue.record("Expected checksumMismatch on async ZIP install with wrong SHA-256")
        }

        let zipRes = await manager.installPluginAsync(from: validZip, expectedSHA256: expectedSHA)
        guard case .success(let zipInfo) = zipRes else {
            Issue.record("Expected async ZIP install to succeed, got \(zipRes)")
            return
        }
        #expect(zipInfo.sha256 == expectedSHA)
        #expect(manager.plugin(id: "com.example.asynczip")?.source == .installed)

        // Async Zip-Slip rejection
        let evilZip = workspace.appendingPathComponent("async-evil-slip.zip")
        try Self.createMaliciousZipSlipArchive(to: evilZip)
        if case .failure(.unsafeArchive) = await manager.installPluginAsync(from: evilZip) {
            // expected
        } else {
            Issue.record("Expected unsafeArchive for Zip-Slip payload in installPluginAsync")
        }

        // Async uninstall
        let uninstallRes = await manager.uninstallPluginAsync(id: "com.example.asynczip")
        if case .failure(let err) = uninstallRes {
            Issue.record("Expected async uninstall to succeed, got \(err)")
        }
        #expect(manager.plugin(id: "com.example.asynczip") == nil)

        // Built-in plugin cannot be uninstalled asynchronously
        #expect(manager.plugin(id: "com.gotoo.calc")?.source == .builtIn)
        if case .failure(.uninstallNotAllowed) = await manager.uninstallPluginAsync(id: "com.gotoo.calc") {
            // expected
        } else {
            Issue.record("Expected uninstallNotAllowed for built-in plugin in uninstallPluginAsync")
        }
    }

    @MainActor
    @Test("Async plugin reload, toggles, and multi-MB ZIP install keep main-thread dispatch under 2 ms")
    func asyncPluginIOBenchmarkKeepsMainThreadUnderTwoMilliseconds() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-plugin-bench")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)

        // Create a multi-hundred-file installed plugin (300 files across nested subdirectories).
        let largeInstalled = installedDir.appendingPathComponent("com.example.large", isDirectory: true)
        try Self.writePluginFixture(at: largeInstalled, id: "com.example.large", name: "Large Plugin", version: "1.0.0")
        let assetsDir = largeInstalled.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let assetPayload = Data(repeating: 0x61, count: 1024)
        for index in 0..<300 {
            let fileURL = assetsDir.appendingPathComponent("asset_\(index).txt")
            try assetPayload.write(to: fileURL)
        }

        // Create a multi-megabyte .zip plugin archive (~4 MB uncompressed payload).
        let zipSourceDir = workspace.appendingPathComponent("large-zip-src", isDirectory: true)
        try Self.writePluginFixture(at: zipSourceDir, id: "com.example.largezip", name: "Large Zip Plugin", version: "1.0.0")
        var pseudoRandom = Data(count: 4 * 1024 * 1024)
        pseudoRandom.withUnsafeMutableBytes { rawBuffer in
            guard let bytes = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            var state: UInt64 = 0x1234_5678_9abc_def0
            for idx in 0..<rawBuffer.count {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                bytes[idx] = UInt8(truncatingIfNeeded: state >> 56)
            }
        }
        try pseudoRandom.write(to: zipSourceDir.appendingPathComponent("ui/payload.bin"))
        let largeZip = workspace.appendingPathComponent("large-plugin.gotooplugin.zip")
        try Self.createZipFromDirectory(zipSourceDir, to: largeZip)
        let largeZipSHA = try PluginManager.computeSHA256(of: largeZip)

        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        // Warm up once before timing.
        await manager.reloadAllAsync()

        let clock = ContinuousClock()

        // Baseline synchronous reload duration (runs containment + manifest reads on @MainActor).
        let syncReloadDuration = clock.measure {
            manager.reloadAll()
        }

        // Async reload dispatch on @MainActor should stay well below 2 ms.
        var reloadTask: Task<Void, Never>?
        let asyncReloadDispatchDuration = clock.measure {
            reloadTask = manager.triggerReloadAllAsync()
        }
        await reloadTask?.value

        // In-memory enablement toggles must not block @MainActor with disk I/O.
        let toggleDuration = clock.measure {
            manager.setPluginEnabled("com.example.large", enabled: false)
            manager.setPluginEnabled("com.example.large", enabled: true)
            manager.setPluginSystemEnabled(false)
            manager.setPluginSystemEnabled(true)
        }

        // Async multi-MB ZIP install dispatch on @MainActor should stay well below 2 ms.
        var installTask: Task<Result<PluginInstallResult, PluginValidationError>, Never>?
        let asyncInstallDispatchDuration = clock.measure {
            installTask = Task { @MainActor in
                await manager.installPluginAsync(from: largeZip, expectedSHA256: largeZipSHA)
            }
        }
        let installResult = await installTask?.value
        if case .success(let res) = installResult {
            #expect(res.pluginID == "com.example.largezip")
        } else {
            Issue.record("Expected large ZIP async install to succeed, got \(String(describing: installResult))")
        }

        // Verify BlockingIOExecutor runs off the main thread.
        let ranOffMainThread = await BlockingIOExecutor.run {
            !Thread.isMainThread
        }
        #expect(ranOffMainThread)

        let maxMainThreadBudget: Duration = .milliseconds(2)
        #expect(
            asyncReloadDispatchDuration < maxMainThreadBudget,
            "triggerReloadAllAsync main-thread dispatch \(asyncReloadDispatchDuration) exceeded 2 ms (sync baseline: \(syncReloadDuration))"
        )
        #expect(
            toggleDuration < maxMainThreadBudget,
            "in-memory plugin toggles main-thread duration \(toggleDuration) exceeded 2 ms"
        )
        #expect(
            asyncInstallDispatchDuration < maxMainThreadBudget,
            "installPluginAsync main-thread dispatch \(asyncInstallDispatchDuration) exceeded 2 ms"
        )
    }

    // MARK: - 16. 异步插件 I/O、序列化 KV 缓存、过期加载取消与 Scheme 停止安全

    private final class MockURLSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
        let request: URLRequest
        private let lock = NSLock()
        private var _receivedResponses: [URLResponse] = []
        private var _receivedData = Data()
        private var _didFinishCount = 0
        private var _receivedErrors: [Error] = []

        var receivedResponses: [URLResponse] { lock.withLock { _receivedResponses } }
        var receivedData: Data { lock.withLock { _receivedData } }
        var didFinishCount: Int { lock.withLock { _didFinishCount } }
        var receivedErrors: [Error] { lock.withLock { _receivedErrors } }

        init(url: URL) {
            self.request = URLRequest(url: url)
            super.init()
        }

        func didReceive(_ response: URLResponse) {
            lock.withLock { _receivedResponses.append(response) }
        }

        func didReceive(_ data: Data) {
            lock.withLock { _receivedData.append(data) }
        }

        func didFinish() {
            lock.withLock { _didFinishCount += 1 }
        }

        func didFailWithError(_ error: any Error) {
            lock.withLock { _receivedErrors.append(error) }
        }
    }

    @MainActor
    @Test("PluginKVStore coalesces parallel startup reads, serializes concurrent writes, and reloads on external file changes")
    func kvStoreSerializesConcurrentWritesAndCoalescesParallelReads() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-kv-concurrent-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.kvtest",
            name: "KV Test",
            permissions: ["storage.local"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)
        let dataDir = workspace.appendingPathComponent("data/com.gotoo.kvtest", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        // Seed kv.json before first bridge access
        let kvURL = dataDir.appendingPathComponent("kv.json")
        let seeded: [String: Any] = [
            "draft": "100 + 200",
            "folder": "/tmp/notes",
            "history": ["a", "b"],
            "zoom": 1.25,
        ]
        let seededData = try JSONSerialization.data(withJSONObject: seeded, options: [.sortedKeys])
        try seededData.write(to: kvURL, options: .atomic)

        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: MockPluginHostContext(),
            pluginDataDirectory: dataDir
        )

        // 1) Four parallel storage.get calls on startup perform at most one disk read
        let keys = ["draft", "folder", "history", "zoom"]
        let parallelResults = await withTaskGroup(of: (String, Bool).self) { group in
            for key in keys {
                group.addTask {
                    await Task { @MainActor in
                        let res = await bridge.handleRequest(method: "storage.get", params: ["key": key])
                        if case .success(let payload) = res {
                            return (key, !(payload["value"] is NSNull))
                        }
                        return (key, false)
                    }.value
                }
            }
            var collected: [String: Bool] = [:]
            for await (key, ok) in group {
                collected[key] = ok
            }
            return collected
        }
        for key in keys {
            #expect(parallelResults[key] == true, "Expected non-null value for key \(key)")
        }
        let readsAfterBoot = await bridge.kvDiskReadCountForTesting()
        #expect(readsAfterBoot == 1, "Expected 4 parallel storage.get calls to perform at most 1 disk read, got \(readsAfterBoot)")

        // 2) Twenty concurrent storage.set calls serialize cleanly with zero lost updates
        let writeSuccessCount = await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<20 {
                group.addTask {
                    await Task { @MainActor in
                        let res = await bridge.handleRequest(
                            method: "storage.set",
                            params: ["key": "item_\(idx)", "value": "val_\(idx)"]
                        )
                        if case .success = res {
                            return true
                        }
                        return false
                    }.value
                }
            }
            var okCount = 0
            for await ok in group where ok {
                okCount += 1
            }
            return okCount
        }
        #expect(writeSuccessCount == 20)

        let diskData = try Data(contentsOf: kvURL)
        let diskDict = try #require(try JSONSerialization.jsonObject(with: diskData, options: []) as? [String: Any])
        for idx in 0..<20 {
            #expect((diskDict["item_\(idx)"] as? String) == "val_\(idx)")
            let fetched = try await bridge.handleRequest(method: "storage.get", params: ["key": "item_\(idx)"]).get()
            #expect((fetched["value"] as? String) == "val_\(idx)")
        }

        // 3) External atomic update to kv.json invalidates cache via stat metadata
        var externalDict = diskDict
        externalDict["external_key"] = "updated_from_outside"
        let externalData = try JSONSerialization.data(withJSONObject: externalDict, options: [.sortedKeys])
        try externalData.write(to: kvURL, options: .atomic)

        let externalFetch = try await bridge.handleRequest(method: "storage.get", params: ["key": "external_key"]).get()
        #expect((externalFetch["value"] as? String) == "updated_from_outside")
    }

    @MainActor
    @Test("PluginBridgeHandler async opened-file loader runs off main thread and saveFile builds payload without re-read")
    func asyncOpenedFileAndOffMainSaveFile() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-async-open-save-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.asyncbridge",
            permissions: ["workspace.saveFile", "workspace.read.metadata"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let docsDir = workspace.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let calcFile = docsDir.appendingPathComponent("sheet.calc.md")
        try Data("42 * 2\n".utf8).write(to: calcFile)
        let envFile = docsDir.appendingPathComponent(".env")
        try Data("TOKEN=secret\n".utf8).write(to: envFile)

        let asyncEntry = try #require(await PluginBridgeHandler.makeOpenedFileEntryAsync(for: calcFile))
        #expect(asyncEntry.fileName == "sheet.calc.md")
        #expect(asyncEntry.content == "42 * 2\n")
        #expect(asyncEntry.contentHash == PluginBridgeHandler.sha256Hex(of: Data("42 * 2\n".utf8)))
        #expect(await PluginBridgeHandler.makeOpenedFileEntryAsync(for: envFile) == nil)

        let hostContext = MockPluginHostContext()
        hostContext.activeDir = docsDir
        let bridge = PluginBridgeHandler(
            plugin: loaded,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data", isDirectory: true)
        )

        let contentToSave = "# Async Save\n123 + 456\n"
        let saveRes = try await bridge.handleRequest(
            method: "workspace.saveFile",
            params: [
                "directory": docsDir.path,
                "suggestedFileName": "saved.calc.md",
                "content": contentToSave,
                "revealInMiddlePane": false,
            ]
        ).get()
        let expectedHash = PluginBridgeHandler.sha256Hex(of: Data(contentToSave.utf8))
        #expect((saveRes["saved"] as? Bool) == true)
        #expect((saveRes["contentHash"] as? String) == expectedHash)
        #expect((saveRes["modifiedAt"] as? String)?.isEmpty == false)
        #expect((bridge.currentOpenedFilePayload()?["content"] as? String) == contentToSave)
        #expect((bridge.currentOpenedFilePayload()?["contentHash"] as? String) == expectedHash)
    }

    @MainActor
    @Test("MainWindowController cancels stale async file-association loads and restores previous mode on failure")
    func mainWindowFileAssociationCancelsStaleLoadsAndRestoresOnFailure() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-mwc-async-assoc-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let firstFile = workspace.appendingPathComponent("first.calc.md")
        let secondFile = workspace.appendingPathComponent("second.calc.md")
        let failingFile = workspace.appendingPathComponent("failing.calc.md")
        try Data("1 + 1\n".utf8).write(to: firstFile)
        try Data("2 + 2\n".utf8).write(to: secondFile)
        try Data("3 + 3\n".utf8).write(to: failingFile)

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.bootstrap()
        defer {
            controller.fileAssociationLoaderForTesting = nil
            controller.rightPanelContainer.teardownAllPluginHosts()
            controller.close()
        }

        let activePaneID = try #require(controller.state.activePane?.id)
        controller.setRightPanelVisible(true)
        controller.rightPanelContainer.setMode(.preview, notify: true)

        // 1) Rapid selection change cancels stale load for first.calc.md and delivers only second.calc.md
        controller.fileAssociationLoaderForTesting = { url in
            if url.lastPathComponent == "first.calc.md" {
                try? await Task.sleep(for: .milliseconds(80))
            }
            return await PluginBridgeHandler.makeOpenedFileEntryAsync(for: url)
        }

        controller.handleSelectionChangedForTesting(
            paneID: activePaneID,
            entries: [FileEntry(url: firstFile, isDirectory: false)]
        )
        controller.handleSelectionChangedForTesting(
            paneID: activePaneID,
            entries: [FileEntry(url: secondFile, isDirectory: false)]
        )
        await controller.waitForPendingFileAssociationLoadForTesting()
        try? await Task.sleep(for: .milliseconds(100))

        let activeHost = try #require(controller.rightPanelContainer.activePluginWebViewHost)
        #expect((activeHost.bridgeHandler.currentOpenedFilePayload()?["fileName"] as? String) == "second.calc.md")
        #expect((activeHost.bridgeHandler.currentOpenedFilePayload()?["content"] as? String) == "2 + 2\n")

        // 2) Failed async load restores previous right-panel mode (.preview)
        controller.rightPanelContainer.setMode(.preview, notify: true)
        controller.fileAssociationLoaderForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(10))
            return nil
        }

        controller.handleSelectionChangedForTesting(
            paneID: activePaneID,
            entries: [FileEntry(url: failingFile, isDirectory: false)]
        )
        #expect(controller.rightPanelContainer.mode == .plugin)
        await controller.waitForPendingFileAssociationLoadForTesting()
        #expect(controller.rightPanelContainer.mode == .preview)
        #expect(!controller.rightPanelAutoOpenedFromFileSelectionForTesting)
    }

    @MainActor
    @Test("PluginSchemeHandler serves assets asynchronously and never notifies stopped WKURLSchemeTask instances")
    func schemeHandlerAsyncDeliveryAndStoppedTaskSafety() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-scheme-async-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("plugin", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.schemeasync",
            permissions: ["theme.read"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)
        let handler = PluginSchemeHandler(plugin: loaded)
        let webView = WKWebView(frame: .zero)
        let entryURL = try #require(PluginSchemeHandler.entryURL(for: loaded))

        // 1) Normal async delivery succeeds with HTTP 200 and body data
        let okTask = MockURLSchemeTask(url: entryURL)
        handler.webView(webView, start: okTask)
        for _ in 0..<50 where okTask.didFinishCount == 0 && okTask.receivedErrors.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(okTask.didFinishCount == 1)
        #expect(okTask.receivedErrors.isEmpty)
        let httpResp = try #require(okTask.receivedResponses.first as? HTTPURLResponse)
        #expect(httpResp.statusCode == 200)
        #expect(!okTask.receivedData.isEmpty)
        #expect(handler.pendingTaskCountForTesting == 0)

        // 2) Task stopped while in flight must never receive didReceive, didFinish, or didFailWithError
        handler.resolveOverrideForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(60))
            return .success(
                PluginSchemeResponse(
                    data: Data("late".utf8),
                    mimeType: "text/plain",
                    headers: ["Content-Type": "text/plain"],
                    statusCode: 200
                )
            )
        }
        let stoppedTask = MockURLSchemeTask(url: entryURL)
        handler.webView(webView, start: stoppedTask)
        handler.webView(webView, stop: stoppedTask)
        try? await Task.sleep(for: .milliseconds(120))

        #expect(stoppedTask.receivedResponses.isEmpty)
        #expect(stoppedTask.receivedData.isEmpty)
        #expect(stoppedTask.didFinishCount == 0)
        #expect(stoppedTask.receivedErrors.isEmpty)
        #expect(handler.pendingTaskCountForTesting == 0)
    }

    @MainActor
    @Test("Preferences search omits dead GitHub community registry entry for registry and store queries")
    func preferencesCatalogOmitsStubRegistrySearchEntry() {
        let registryMatches = PreferenceSearchIndex.search("registry")
        let storeMatches = PreferenceSearchIndex.search("store")
        #expect(!registryMatches.contains { $0.pageID == .plugins })
        #expect(!storeMatches.contains { $0.pageID == .plugins })
    }

    @MainActor
    @Test("Preferences guards local plugin install and uninstall with permission review, dirty-edit checks, destructive confirm, and in-window errors")
    func preferencesGuardedLocalInstallAndUninstallFlows() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-prefs-guarded-plugin")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let builtInDir = workspace.appendingPathComponent("BuiltIn", isDirectory: true)
        let installedDir = workspace.appendingPathComponent("Installed", isDirectory: true)
        let dataDir = workspace.appendingPathComponent("PluginData", isDirectory: true)
        try FileManager.default.createDirectory(at: builtInDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installedDir, withIntermediateDirectories: true)

        let settingsBox = SettingsBox(PluginSystemSettings(enabled: true))
        let manager = PluginManager(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            pluginDataDirectory: dataDir,
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )
        manager.reloadAll()

        let prefs = PreferencesWindowController()
        let previewPanel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let terminalPanel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 480))
        let container = RightPanelContainerView(
            previewPanel: previewPanel,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 300, height: 480)
        )

        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = nil
            WindowSheetCoordinator.informHandlerForTesting = nil
            container.teardownAllPluginHosts()
            prefs.close()
        }

        // 1) Valid local plugin folder: permission sheet shown; canceling leaves installed dir empty
        let validSource = workspace.appendingPathComponent("guarded-demo.gotooplugin", isDirectory: true)
        try Self.writePluginFixture(
            at: validSource,
            id: "com.example.guarded",
            name: "Guarded Demo",
            version: "1.0.0",
            permissions: ["theme.read", "storage.local"]
        )

        var capturedInstallConfirmMessage = ""
        WindowSheetCoordinator.confirmHandlerForTesting = { _, message, _, _, _, _ in
            capturedInstallConfirmMessage = message
            return false
        }
        await prefs.performLocalPluginInstall(from: validSource, pluginManager: manager)
        #expect(capturedInstallConfirmMessage.contains("com.example.guarded"))
        #expect(capturedInstallConfirmMessage.contains("theme.read"))
        #expect(manager.plugin(id: "com.example.guarded") == nil)

        // 2) Approving permission sheet installs the plugin
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        await prefs.performLocalPluginInstall(from: validSource, pluginManager: manager)
        let installedPlugin = try #require(manager.plugin(id: "com.example.guarded"))
        #expect(installedPlugin.source == .installed)

        // 3) Invalid local plugin package surfaces an in-window error sheet
        let invalidFolder = workspace.appendingPathComponent("broken-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidFolder, withIntermediateDirectories: true)
        var informCalls: [(title: String, message: String)] = []
        WindowSheetCoordinator.informHandlerForTesting = { title, message, _ in
            informCalls.append((title, message))
        }
        await prefs.performLocalPluginInstall(from: invalidFolder, pluginManager: manager)
        #expect(informCalls.count == 1)
        #expect(informCalls[0].title == GotooL10n.text("prefs.plugins.error.installTitle", defaultValue: "Could Not Install Plugin"))

        // 4) Mount installed plugin in right panel with unsaved bound-file edits
        container.syncPlugins([installedPlugin], pluginSystemSettings: settingsBox.value, notifyOnFallback: false)
        #expect(container.showPlugin(id: installedPlugin.id, notify: false))
        let host = try #require(container.activePluginWebViewHost)
        host.bridgeHandler.updateDirtyState(
            PluginDirtyState(
                isDirty: true,
                dirtyFiles: ["/tmp/unsaved.calc.md"],
                activeFilePath: "/tmp/unsaved.calc.md",
                activeFileName: "unsaved.calc.md"
            )
        )

        // 4a) Cancel on dirty-edit prompt aborts before destructive confirmation and preserves plugin
        var uninstallConfirmCalls = 0
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, message, _, _, _ in
            #expect(message.contains("unsaved.calc.md"))
            return .cancel
        }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in
            uninstallConfirmCalls += 1
            return true
        }
        await prefs.performPluginUninstall(
            pluginID: installedPlugin.id,
            pluginManager: manager,
            rightPanelContainers: [container]
        )
        #expect(uninstallConfirmCalls == 0)
        #expect(manager.plugin(id: installedPlugin.id) != nil)

        // 4b) Discard proceeds to destructive confirmation; canceling confirmation preserves plugin
        var discardCalled = false
        host.discardDirtyOverrideForTesting = {
            discardCalled = true
            host.bridgeHandler.updateDirtyState(PluginDirtyState())
        }
        var lastConfirmDestructive = false
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .discard }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, isDestructive in
            uninstallConfirmCalls += 1
            lastConfirmDestructive = isDestructive
            return false
        }
        await prefs.performPluginUninstall(
            pluginID: installedPlugin.id,
            pluginManager: manager,
            rightPanelContainers: [container]
        )
        #expect(discardCalled)
        #expect(uninstallConfirmCalls == 1)
        #expect(lastConfirmDestructive)
        #expect(manager.plugin(id: installedPlugin.id) != nil)

        // 4c) Re-mark dirty, choose Save, then approve destructive confirmation -> saves and uninstalls
        host.bridgeHandler.updateDirtyState(
            PluginDirtyState(
                isDirty: true,
                dirtyFiles: ["/tmp/unsaved.calc.md"],
                activeFilePath: "/tmp/unsaved.calc.md",
                activeFileName: "unsaved.calc.md"
            )
        )
        var saveCalled = false
        host.saveDirtyOverrideForTesting = {
            saveCalled = true
            host.bridgeHandler.updateDirtyState(PluginDirtyState())
            return .saved
        }
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in .save }
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, isDestructive in
            lastConfirmDestructive = isDestructive
            return true
        }
        await prefs.performPluginUninstall(
            pluginID: installedPlugin.id,
            pluginManager: manager,
            rightPanelContainers: [container]
        )
        #expect(saveCalled)
        #expect(lastConfirmDestructive)
        #expect(manager.plugin(id: installedPlugin.id) == nil)

        // 5) Failing uninstall (non-existent plugin) surfaces an in-window error sheet
        informCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        await prefs.performPluginUninstall(
            pluginID: "com.example.missing",
            pluginManager: manager,
            rightPanelContainers: [container]
        )
        #expect(informCalls.count == 1)
        #expect(informCalls[0].title == GotooL10n.text("prefs.plugins.error.uninstallTitle", defaultValue: "Could Not Uninstall Plugin"))
    }

    @MainActor
    @Test("PluginWebViewHost shows localized error overlay on missing entry URL and scheme errors, ignoring NSURLErrorCancelled")
    func pluginHostOverlayMissingEntryAndSchemeErrors() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-host-overlay-errors")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1) Missing entry URL immediately displays localized error overlay with Reload button
        let missingManifest = PluginManifest(
            id: "com.gotoo.missingentry",
            name: "Missing Entry",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: nil
        )
        let missingPlugin = LoadedPlugin(
            manifest: missingManifest,
            rootURL: workspace,
            source: .builtIn,
            isEnabled: true
        )
        let missingHost = PluginWebViewHost(
            plugin: missingPlugin,
            hostContext: nil,
            locale: "en",
            frame: NSRect(x: 0, y: 0, width: 320, height: 480)
        )
        defer { missingHost.teardown() }

        #expect(missingHost.loadState == .loadFailed(reason: .missingEntryURL))
        let missingOverlay = missingHost.stateOverlayViewForTesting
        #expect(!missingOverlay.isHidden)
        #expect(missingOverlay.displayedTitle == GotooL10n.text("plugin.host.error.title", localeIdentifier: "en"))
        #expect(missingOverlay.displayedMessage == GotooL10n.text("plugin.host.error.missingEntry.message", localeIdentifier: "en"))
        #expect(!missingOverlay.reloadButtonForTesting.isHidden)

        // 2) Valid plugin ignores NSURLErrorCancelled and WebKit frame load interrupted (102), but displays PluginSchemeHandler errors
        let pluginDir = workspace.appendingPathComponent("valid-plugin", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.gotoo.overlayerrors", permissions: ["theme.read"])
        let validManifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let validPlugin = LoadedPlugin(manifest: validManifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let host = PluginWebViewHost(
            plugin: validPlugin,
            hostContext: nil,
            locale: "en",
            frame: NSRect(x: 0, y: 0, width: 320, height: 480)
        )
        defer { host.teardown() }
        host.markInitialLoadFinishedForTesting()
        #expect(host.loadState == .ready)
        #expect(host.stateOverlayViewForTesting.isHidden)

        let cancelledError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil)
        host.webView(host.webView, didFailProvisionalNavigation: nil, withError: cancelledError)
        #expect(host.loadState == .ready)
        #expect(host.stateOverlayViewForTesting.isHidden)

        let interruptedError = NSError(domain: "WebKitErrorDomain", code: 102, userInfo: nil)
        host.webView(host.webView, didFailProvisionalNavigation: nil, withError: interruptedError)
        #expect(host.loadState == .ready)
        #expect(host.stateOverlayViewForTesting.isHidden)

        let schemeError = NSError(
            domain: PluginSchemeHandler.errorDomain,
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: PluginSchemeError.resourceNotFound("ui/missing.html").localizedDescription]
        )
        host.webView(host.webView, didFailProvisionalNavigation: nil, withError: schemeError)
        #expect(
            host.loadState
                == .loadFailed(
                    reason: .schemeResourceFailure(
                        localizedDetail: PluginSchemeError.resourceNotFound("ui/missing.html").localizedDescription
                    )
                )
        )
        #expect(!host.stateOverlayViewForTesting.isHidden)
        #expect(host.stateOverlayViewForTesting.displayedMessage.contains("ui/missing.html"))

        // 3) Raw sandbox paths or internal error domains are sanitized to generic localized copy
        let leakingError = NSError(
            domain: PluginSchemeHandler.errorDomain,
            code: 500,
            userInfo: [NSLocalizedDescriptionKey: "Failed to read /Users/test/Library/Application Support/plugin/index.html"]
        )
        host.webView(host.webView, didFail: nil, withError: leakingError)
        #expect(host.loadState == .loadFailed(reason: .schemeResourceFailure(localizedDetail: nil)))
        #expect(!host.stateOverlayViewForTesting.displayedMessage.contains("/Users/"))
        #expect(host.stateOverlayViewForTesting.displayedMessage == GotooL10n.text("plugin.host.error.loadFailed.message", localeIdentifier: "en"))
    }

    @MainActor
    @Test("PluginWebViewHost transitions to crash recovery on third termination within 10s and resets on Reload")
    func pluginHostCrashRecoveryAndReloadRouting() async throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-host-crash-recovery")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("calc", isDirectory: true)
        try Self.writePluginFixture(at: pluginDir, id: "com.gotoo.crashrecovery", permissions: ["theme.read"])
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let loaded = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .builtIn, isEnabled: true)

        let previewPanel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        let terminalPanel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        let container = RightPanelContainerView(
            previewPanel: previewPanel,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 320, height: 480)
        )
        defer {
            WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = nil
            container.teardownAllPluginHosts()
        }

        container.syncPlugins([loaded], pluginSystemSettings: PluginSystemSettings(), notifyOnFallback: false)
        #expect(container.showPlugin(id: loaded.id, notify: false))
        let host = try #require(container.activePluginWebViewHost)
        host.loadingOverlayDelayNanosecondsForTesting = 0

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        host.currentDateProviderForTesting = { fixedNow }

        // Crash 1 & 2 within 10s -> auto-reload with crash-recovery loading state
        host.webViewWebContentProcessDidTerminate(host.webView)
        #expect(host.crashReloadTimestampCountForTesting == 1)
        #expect(host.loadState == .loading(isCrashRecovery: true))
        #expect(!host.stateOverlayViewForTesting.isHidden)

        host.webViewWebContentProcessDidTerminate(host.webView)
        #expect(host.crashReloadTimestampCountForTesting == 2)
        #expect(host.loadState == .loading(isCrashRecovery: true))

        // Crash 3 within 10s -> pauses auto-reload and displays crash recovery overlay
        host.webViewWebContentProcessDidTerminate(host.webView)
        #expect(host.crashReloadTimestampCountForTesting == 2)
        #expect(host.loadState == .crashedRepeatedly)
        #expect(!host.stateOverlayViewForTesting.isHidden)
        #expect(!host.stateOverlayViewForTesting.reloadButtonForTesting.isHidden)

        // When unsaved bound file edits exist, clicking Reload routes through RightPanelContainerView.reloadActivePluginIfNeeded()
        host.bridgeHandler.updateDirtyState(
            PluginDirtyState(
                isDirty: true,
                dirtyFiles: ["/tmp/budget.calc.md"],
                activeFilePath: "/tmp/budget.calc.md",
                activeFileName: "budget.calc.md"
            )
        )
        var dirtyGuardPrompted = false
        WindowSheetCoordinator.saveDiscardCancelHandlerForTesting = { _, _, _, _, _ in
            dirtyGuardPrompted = true
            return .cancel
        }
        host.stateOverlayViewForTesting.triggerReloadForTesting()
        await container.pendingDirtyPluginGuardTaskForTesting?.value
        #expect(dirtyGuardPrompted)
        #expect(host.loadState == .crashedRepeatedly)
        #expect(host.crashReloadTimestampCountForTesting == 2)

        // Clicking Reload when clean resets crashReloadTimestamps, hides crash card, and reloads
        host.bridgeHandler.updateDirtyState(PluginDirtyState())
        host.loadingOverlayDelayNanosecondsForTesting = 150_000_000
        host.stateOverlayViewForTesting.triggerReloadForTesting()
        #expect(host.crashReloadTimestampCountForTesting == 0)
        #expect(host.loadState == .loading(isCrashRecovery: false))
        #expect(host.stateOverlayViewForTesting.isHidden)
    }

    @MainActor
    @Test("PluginHostStateOverlayView adapts narrow widths (<246pt), strokes, themes, locales, and keyboard focus")
    func pluginHostOverlayNarrowLayoutThemeLocaleAndFocus() throws {
        _ = NSApplication.shared
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-host-overlay-layout")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let missingManifest = PluginManifest(
            id: "com.gotoo.narrowoverlay",
            name: "Narrow Overlay",
            version: "1.0.0",
            kind: [.widget],
            slots: [.rightPanelTab],
            widget: nil
        )
        let plugin = LoadedPlugin(manifest: missingManifest, rootURL: workspace, source: .builtIn, isEnabled: true)
        let defaultTheme = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false)
        let increasedContrastTheme = ResolvedTheme.resolve(preset: .classic, isDark: true, increasedContrast: true)

        let host = PluginWebViewHost(
            plugin: plugin,
            hostContext: nil,
            theme: defaultTheme,
            locale: "en",
            frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 480)
        )
        let window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: DesignTokens.previewCompactMinWidth, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        defer {
            host.teardown()
            window.orderOut(nil)
        }

        let overlay = host.stateOverlayViewForTesting
        let card = overlay.cardViewForTesting
        let reloadBtn = overlay.reloadButtonForTesting

        // 1) Narrow 208pt and 220pt widths switch Reload button to icon-only with tooltip & zero horizontal overflow
        for narrowWidth in [DesignTokens.previewCompactMinWidth, DesignTokens.previewMinWidth] {
            window.setContentSize(NSSize(width: narrowWidth, height: 480))
            host.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: 480)
            host.layoutSubtreeIfNeeded()

            #expect(overlay.isReloadButtonCompactIconOnly == true)
            #expect(reloadBtn.toolTip == GotooL10n.text("plugin.host.action.reloadTooltip", localeIdentifier: "en"))
            #expect(card.frame.minX >= 0)
            #expect(card.frame.maxX <= overlay.bounds.width)
            #expect(reloadBtn.frame.minX >= 0)
            #expect(reloadBtn.frame.maxX <= card.bounds.width)
        }

        // 2) Wide 320pt restores full-text Reload pill button
        window.setContentSize(NSSize(width: 320, height: 480))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
        host.layoutSubtreeIfNeeded()
        #expect(overlay.isReloadButtonCompactIconOnly == false)
        #expect(card.frame.maxX <= overlay.bounds.width)
        #expect(reloadBtn.frame.maxX <= card.bounds.width)

        // 3) Guardrail #5 stroke widths: error card uses strokeRegular (1.0pt); loading card uses strokeHairline (0.5pt) in default contrast and strokeRegular in increased contrast
        #expect(card.borderWidth == DesignTokens.strokeRegular)

        overlay.update(state: .loading(isCrashRecovery: false))
        #expect(card.borderWidth == DesignTokens.strokeHairline)
        host.applyTheme(increasedContrastTheme, settings: AppState.shared.settings)
        #expect(card.borderWidth == DesignTokens.strokeRegular)

        // Restore error state and verify dynamic locale & theme updates without reopening
        overlay.update(state: .loadFailed(reason: .missingEntryURL))
        host.applyLocale("zh-Hans")
        #expect(overlay.displayedTitle == GotooL10n.text("plugin.host.error.title", localeIdentifier: "zh-Hans"))
        #expect(overlay.displayedMessage == GotooL10n.text("plugin.host.error.missingEntry.message", localeIdentifier: "zh-Hans"))
        #expect(reloadBtn.title == GotooL10n.text("plugin.host.action.reload", localeIdentifier: "zh-Hans"))
        #expect(reloadBtn.toolTip == GotooL10n.text("plugin.host.action.reloadTooltip", localeIdentifier: "zh-Hans"))

        host.applyLocale("en")
        #expect(overlay.displayedTitle == GotooL10n.text("plugin.host.error.title", localeIdentifier: "en"))

        // 4) Keyboard focus routes to the primary Reload button when overlay is visible
        host.focusWebView()
        #expect(window.firstResponder === reloadBtn)
    }

    @MainActor
    @Test("PluginBridgeHandler bootstrap script injects shared accessibility tokens and reduced-motion base stylesheet")
    func bootstrapScriptInjectsSharedAccessibilityBaseStylesheet() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-a11y-bootstrap-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("minimal-plugin", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.a11y.minimal",
            name: "Minimal Plugin",
            permissions: []
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let plugin = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .installed, isEnabled: true)
        let hostContext = MockPluginHostContext()
        let bridge = PluginBridgeHandler(
            plugin: plugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/minimal", isDirectory: true)
        )

        #expect(PluginBridgeHandler.accessibilityBaseStyleID == "gotoo-plugin-a11y-base")

        let baseCSS = PluginBridgeHandler.accessibilityBaseCSS
        #expect(baseCSS.contains("--gotoo-target-min: 24px;"))
        #expect(baseCSS.contains("--gotoo-control-min-height: max(24px, calc(26px * var(--gotoo-text-scale, 1)));"))
        #expect(baseCSS.contains("--gotoo-font-size-xs: calc(10px * var(--gotoo-text-scale, 1));"))
        #expect(baseCSS.contains("--gotoo-font-size-sm: calc(11px * var(--gotoo-text-scale, 1));"))
        #expect(baseCSS.contains("--gotoo-font-size-md: calc(12px * var(--gotoo-text-scale, 1));"))
        #expect(baseCSS.contains(":where("))
        #expect(baseCSS.contains(":root[data-gotoo-reduce-motion=\"true\"]"))
        #expect(baseCSS.contains("@media (prefers-reduced-motion: reduce)"))

        let bootstrapJS = bridge.makeBootstrapScriptSource()
        #expect(bootstrapJS.contains("gotoo-plugin-a11y-base"))
        #expect(bootstrapJS.contains("ensureAccessibilityBaseStylesheet()"))
        #expect(bootstrapJS.contains("--gotoo-target-min: 24px;"))
        #expect(bootstrapJS.contains("@media (prefers-reduced-motion: reduce)"))
    }

    @MainActor
    @Test("PluginBridgeHandler theme payload and bootstrap script expose WCAG chip and accessible border tokens")
    func themePayloadAndBootstrapScriptExposeWCAGChipAndAccessibleBorderTokens() throws {
        let workspace = try Self.makeTempWorkspace(prefix: "gotoo-chip-tokens-test")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pluginDir = workspace.appendingPathComponent("theme-plugin", isDirectory: true)
        try Self.writePluginFixture(
            at: pluginDir,
            id: "com.gotoo.a11y.theme",
            name: "Theme Plugin",
            permissions: ["theme.read"]
        )
        let manifest = try PluginManifest.loadAndValidate(from: pluginDir).get()
        let plugin = LoadedPlugin(manifest: manifest, rootURL: pluginDir, source: .installed, isEnabled: true)
        let hostContext = MockPluginHostContext()
        let bridge = PluginBridgeHandler(
            plugin: plugin,
            hostContext: hostContext,
            pluginDataDirectory: workspace.appendingPathComponent("data/theme", isDirectory: true)
        )

        let expectedColorKeys = [
            "controlBorderAccessible",
            "chipAccentFg",
            "chipAccentBg",
            "chipDangerFg",
            "chipDangerBg",
            "chipWarningFg",
            "chipWarningBg",
            "chipSuccessFg",
            "chipSuccessBg",
        ]
        let settings = UserSettings()
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                for increasedContrast in [false, true] {
                    let theme = ResolvedTheme.resolve(
                        preset: preset,
                        isDark: isDark,
                        increasedContrast: increasedContrast
                    )
                    let payload = PluginBridgeHandler.makeThemePayload(
                        theme: theme,
                        settings: settings,
                        reduceMotion: false
                    )
                    let colors = try #require(payload["colors"] as? [String: String])
                    for key in expectedColorKeys {
                        let hex = try #require(colors[key])
                        #expect(hex.hasPrefix("#"))
                    }
                    #expect(colors["hairline"]?.hasPrefix("#") == true)
                    #expect(colors["controlBorder"]?.hasPrefix("#") == true)
                    if !increasedContrast {
                        #expect(colors["hairline"] != colors["controlBorderAccessible"])
                    }
                }
            }
        }

        let bootstrapJS = bridge.makeBootstrapScriptSource()
        let expectedCSSVars = [
            "--gotoo-control-border-accessible",
            "--gotoo-chip-accent-fg",
            "--gotoo-chip-accent-bg",
            "--gotoo-chip-danger-fg",
            "--gotoo-chip-danger-bg",
            "--gotoo-chip-warning-fg",
            "--gotoo-chip-warning-bg",
            "--gotoo-chip-success-fg",
            "--gotoo-chip-success-bg",
            "--gotoo-hairline",
            "--gotoo-control-border",
        ]
        for cssVar in expectedCSSVars {
            #expect(bootstrapJS.contains("\"\(cssVar)\""))
        }
    }
}
