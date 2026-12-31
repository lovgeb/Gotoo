import AppKit
import Foundation

/// Pure resolver mapping `SidebarNode` items and standard macOS locations to adaptive semantic icon tints.
/// Preserves explicit user-assigned `locationColorHex`, Finder `tagColor`, and `tailscaleNode` online status.
public enum SidebarIconColorResolver {

    public static func resolveIconColor(
        for node: SidebarNode,
        colorfulIcons: Bool,
        selected: Bool,
        theme: ResolvedTheme
    ) -> NSColor {
        if let hex = node.locationColorHex, let locationColor = LocationColorPalette.nsColor(fromHex: hex) {
            return locationColor
        }
        if let tagColor = node.tagColor {
            return tagColor
        }
        if node.kind == .tailscaleNode {
            return (node.isOnline == true)
                ? theme.success
                : theme.inkSecondary.withAlphaComponent(theme.isDark ? 0.80 : 0.85)
        }
        if colorfulIcons, let semantic = semanticColor(for: node, isDark: theme.isDark) {
            return semantic
        }
        if selected {
            return theme.accent
        }
        return theme.inkSecondary
    }

    public static func semanticColor(for node: SidebarNode, isDark: Bool) -> NSColor? {
        switch node.kind {
        case .section:
            return nil
        case .location:
            return semanticLocationColor(for: node, isDark: isDark)
        case .bookmark, .bookmarkCollection:
            return isDark ? NSColor(hex: 0x60A5FA) : NSColor(hex: 0x2563EB)
        case .smartFolder:
            return isDark ? NSColor(hex: 0xA78BFA) : NSColor(hex: 0x7C3AED)
        case .volume:
            if node.volumeInfo?.isStartupDisk == true {
                return isDark ? NSColor(hex: 0x94A3B8) : NSColor(hex: 0x64748B)
            }
            if node.isEjectable {
                return isDark ? NSColor(hex: 0xFBBF24) : NSColor(hex: 0xD97706)
            }
            return isDark ? NSColor(hex: 0x38BDF8) : NSColor(hex: 0x0284C7)
        case .cloud, .cloudAccount:
            return isDark ? NSColor(hex: 0x38BDF8) : NSColor(hex: 0x0284C7)
        case .workspace:
            return isDark ? NSColor(hex: 0x818CF8) : NSColor(hex: 0x4F46E5)
        case .projectHub:
            return isDark ? NSColor(hex: 0xF59E0B) : NSColor(hex: 0xD97706)
        case .synclet:
            return isDark ? NSColor(hex: 0x2DD4BF) : NSColor(hex: 0x0D9488)
        case .tag:
            return isDark ? NSColor(hex: 0xFB923C) : NSColor(hex: 0xEA580C)
        case .server, .serverGroup, .sshConfigHost:
            return isDark ? NSColor(hex: 0x34D399) : NSColor(hex: 0x059669)
        case .tailscaleNode, .tailscaleStatus:
            return isDark ? NSColor(hex: 0x34D399) : NSColor(hex: 0x059669)
        case .recent:
            return isDark ? NSColor(hex: 0x818CF8) : NSColor(hex: 0x4F46E5)
        case .trash:
            return isDark ? NSColor(hex: 0xF87171) : NSColor(hex: 0xDC2626)
        case .aiInbox:
            return isDark ? NSColor(hex: 0xC084FC) : NSColor(hex: 0x9333EA)
        case .aiDedupe:
            return isDark ? NSColor(hex: 0xF472B6) : NSColor(hex: 0xDB2777)
        case .aiTimeline:
            return isDark ? NSColor(hex: 0x38BDF8) : NSColor(hex: 0x0284C7)
        case .smartClean:
            return isDark ? NSColor(hex: 0x2DD4BF) : NSColor(hex: 0x0D9488)
        }
    }

    private static func semanticLocationColor(for node: SidebarNode, isDark: Bool) -> NSColor {
        if let path = node.path, let url = URL(string: path), HomeLocationURL.isHomeURL(url) {
            return isDark ? NSColor(hex: 0x60A5FA) : NSColor(hex: 0x2563EB)
        }

        switch node.id {
        case "loc-home-start":
            return isDark ? NSColor(hex: 0x60A5FA) : NSColor(hex: 0x2563EB)
        case "loc-home":
            return isDark ? NSColor(hex: 0x60A5FA) : NSColor(hex: 0x2563EB)
        case "loc-desktop":
            return isDark ? NSColor(hex: 0x38BDF8) : NSColor(hex: 0x0284C7)
        case "loc-docs":
            return isDark ? NSColor(hex: 0x818CF8) : NSColor(hex: 0x4F46E5)
        case "loc-downloads":
            return isDark ? NSColor(hex: 0x34D399) : NSColor(hex: 0x059669)
        case "loc-apps":
            return isDark ? NSColor(hex: 0xA78BFA) : NSColor(hex: 0x7C3AED)
        case "loc-pictures":
            return isDark ? NSColor(hex: 0xF472B6) : NSColor(hex: 0xDB2777)
        case "loc-movies":
            return isDark ? NSColor(hex: 0xFB923C) : NSColor(hex: 0xEA580C)
        case "loc-music":
            return isDark ? NSColor(hex: 0xFB7185) : NSColor(hex: 0xE11D48)
        default:
            break
        }

        if let path = node.path {
            let last = URL(fileURLWithPath: path).lastPathComponent.lowercased()
            switch last {
            case "desktop":
                return isDark ? NSColor(hex: 0x38BDF8) : NSColor(hex: 0x0284C7)
            case "documents":
                return isDark ? NSColor(hex: 0x818CF8) : NSColor(hex: 0x4F46E5)
            case "downloads":
                return isDark ? NSColor(hex: 0x34D399) : NSColor(hex: 0x059669)
            case "applications":
                return isDark ? NSColor(hex: 0xA78BFA) : NSColor(hex: 0x7C3AED)
            case "pictures":
                return isDark ? NSColor(hex: 0xF472B6) : NSColor(hex: 0xDB2777)
            case "movies":
                return isDark ? NSColor(hex: 0xFB923C) : NSColor(hex: 0xEA580C)
            case "music":
                return isDark ? NSColor(hex: 0xFB7185) : NSColor(hex: 0xE11D48)
            default:
                break
            }
        }

        return isDark ? NSColor(hex: 0x60A5FA) : NSColor(hex: 0x2563EB)
    }
}
