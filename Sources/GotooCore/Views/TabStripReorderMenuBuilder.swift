import AppKit

/// Shared single-pointer tab reorder menu builder used by `TabBarView` and `PaneTabStripView`.
@MainActor
enum TabStripReorderMenuBuilder {

    @MainActor
    private final class ActionTarget: NSObject {
        let from: Int
        let to: Int
        let onMove: (Int, Int) -> Void

        init(from: Int, to: Int, onMove: @escaping (Int, Int) -> Void) {
            self.from = from
            self.to = to
            self.onMove = onMove
            super.init()
        }

        @objc func performMove(_ sender: NSMenuItem) {
            onMove(from, to)
        }
    }

    static func makeMenu(
        forTabAt index: Int,
        allowedRange: ClosedRange<Int>,
        onMove: @escaping (Int, Int) -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addItems(to: menu, forTabAt: index, allowedRange: allowedRange, onMove: onMove)
        return menu
    }

    static func addItems(
        to menu: NSMenu,
        forTabAt index: Int,
        allowedRange: ClosedRange<Int>,
        onMove: @escaping (Int, Int) -> Void
    ) {
        let canMoveLeft = index > allowedRange.lowerBound
        let canMoveRight = index < allowedRange.upperBound

        menu.addItem(
            makeItem(
                title: GotooL10n.text("paneTabStrip.moveLeft", defaultValue: "Move Tab Left"),
                from: index,
                to: max(allowedRange.lowerBound, index - 1),
                enabled: canMoveLeft,
                onMove: onMove
            )
        )
        menu.addItem(
            makeItem(
                title: GotooL10n.text("paneTabStrip.moveRight", defaultValue: "Move Tab Right"),
                from: index,
                to: min(allowedRange.upperBound, index + 1),
                enabled: canMoveRight,
                onMove: onMove
            )
        )
        menu.addItem(
            makeItem(
                title: GotooL10n.text("paneTabStrip.moveToFirst", defaultValue: "Move to First"),
                from: index,
                to: allowedRange.lowerBound,
                enabled: canMoveLeft,
                onMove: onMove
            )
        )
        menu.addItem(
            makeItem(
                title: GotooL10n.text("paneTabStrip.moveToLast", defaultValue: "Move to Last"),
                from: index,
                to: allowedRange.upperBound,
                enabled: canMoveRight,
                onMove: onMove
            )
        )
    }

    private static func makeItem(
        title: String,
        from: Int,
        to: Int,
        enabled: Bool,
        onMove: @escaping (Int, Int) -> Void
    ) -> NSMenuItem {
        let actionTarget = ActionTarget(from: from, to: to, onMove: onMove)
        let item = NSMenuItem(
            title: title,
            action: #selector(ActionTarget.performMove(_:)),
            keyEquivalent: ""
        )
        item.target = actionTarget
        item.representedObject = actionTarget
        item.isEnabled = enabled
        item.toolTip = title
        return item
    }
}
