import AppKit

/// Shared VoiceOver accessibility proxy builder for `TabBarView` and `PaneTabStripView`.
/// Builds `AXTabButton` radio proxies once for both `accessibilityTabs()` and `accessibilityChildren()`.
@MainActor
enum TabStripAccessibilityBuilder {

    struct TabItem {
        let id: UUID
        let title: String
        let rect: NSRect
        let isClosable: Bool
    }

    struct Configuration {
        let hostView: NSView
        let currentTabRect: (UUID, NSRect) -> NSRect
        let isTabSelected: (UUID) -> Bool
        let onSelectTab: (UUID) -> Void
        let closeButtonHitRect: (NSRect) -> NSRect
        let closeButtonLabel: (String) -> String
        let closeButtonHelp: (() -> String?)?
        let onCloseTab: (UUID) -> Void
        let plusButtonRect: () -> NSRect
        let plusButtonLabel: () -> String
        let plusButtonHelp: (() -> String?)?
        let onNewTab: () -> Void
        let preActionHook: (() -> Void)?
        let inlineRenameField: (() -> (tabID: UUID, field: NSTextField)?)?
    }

    static func makeTabProxy(
        for item: TabItem,
        configuration: Configuration
    ) -> GotooAccessibilityProxyElement {
        let tabID = item.id
        let title = item.title
        let fallbackRect = item.rect
        let currentTabRect = configuration.currentTabRect
        let isTabSelected = configuration.isTabSelected
        let preActionHook = configuration.preActionHook
        let onSelectTab = configuration.onSelectTab

        return GotooAccessibilityProxyElement(
            hostView: configuration.hostView,
            role: .radioButton,
            subrole: NSAccessibility.Subrole(rawValue: "AXTabButton"),
            localFrame: {
                currentTabRect(tabID, fallbackRect)
            },
            label: { title },
            value: { isTabSelected(tabID) ? 1 : 0 },
            isSelected: { isTabSelected(tabID) },
            onPress: {
                preActionHook?()
                onSelectTab(tabID)
                return true
            }
        )
    }

    static func makeTabProxies(
        for items: [TabItem],
        configuration: Configuration
    ) -> [GotooAccessibilityProxyElement] {
        items.map { makeTabProxy(for: $0, configuration: configuration) }
    }

    static func makeChildren(
        for items: [TabItem],
        configuration: Configuration
    ) -> [Any] {
        let currentTabRect = configuration.currentTabRect
        let closeButtonHitRect = configuration.closeButtonHitRect
        let closeButtonLabel = configuration.closeButtonLabel
        let closeButtonHelp = configuration.closeButtonHelp ?? { nil }
        let onCloseTab = configuration.onCloseTab
        let plusButtonRect = configuration.plusButtonRect
        let plusButtonLabel = configuration.plusButtonLabel
        let plusButtonHelp = configuration.plusButtonHelp ?? { nil }
        let onNewTab = configuration.onNewTab
        let preActionHook = configuration.preActionHook
        let activeRename = configuration.inlineRenameField?()

        var children: [Any] = []
        children.reserveCapacity(items.count * 2 + (activeRename == nil ? 1 : 2))

        for item in items {
            children.append(makeTabProxy(for: item, configuration: configuration))

            if let activeRename, activeRename.tabID == item.id {
                children.append(activeRename.field)
            }

            if item.isClosable {
                let tabID = item.id
                let title = item.title
                let fallbackRect = item.rect
                let closeProxy = GotooAccessibilityProxyElement(
                    hostView: configuration.hostView,
                    role: .button,
                    localFrame: {
                        closeButtonHitRect(currentTabRect(tabID, fallbackRect))
                    },
                    label: { closeButtonLabel(title) },
                    help: closeButtonHelp,
                    onPress: {
                        preActionHook?()
                        onCloseTab(tabID)
                        return true
                    }
                )
                children.append(closeProxy)
            }
        }

        let plusProxy = GotooAccessibilityProxyElement(
            hostView: configuration.hostView,
            role: .button,
            localFrame: plusButtonRect,
            label: plusButtonLabel,
            help: plusButtonHelp,
            onPress: {
                preActionHook?()
                onNewTab()
                return true
            }
        )
        children.append(plusProxy)
        return children
    }
}
