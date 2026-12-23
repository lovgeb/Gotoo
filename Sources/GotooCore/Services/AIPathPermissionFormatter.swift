import Foundation
import GotooAI

/// Shared, localized resolver and formatter for folder AI path permissions across
/// `FileContextMenu`, `MainWindowController`, and `AIWorkspaceCoordinator`.
public enum AIPathPermissionFormatter: Sendable {
    public enum Source: Sendable, Equatable {
        case explicitRule
        case inheritedParent(abbreviatedPath: String)
        case canonicalRule(abbreviatedPath: String)
        case globalPolicy
    }

    public struct Details: Sendable, Equatable {
        public let permission: AIPathPermission
        public let source: Source
        public let matchedRulePath: String?

        public init(permission: AIPathPermission, source: Source, matchedRulePath: String?) {
            self.permission = permission
            self.source = source
            self.matchedRulePath = matchedRulePath
        }
    }

    public struct Fallback: Sendable, Equatable {
        public let permission: AIPathPermission
        public let abbreviatedParentPath: String?

        public var isInherited: Bool { abbreviatedParentPath != nil }

        public init(permission: AIPathPermission, abbreviatedParentPath: String?) {
            self.permission = permission
            self.abbreviatedParentPath = abbreviatedParentPath
        }
    }

    public static func abbreviatedPath(_ path: String) -> String {
        let normalized = AISettings.normalizedPermissionPath(path)
        let target = normalized.isEmpty ? path : normalized
        return (target as NSString).abbreviatingWithTildeInPath
    }

    public static func resolve(for url: URL, settings: AISettings) -> Details {
        let resolution = PrivacyGuard.effectivePathPermissionDetail(for: url, settings: settings)
        return resolve(for: url, resolution: resolution, settings: settings)
    }

    public static func resolve(
        for url: URL?,
        resolution: PrivacyGuard.AIPathPermissionResolution,
        settings: AISettings
    ) -> Details {
        guard resolution.isFromPathRule, let matchedPath = resolution.matchedRulePath else {
            return Details(permission: resolution.permission, source: .globalPolicy, matchedRulePath: nil)
        }

        let shortPath = abbreviatedPath(matchedPath)
        guard let url, url.isFileURL else {
            return Details(
                permission: resolution.permission,
                source: .inheritedParent(abbreviatedPath: shortPath),
                matchedRulePath: matchedPath
            )
        }

        let targetLower = AISettings.normalizedPermissionPath(url.path).lowercased()
        let matchedLower = AISettings.normalizedPermissionPath(matchedPath).lowercased()
        let explicitRule = settings.explicitPathPermissionRule(forPath: url.path)

        if let explicitRule, matchedLower == targetLower, explicitRule.permission == resolution.permission {
            return Details(permission: resolution.permission, source: .explicitRule, matchedRulePath: matchedPath)
        }

        let isLexicalMatch = isLexicalPath(targetLower, withinNormalizedRoot: matchedLower)
        if resolution.permission == .localOnly && (explicitRule?.permission == .allowCloud || !isLexicalMatch) {
            return Details(
                permission: resolution.permission,
                source: .canonicalRule(abbreviatedPath: shortPath),
                matchedRulePath: matchedPath
            )
        }

        return Details(
            permission: resolution.permission,
            source: .inheritedParent(abbreviatedPath: shortPath),
            matchedRulePath: matchedPath
        )
    }

    public static func fallback(for url: URL, settings: AISettings) -> Fallback {
        var settingsWithoutExplicit = settings
        settingsWithoutExplicit.removePathPermission(forPath: url.path)
        let resolution = PrivacyGuard.effectivePathPermissionDetail(for: url, settings: settingsWithoutExplicit)
        if resolution.isFromPathRule, let matchedPath = resolution.matchedRulePath {
            return Fallback(
                permission: resolution.permission,
                abbreviatedParentPath: abbreviatedPath(matchedPath)
            )
        }
        return Fallback(permission: resolution.permission, abbreviatedParentPath: nil)
    }

    public static func policyTitle(for permission: AIPathPermission) -> String {
        switch permission {
        case .allowCloud:
            return GotooL10n.text("contextMenu.aiPathPermission.allowCloud", defaultValue: "Allow Cloud AI")
        case .localOnly:
            return GotooL10n.text("contextMenu.aiPathPermission.localOnly", defaultValue: "Local AI Only")
        }
    }

    public static func summaryText(for details: Details) -> String {
        let policy = policyTitle(for: details.permission)
        switch details.source {
        case .explicitRule:
            return String(
                format: GotooL10n.text("ai.permissionSummary.explicit", defaultValue: "%@ (Explicit Rule)"),
                policy
            )
        case .inheritedParent(let parentPath):
            return String(
                format: GotooL10n.text("ai.permissionSummary.inherited", defaultValue: "%@ (Inherited from %@)"),
                policy,
                parentPath
            )
        case .canonicalRule(let rulePath):
            return String(
                format: GotooL10n.text("ai.permissionSummary.canonical", defaultValue: "%@ (Canonical Rule: %@)"),
                policy,
                rulePath
            )
        case .globalPolicy:
            return String(
                format: GotooL10n.text("ai.permissionSummary.global", defaultValue: "%@ (Global Policy)"),
                policy
            )
        }
    }

    public static func effectiveMenuHeaderTitle(for details: Details) -> String {
        String(
            format: GotooL10n.text("contextMenu.aiPathPermission.effective", defaultValue: "Effective: %@"),
            summaryText(for: details)
        )
    }

    public static func fallbackMenuItemTitle(for fallback: Fallback) -> String {
        let policy = policyTitle(for: fallback.permission)
        if let parentPath = fallback.abbreviatedParentPath {
            return String(
                format: GotooL10n.text(
                    "contextMenu.aiPathPermission.inheritParent",
                    defaultValue: "Inherit from Parent (%@, %@)"
                ),
                policy,
                parentPath
            )
        }
        return String(
            format: GotooL10n.text("contextMenu.aiPathPermission.followGlobal", defaultValue: "Follow Global Policy (%@)"),
            policy
        )
    }

    public static func statusMessage(for folderURL: URL, settings: AISettings) -> String {
        let details = resolve(for: folderURL, settings: settings)
        let folderName = folderURL.lastPathComponent.isEmpty ? folderURL.path : folderURL.lastPathComponent
        return String(
            format: GotooL10n.text("status.aiPathPermission.updated", defaultValue: "AI permission for “%@”: %@"),
            folderName,
            summaryText(for: details)
        )
    }

    private static func isLexicalPath(_ pathLower: String, withinNormalizedRoot rootLower: String) -> Bool {
        guard !rootLower.isEmpty else { return false }
        if rootLower == "/" {
            return pathLower.hasPrefix("/")
        }
        if pathLower == rootLower {
            return true
        }
        return pathLower.hasPrefix(rootLower + "/")
    }
}
