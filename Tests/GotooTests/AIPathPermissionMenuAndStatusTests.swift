import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Inherited AI Path Permission Menu & Status", .serialized)
struct AIPathPermissionMenuAndStatusTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ai-perm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func pathPermissionSubmenu(for directory: URL) throws -> NSMenu {
        let menuBuilder = FileContextMenu()
        let menu = menuBuilder.buildMenu(for: [], directory: directory, hasClipboard: false, hasOtherPane: false)
        let aiTitle = GotooL10n.text("contextMenu.aiSmart", defaultValue: "AI Intelligence")
        let aiSub = try #require(menu.items.first { $0.title == aiTitle }?.submenu)
        let permTitle = GotooL10n.text("contextMenu.aiPathPermission", defaultValue: "Path AI Permission")
        return try #require(aiSub.items.first { $0.title == permTitle }?.submenu)
    }

    @MainActor
    @Test("Subfolder under parent allow-cloud rule shows inherited effective policy and parent fallback")
    func subfolderInheritsParentAllowCloudUnderStrictGlobal() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let parentDir = root.appendingPathComponent("Work", isDirectory: true)
        let childDir = parentDir.appendingPathComponent("ProjectA", isDirectory: true)
        try FileManager.default.createDirectory(at: childDir, withIntermediateDirectories: true)

        let state = AppState.shared
        let origAI = state.settings.ai
        defer { state.updateSettings { $0.ai = origAI } }

        state.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = [
                AIPathPermissionRule(path: parentDir.path, permission: .allowCloud)
            ]
        }

        let permSub = try pathPermissionSubmenu(for: childDir)
        let shortParent = AIPathPermissionFormatter.abbreviatedPath(parentDir.path)
        let expectedDetails = AIPathPermissionFormatter.Details(
            permission: .allowCloud,
            source: .inheritedParent(abbreviatedPath: shortParent),
            matchedRulePath: AISettings.normalizedPermissionPath(parentDir.path)
        )
        let expectedFallback = AIPathPermissionFormatter.Fallback(
            permission: .allowCloud,
            abbreviatedParentPath: shortParent
        )

        let headerItem = try #require(permSub.items.first)
        #expect(headerItem.isEnabled == false)
        #expect(headerItem.action == nil)
        #expect(headerItem.title == AIPathPermissionFormatter.effectiveMenuHeaderTitle(for: expectedDetails))
        #expect(permSub.items.count > 1 && permSub.items[1].isSeparatorItem)

        let allowItem = try #require(permSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .allowCloud) })
        let localItem = try #require(permSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .localOnly) })
        let fallbackItem = try #require(
            permSub.items.first { $0.title == AIPathPermissionFormatter.fallbackMenuItemTitle(for: expectedFallback) }
        )

        #expect(allowItem.state == .off)
        #expect(localItem.state == .off)
        #expect(fallbackItem.state == .on)
    }

    @MainActor
    @Test("Subfolder without explicit or ancestor rule shows global policy and Follow Global Policy")
    func subfolderWithoutRuleShowsGlobalPolicy() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let plainDir = root.appendingPathComponent("Plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let state = AppState.shared
        let origAI = state.settings.ai
        defer { state.updateSettings { $0.ai = origAI } }

        state.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = []
        }

        let permSub = try pathPermissionSubmenu(for: plainDir)
        let expectedDetails = AIPathPermissionFormatter.Details(
            permission: .localOnly,
            source: .globalPolicy,
            matchedRulePath: nil
        )
        let expectedFallback = AIPathPermissionFormatter.Fallback(
            permission: .localOnly,
            abbreviatedParentPath: nil
        )

        let headerItem = try #require(permSub.items.first)
        #expect(headerItem.isEnabled == false)
        #expect(headerItem.title == AIPathPermissionFormatter.effectiveMenuHeaderTitle(for: expectedDetails))

        let allowItem = try #require(permSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .allowCloud) })
        let localItem = try #require(permSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .localOnly) })
        let fallbackItem = try #require(
            permSub.items.first { $0.title == AIPathPermissionFormatter.fallbackMenuItemTitle(for: expectedFallback) }
        )

        #expect(allowItem.state == .off)
        #expect(localItem.state == .off)
        #expect(fallbackItem.state == .on)
    }

    @MainActor
    @Test("Clearing explicit subfolder rule reports inherited parent or global default in status bar")
    func clearingExplicitSubfolderRuleUpdatesStatusBarAccurately() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let parentDir = root.appendingPathComponent("Work", isDirectory: true)
        let childDir = parentDir.appendingPathComponent("LockedSub", isDirectory: true)
        let standaloneDir = root.appendingPathComponent("Standalone", isDirectory: true)
        try FileManager.default.createDirectory(at: childDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: standaloneDir, withIntermediateDirectories: true)

        let state = AppState.shared
        let origAI = state.settings.ai
        let origStatus = state.statusMessage
        defer {
            state.updateSettings { $0.ai = origAI }
            state.setStatus(origStatus, severity: .info, announce: false)
        }

        state.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = [
                AIPathPermissionRule(path: parentDir.path, permission: .allowCloud),
                AIPathPermissionRule(path: childDir.path, permission: .localOnly),
                AIPathPermissionRule(path: standaloneDir.path, permission: .allowCloud),
            ]
        }

        // Before clearing, child menu checks Local AI Only and warns fallback inherits parent Allow Cloud AI.
        let beforeSub = try pathPermissionSubmenu(for: childDir)
        let shortParent = AIPathPermissionFormatter.abbreviatedPath(parentDir.path)
        let beforeHeader = try #require(beforeSub.items.first)
        #expect(
            beforeHeader.title
                == AIPathPermissionFormatter.effectiveMenuHeaderTitle(
                    for: AIPathPermissionFormatter.Details(
                        permission: .localOnly,
                        source: .explicitRule,
                        matchedRulePath: AISettings.normalizedPermissionPath(childDir.path)
                    )
                )
        )
        let localItem = try #require(beforeSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .localOnly) })
        let fallbackItem = try #require(
            beforeSub.items.first {
                $0.title
                    == AIPathPermissionFormatter.fallbackMenuItemTitle(
                        for: AIPathPermissionFormatter.Fallback(permission: .allowCloud, abbreviatedParentPath: shortParent)
                    )
            }
        )
        #expect(localItem.state == .on)
        #expect(fallbackItem.state == .off)

        // Clearing explicit rule under parent reports inherited Allow Cloud AI from parent.
        let controller = MainWindowController()
        controller.applyAIPathPermission(nil, for: childDir)
        let expectedInheritedStatus = AIPathPermissionFormatter.statusMessage(for: childDir, settings: state.settings.ai)
        #expect(state.statusMessage == expectedInheritedStatus)
        #expect(state.statusMessage.contains(AIPathPermissionFormatter.policyTitle(for: .allowCloud)))
        #expect(state.statusMessage.contains(shortParent))

        // Clearing explicit rule with no ancestor rule reports global policy.
        controller.applyAIPathPermission(nil, for: standaloneDir)
        let expectedGlobalStatus = AIPathPermissionFormatter.statusMessage(for: standaloneDir, settings: state.settings.ai)
        #expect(state.statusMessage == expectedGlobalStatus)
        #expect(state.statusMessage.contains(AIPathPermissionFormatter.policyTitle(for: .localOnly)))
    }

    @MainActor
    @Test("Symlink with explicit allow-cloud overridden by canonical local-only rule reports fail-closed canonical source")
    func symlinkFailClosedReportsCanonicalBlockingRule() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let secretDir = root.appendingPathComponent("Secret", isDirectory: true)
        let secretSub = secretDir.appendingPathComponent("Vault", isDirectory: true)
        let linkParent = root.appendingPathComponent("Links", isDirectory: true)
        let symlinkFolder = linkParent.appendingPathComponent("VaultLink", isDirectory: true)
        try FileManager.default.createDirectory(at: secretSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linkParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkFolder, withDestinationURL: secretSub)

        let state = AppState.shared
        let origAI = state.settings.ai
        defer { state.updateSettings { $0.ai = origAI } }

        state.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = [
                AIPathPermissionRule(path: secretDir.path, permission: .localOnly),
                AIPathPermissionRule(path: symlinkFolder.path, permission: .allowCloud),
            ]
        }

        let shortSecret = AIPathPermissionFormatter.abbreviatedPath(secretDir.path)
        let resolved = AIPathPermissionFormatter.resolve(for: symlinkFolder, settings: state.settings.ai)
        #expect(resolved.permission == .localOnly)
        #expect(resolved.source == .canonicalRule(abbreviatedPath: shortSecret))

        let permSub = try pathPermissionSubmenu(for: symlinkFolder)
        let headerItem = try #require(permSub.items.first)
        #expect(headerItem.isEnabled == false)
        #expect(headerItem.title == AIPathPermissionFormatter.effectiveMenuHeaderTitle(for: resolved))
        #expect(headerItem.title.contains(AIPathPermissionFormatter.policyTitle(for: .localOnly)))
        #expect(headerItem.title.contains(shortSecret))

        // Explicit rule checkmark reflects the explicit rule on the symlink path, while header warns of fail-closed override.
        let allowItem = try #require(permSub.items.first { $0.title == AIPathPermissionFormatter.policyTitle(for: .allowCloud) })
        #expect(allowItem.state == .on)
    }

    @MainActor
    @Test("Tilde abbreviation, readiness badge, and en/zh-Hans catalog entries stay consistent")
    func formatterAbbreviationReadinessAndLocalization() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let sampleHomePath = home.appendingPathComponent("Work/Projects", isDirectory: true).path
        #expect(AIPathPermissionFormatter.abbreviatedPath(sampleHomePath) == "~/Work/Projects")

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let parentDir = root.appendingPathComponent("Workspace", isDirectory: true)
        let childDir = parentDir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: childDir, withIntermediateDirectories: true)

        var settings = AISettings()
        settings.privacyMode = .strictLocal
        settings.setPathPermission(.allowCloud, forPath: parentDir.path)

        let readiness = AIWorkspaceCoordinator.quickOrganizeReadiness(for: childDir, settings: settings, cloudAPIKey: nil)
        #expect(readiness.effectivePermission == .allowCloud)
        #expect(readiness.permissionBadgeText.contains(AIPathPermissionFormatter.policyTitle(for: .allowCloud)))
        #expect(readiness.permissionBadgeText.contains(AIPathPermissionFormatter.abbreviatedPath(parentDir.path)))

        #expect(GotooL10n.text("contextMenu.aiPathPermission.effective", localeIdentifier: "en") == "Effective: %@")
        #expect(GotooL10n.text("contextMenu.aiPathPermission.effective", localeIdentifier: "zh-Hans") == "当前生效：%@")
        #expect(
            GotooL10n.text("contextMenu.aiPathPermission.inheritParent", localeIdentifier: "en")
                == "Inherit from Parent (%@, %@)"
        )
        #expect(
            GotooL10n.text("contextMenu.aiPathPermission.inheritParent", localeIdentifier: "zh-Hans")
                == "继承自上级目录（%@，%@）"
        )
        #expect(GotooL10n.text("ai.permissionSummary.inherited", localeIdentifier: "en") == "%@ (Inherited from %@)")
        #expect(GotooL10n.text("ai.permissionSummary.inherited", localeIdentifier: "zh-Hans") == "%@（继承自 %@）")
        #expect(GotooL10n.text("ai.permissionSummary.canonical", localeIdentifier: "en") == "%@ (Canonical Rule: %@)")
        #expect(GotooL10n.text("ai.permissionSummary.canonical", localeIdentifier: "zh-Hans") == "%@（真实路径规则：%@）")
        #expect(GotooL10n.text("status.aiPathPermission.updated", localeIdentifier: "en") == "AI permission for “%@”: %@")
        #expect(GotooL10n.text("status.aiPathPermission.updated", localeIdentifier: "zh-Hans") == "「%@」的 AI 权限：%@")
    }
}
