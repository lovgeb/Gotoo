import AppKit
import Foundation
import GotooAI

public enum TabDragDestination: Equatable, Sendable {
    case none
    case tabBar(windowControllerID: ObjectIdentifier, insertionIndex: Int)
    case paneTabStrip(windowControllerID: ObjectIdentifier, paneID: UUID, insertionIndex: Int)
    case splitPane(windowControllerID: ObjectIdentifier, paneID: UUID, edge: PaneDropEdge, previewRect: NSRect)
    case wrapRoot(windowControllerID: ObjectIdentifier, edge: PaneDropEdge, previewRect: NSRect)
    case newWindow(screenPoint: NSPoint)

    public var actionLabel: String? {
        switch self {
        case .none:
            return nil
        case .tabBar:
            return "松开移动标签页"
        case .paneTabStrip:
            return GotooL10n.text("drag.paneTab.moveToStrip", defaultValue: "Release to Move Tab to Pane")
        case .splitPane(_, _, let edge, _):
            return "松开 · \(edge.displayName)"
        case .wrapRoot(_, let edge, _):
            return "松开 · \(edge.outerDisplayName)"
        case .newWindow:
            return "松开创建新窗口"
        }
    }

    public func actionLabel(forPaneDrag: Bool, forPaneTabDrag: Bool = false) -> String? {
        if forPaneTabDrag, case .tabBar = self {
            return GotooL10n.text("drag.paneTab.promoteToWindowTab", defaultValue: "Release to Promote to Window Tab")
        }
        if forPaneDrag, case .tabBar = self {
            return "松开拆分为独立标签页"
        }
        return actionLabel
    }

    public var actionSymbolName: String? {
        switch self {
        case .none:
            return nil
        case .tabBar:
            return "arrow.left.arrow.right"
        case .paneTabStrip:
            return "rectangle.stack.badge.plus"
        case .splitPane(_, _, let edge, _), .wrapRoot(_, let edge, _):
            switch edge {
            case .left:
                return "rectangle.leadinghalf.inset.filled"
            case .right:
                return "rectangle.trailinghalf.inset.filled"
            case .top:
                return "rectangle.tophalf.inset.filled"
            case .bottom:
                return "rectangle.bottomhalf.inset.filled"
            }
        case .newWindow:
            return "macwindow.badge.plus"
        }
    }
}

public enum TabDragGeometry {
    public static let dragThreshold: CGFloat = 6
    public static let tabBarTopGrace: CGFloat = 18
    public static let tabBarBottomGrace: CGFloat = 4
    public static let tabBarVerticalGrace: CGFloat = 14
    public static let tearOffDistanceThreshold: CGFloat = 28

    public static func paneDropEdge(
        at point: NSPoint,
        in paneRect: NSRect,
        isFlipped: Bool = false
    ) -> PaneDropEdge {
        let width = max(1, paneRect.width)
        let height = max(1, paneRect.height)
        let nx = min(max((point.x - paneRect.minX) / width, 0), 1)
        let nyFromTop: CGFloat
        if isFlipped {
            nyFromTop = min(max((point.y - paneRect.minY) / height, 0), 1)
        } else {
            nyFromTop = min(max((paneRect.maxY - point.y) / height, 0), 1)
        }

        let dLeft = nx
        let dRight = 1 - nx
        let dTop = nyFromTop
        let dBottom = 1 - nyFromTop

        let minEdge = min(min(dLeft, dRight), min(dTop, dBottom))
        if minEdge == dLeft { return .left }
        if minEdge == dRight { return .right }
        if minEdge == dTop { return .top }
        return .bottom
    }

    public static func outerWrapEdge(
        at point: NSPoint,
        in workspaceBounds: NSRect,
        multiPane: Bool,
        isFlipped: Bool = false
    ) -> PaneDropEdge? {
        guard multiPane, workspaceBounds.contains(point) else { return nil }
        let stripX = min(36, max(18, workspaceBounds.width * 0.11))
        let stripY = min(34, max(18, workspaceBounds.height * 0.12))

        let dLeft = point.x - workspaceBounds.minX
        let dRight = workspaceBounds.maxX - point.x
        let dTop = isFlipped ? (point.y - workspaceBounds.minY) : (workspaceBounds.maxY - point.y)
        let dBottom = isFlipped ? (workspaceBounds.maxY - point.y) : (point.y - workspaceBounds.minY)

        var bestEdge: PaneDropEdge?
        var bestNormalized: CGFloat = .greatestFiniteMagnitude

        if dLeft >= 0, dLeft <= stripX {
            let norm = dLeft / stripX
            if norm < bestNormalized {
                bestNormalized = norm
                bestEdge = .left
            }
        }
        if dRight >= 0, dRight <= stripX {
            let norm = dRight / stripX
            if norm < bestNormalized {
                bestNormalized = norm
                bestEdge = .right
            }
        }
        if dTop >= 0, dTop <= stripY {
            let norm = dTop / stripY
            if norm < bestNormalized {
                bestNormalized = norm
                bestEdge = .top
            }
        }
        if dBottom >= 0, dBottom <= stripY {
            let norm = dBottom / stripY
            if norm < bestNormalized {
                bestNormalized = norm
                bestEdge = .bottom
            }
        }
        return bestEdge
    }

    public static func previewRect(
        forPaneRect paneRect: NSRect,
        edge: PaneDropEdge,
        isFlipped: Bool = false
    ) -> NSRect {
        let halfW = paneRect.width * 0.5
        let halfH = paneRect.height * 0.5
        switch edge {
        case .left:
            return NSRect(x: paneRect.minX, y: paneRect.minY, width: halfW, height: paneRect.height)
        case .right:
            return NSRect(x: paneRect.minX + halfW, y: paneRect.minY, width: halfW, height: paneRect.height)
        case .top:
            let y = isFlipped ? paneRect.minY : (paneRect.minY + halfH)
            return NSRect(x: paneRect.minX, y: y, width: paneRect.width, height: halfH)
        case .bottom:
            let y = isFlipped ? (paneRect.minY + halfH) : paneRect.minY
            return NSRect(x: paneRect.minX, y: y, width: paneRect.width, height: halfH)
        }
    }

    public static func previewRect(
        forOuterWorkspaceRect bounds: NSRect,
        edge: PaneDropEdge,
        isFlipped: Bool = false
    ) -> NSRect {
        let stripRatio: CGFloat = 0.34
        let stripW = max(90, bounds.width * stripRatio)
        let stripH = max(84, bounds.height * stripRatio)
        switch edge {
        case .left:
            return NSRect(x: bounds.minX, y: bounds.minY, width: stripW, height: bounds.height)
        case .right:
            return NSRect(x: bounds.maxX - stripW, y: bounds.minY, width: stripW, height: bounds.height)
        case .top:
            let y = isFlipped ? bounds.minY : (bounds.maxY - stripH)
            return NSRect(x: bounds.minX, y: y, width: bounds.width, height: stripH)
        case .bottom:
            let y = isFlipped ? (bounds.maxY - stripH) : bounds.minY
            return NSRect(x: bounds.minX, y: y, width: bounds.width, height: stripH)
        }
    }

    public static func dockTarget(
        at point: NSPoint,
        inWorkspaceBounds bounds: NSRect,
        paneRects: [(paneID: UUID, rect: NSRect)],
        isFlipped: Bool = false
    ) -> (paneID: UUID?, edge: PaneDropEdge, wrapRoot: Bool, previewRect: NSRect)? {
        guard bounds.contains(point), !paneRects.isEmpty else { return nil }

        if paneRects.count > 1,
            let wrapEdge = outerWrapEdge(at: point, in: bounds, multiPane: true, isFlipped: isFlipped)
        {
            return (
                paneID: nil,
                edge: wrapEdge,
                wrapRoot: true,
                previewRect: previewRect(forOuterWorkspaceRect: bounds, edge: wrapEdge, isFlipped: isFlipped)
            )
        }

        let targetPane: (paneID: UUID, rect: NSRect)
        if let direct = paneRects.first(where: { $0.rect.contains(point) }) {
            targetPane = direct
        } else {
            targetPane =
                paneRects.min { lhs, rhs in
                    squaredDistance(from: point, to: lhs.rect) < squaredDistance(from: point, to: rhs.rect)
                } ?? paneRects[0]
        }

        let edge = paneDropEdge(at: point, in: targetPane.rect, isFlipped: isFlipped)
        let preview = previewRect(forPaneRect: targetPane.rect, edge: edge, isFlipped: isFlipped)
        return (paneID: targetPane.paneID, edge: edge, wrapRoot: false, previewRect: preview)
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }
}

public final class TabDragGhostView: NSView {
    public private(set) var tabTitle: String = ""
    public private(set) var symbolName: String = "folder.fill"
    public private(set) var actionLabel: String?
    public private(set) var actionSymbolName: String?
    public private(set) var previewImage: NSImage?
    public private(set) var theme: ResolvedTheme = AppState.shared.resolvedTheme

    public override var isFlipped: Bool { true }

    public var cardRect: NSRect {
        bounds.insetBy(dx: 8, dy: 8)
    }

    public var primaryRowRect: NSRect {
        let card = cardRect
        let rowH: CGFloat = previewImage != nil ? 24 : 26
        return NSRect(x: card.minX + 10, y: card.minY + 6, width: max(20, card.width - 20), height: rowH)
    }

    public var snapshotRect: NSRect? {
        guard previewImage != nil else { return nil }
        let card = cardRect
        let topY = primaryRowRect.maxY + 4
        let bottomReserve: CGFloat = (actionLabel?.isEmpty == false) ? 32 : 8
        let height = card.maxY - bottomReserve - topY
        guard height >= 24 else { return nil }
        return NSRect(x: card.minX + 10, y: topY, width: max(20, card.width - 20), height: height)
    }

    public var actionRowRect: NSRect? {
        guard let actionLabel, !actionLabel.isEmpty else { return nil }
        let card = cardRect
        let y = (previewImage != nil) ? (card.maxY - 28) : (card.minY + 34)
        return NSRect(x: card.minX + 10, y: y, width: max(20, card.width - 20), height: 22)
    }

    public func configure(
        title: String,
        symbolName: String,
        actionLabel: String?,
        actionSymbolName: String?,
        previewImage: NSImage? = nil,
        theme: ResolvedTheme
    ) {
        self.tabTitle = title
        self.symbolName = symbolName
        self.actionLabel = actionLabel
        self.actionSymbolName = actionSymbolName
        self.previewImage = previewImage
        self.theme = theme
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let card = cardRect
        guard card.width > 12, card.height > 12 else { return }

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.45 : 0.22)
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowBlurRadius = 10
        shadow.set()

        let cardPath = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)
        theme.surfaceRaised.withAlphaComponent(0.98).setFill()
        cardPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        let hasAction = actionLabel != nil && !(actionLabel ?? "").isEmpty
        let borderColor = hasAction ? theme.accent.withAlphaComponent(0.75) : theme.strokeStrong
        borderColor.setStroke()
        cardPath.lineWidth = hasAction ? 1.25 : 0.9
        cardPath.stroke()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontTitle(12),
            .foregroundColor: theme.inkPrimary,
        ]
        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: symbolName,
            symbolPointSize: 12,
            symbolWeight: .semibold,
            title: tabTitle,
            attributes: titleAttrs,
            tint: theme.accent,
            in: primaryRowRect,
            horizontalInset: 8,
            spacing: 6,
            isFlipped: isFlipped,
            backingScale: scale
        )

        if let snapRect = snapshotRect, let previewImage, previewImage.size.width > 0, previewImage.size.height > 0 {
            NSGraphicsContext.saveGraphicsState()
            let clipPath = NSBezierPath(roundedRect: snapRect, xRadius: 6, yRadius: 6)
            clipPath.addClip()
            theme.canvasBackground.setFill()
            clipPath.fill()
            let imgSize = previewImage.size
            let fitScale = max(snapRect.width / imgSize.width, snapRect.height / imgSize.height)
            let drawW = imgSize.width * fitScale
            let drawH = imgSize.height * fitScale
            let drawRect = NSRect(
                x: snapRect.minX + (snapRect.width - drawW) * 0.5,
                y: snapRect.minY,
                width: drawW,
                height: drawH
            )
            previewImage.draw(
                in: drawRect,
                from: NSRect(origin: .zero, size: imgSize),
                operation: .sourceOver,
                fraction: 0.96,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
            NSGraphicsContext.restoreGraphicsState()

            theme.hairline.setStroke()
            clipPath.lineWidth = 0.75
            clipPath.stroke()
        }

        if let actionRect = actionRowRect, let actionLabel, !actionLabel.isEmpty {
            let badgePath = NSBezierPath(roundedRect: actionRect, xRadius: 6, yRadius: 6)
            theme.accentSoft.setFill()
            badgePath.fill()
            theme.accent.withAlphaComponent(0.35).setStroke()
            badgePath.lineWidth = 0.75
            badgePath.stroke()

            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMedium(11),
                .foregroundColor: theme.inkPrimary,
            ]
            GotooTextMetrics.drawOpticallyCenteredIconAndText(
                symbolName: actionSymbolName,
                symbolPointSize: 11,
                symbolWeight: .medium,
                title: actionLabel,
                attributes: badgeAttrs,
                tint: theme.accent,
                in: actionRect,
                horizontalInset: 8,
                spacing: 5,
                isFlipped: isFlipped,
                backingScale: scale
            )
        }
    }
}

@MainActor
public final class TabDragGhostWindow: NSPanel {
    public let ghostView = TabDragGhostView(frame: .zero)

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 256, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
        ghostView.frame = NSRect(x: 0, y: 0, width: 256, height: 54)
        contentView = ghostView
    }

    public func update(
        title: String,
        symbolName: String,
        destination: TabDragDestination,
        isPaneDrag: Bool = false,
        isPaneTabDrag: Bool = false,
        previewImage: NSImage?,
        theme: ResolvedTheme,
        screenPoint: NSPoint,
        anchorOffset: NSPoint
    ) {
        let actionText = destination.actionLabel(forPaneDrag: isPaneDrag, forPaneTabDrag: isPaneTabDrag)
        let hasPreview = previewImage != nil
        let width: CGFloat = hasPreview ? 224 : 256
        let height: CGFloat
        if hasPreview {
            height = (actionText == nil) ? 142 : 164
        } else {
            height = (actionText == nil) ? 54 : 80
        }
        ghostView.configure(
            title: title,
            symbolName: symbolName,
            actionLabel: actionText,
            actionSymbolName: destination.actionSymbolName,
            previewImage: previewImage,
            theme: theme
        )
        let clampedOffsetX = min(max(anchorOffset.x, 20), width - 20)
        let origin = NSPoint(
            x: screenPoint.x - clampedOffsetX,
            y: screenPoint.y - (height - anchorOffset.y)
        )
        setFrame(NSRect(x: origin.x, y: origin.y, width: width, height: height), display: true)
        ghostView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if !isVisible {
            orderFrontRegardless()
        }
    }
}

public final class WorkspaceDockOverlayView: NSView {
    public private(set) var previewRect: NSRect?
    public private(set) var edge: PaneDropEdge?
    public private(set) var isOuterWrap: Bool = false
    public private(set) var theme: ResolvedTheme = AppState.shared.resolvedTheme

    public override var isFlipped: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public func setPreview(
        rect: NSRect?,
        edge: PaneDropEdge?,
        isOuterWrap: Bool,
        theme: ResolvedTheme
    ) {
        if self.previewRect == rect,
            self.edge == edge,
            self.isOuterWrap == isOuterWrap
        {
            self.theme = theme
            return
        }
        self.previewRect = rect
        self.edge = edge
        self.isOuterWrap = isOuterWrap
        self.theme = theme
        needsDisplay = true
    }

    public func clearPreview() {
        guard previewRect != nil || edge != nil else { return }
        previewRect = nil
        edge = nil
        isOuterWrap = false
        needsDisplay = true
    }

    public var badgeTitle: String? {
        guard let edge else { return nil }
        return isOuterWrap ? edge.outerDisplayName : edge.displayName
    }

    public var badgeSymbolName: String? {
        guard let edge else { return nil }
        switch edge {
        case .left:
            return "rectangle.leadinghalf.inset.filled"
        case .right:
            return "rectangle.trailinghalf.inset.filled"
        case .top:
            return "rectangle.tophalf.inset.filled"
        case .bottom:
            return "rectangle.bottomhalf.inset.filled"
        }
    }

    public func pillFrame(for highlightRect: NSRect, backingScale: CGFloat = 2.0) -> NSRect {
        guard let title = badgeTitle, !title.isEmpty else { return .zero }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontTitle(12)
        ]
        let textWidth = (title as NSString).size(withAttributes: attrs).width
        let pillWidth = min(max(126, ceil(textWidth) + 52), max(84, highlightRect.width - 16))
        let pillHeight: CGFloat = 28
        let align: (CGFloat) -> CGFloat = { round($0 * backingScale) / backingScale }
        let x = align(highlightRect.midX - pillWidth * 0.5)
        let y = align(highlightRect.midY - pillHeight * 0.5)
        return NSRect(x: x, y: y, width: pillWidth, height: pillHeight)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let previewRect, !previewRect.isEmpty else { return }
        let highlightRect = previewRect.insetBy(dx: 4, dy: 4)
        guard highlightRect.width > 12, highlightRect.height > 12 else { return }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let zonePath = NSBezierPath(roundedRect: highlightRect, xRadius: 10, yRadius: 10)
        theme.accent.withAlphaComponent(theme.isDark ? 0.24 : 0.20).setFill()
        zonePath.fill()
        theme.accent.withAlphaComponent(0.95).setStroke()
        zonePath.lineWidth = 2.0
        zonePath.stroke()

        let pillRect = pillFrame(for: highlightRect, backingScale: scale)
        guard pillRect.width > 20, pillRect.height > 16, let title = badgeTitle else { return }

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = theme.shadowColor.withAlphaComponent(theme.isDark ? 0.35 : 0.16)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 6
        shadow.set()
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        theme.surfaceRaised.withAlphaComponent(0.96).setFill()
        pillPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        theme.accent.withAlphaComponent(0.55).setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontTitle(12),
            .foregroundColor: theme.inkPrimary,
        ]
        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: badgeSymbolName,
            symbolPointSize: 12,
            symbolWeight: .semibold,
            title: title,
            attributes: labelAttrs,
            tint: theme.accent,
            in: pillRect,
            horizontalInset: 10,
            spacing: 6,
            isFlipped: isFlipped,
            backingScale: scale
        )
    }
}

@MainActor
public final class GotooWindowManager {
    public static let shared = GotooWindowManager()

    private struct WeakEntry {
        let id: ObjectIdentifier
        weak var controller: MainWindowController?
        let order: Int
    }

    private var entries: [ObjectIdentifier: WeakEntry] = [:]
    private var managedControllers: [ObjectIdentifier: MainWindowController] = [:]
    private var nextRegistrationOrder = 0
    private var hasInstalledSharedCallbacks = false

    internal var windowControllerFactoryForTesting: ((AppState) -> MainWindowController)?

    private init() {}

    public func installSharedCallbacksIfNeeded() {
        guard !hasInstalledSharedCallbacks else { return }
        hasInstalledSharedCallbacks = true

        RemoteEditSessionWatcher.shared.onSaveDetected = { [weak self] session in
            self?.routeRemoteEditSaved(session)
        }
        FileDragDrop.transientServerResolver = { [weak self] entry in
            self?.resolveTransientServerConfig(for: entry)
        }
        SystemIntegrationService.shared.onIncomingExternalPlan = { [weak self] plan in
            self?.routeIncomingExternalPlan(plan)
        }
    }

    public func register(_ controller: MainWindowController) {
        installSharedCallbacksIfNeeded()
        compact()
        let id = ObjectIdentifier(controller)
        if entries[id] != nil { return }
        nextRegistrationOrder += 1
        entries[id] = WeakEntry(id: id, controller: controller, order: nextRegistrationOrder)
    }

    public func registerRetained(_ controller: MainWindowController) {
        register(controller)
        managedControllers[ObjectIdentifier(controller)] = controller
    }

    public func unregister(_ controller: MainWindowController) {
        let id = ObjectIdentifier(controller)
        entries.removeValue(forKey: id)
        managedControllers.removeValue(forKey: id)
        compact()
    }

    public var allControllers: [MainWindowController] {
        compact()
        let registered = entries.values
            .sorted { $0.order < $1.order }
            .compactMap(\.controller)
        guard let orderedWindows = NSApp?.orderedWindows, !orderedWindows.isEmpty else {
            return registered
        }
        let zRank = Dictionary(
            uniqueKeysWithValues: orderedWindows.enumerated().map { (ObjectIdentifier($0.element), $0.offset) }
        )
        return registered.sorted { lhs, rhs in
            let lRank = lhs.window.flatMap { zRank[ObjectIdentifier($0)] } ?? Int.max
            let rRank = rhs.window.flatMap { zRank[ObjectIdentifier($0)] } ?? Int.max
            if lRank != rRank {
                return lRank < rRank
            }
            return (entries[ObjectIdentifier(lhs)]?.order ?? 0) < (entries[ObjectIdentifier(rhs)]?.order ?? 0)
        }
    }

    public var activeController: MainWindowController? {
        if let keyWindow = NSApp?.keyWindow, let match = controller(for: keyWindow) {
            return match
        }
        if let mainWindow = NSApp?.mainWindow, let match = controller(for: mainWindow) {
            return match
        }
        if let focused = AppState.focusedWindowState, let match = controller(for: focused) {
            return match
        }
        return allControllers.first
    }

    public var primaryController: MainWindowController? {
        activeController ?? controller(for: .shared) ?? allControllers.first
    }

    public func controller(for window: NSWindow) -> MainWindowController? {
        compact()
        return entries.values.compactMap(\.controller).first { $0.window === window }
    }

    public func controller(for state: AppState) -> MainWindowController? {
        compact()
        return entries.values.compactMap(\.controller).first { $0.state === state }
    }

    public var allOpenPaneIDs: Set<UUID> {
        Set(allControllers.flatMap { $0.state.tabs.flatMap(\.panes).map(\.id) })
    }

    public func controller(containingPaneID paneID: UUID) -> MainWindowController? {
        allControllers.first { controller in
            controller.state.tabs.contains { tab in
                tab.panes.contains { $0.id == paneID }
            }
        }
    }

    public func pruneClosedRemoteSessions() {
        let openPaneIDs = allOpenPaneIDs
        let watchedPaneIDs = RemoteEditSessionWatcher.shared.trackedPaneIDs
        for paneID in watchedPaneIDs where !openPaneIDs.contains(paneID) {
            RemoteEditSessionWatcher.shared.stopSessions(forPane: paneID)
        }
        let cachedPaneIDs = RemotePreviewCache.shared.trackedSessionIDs
        for paneID in cachedPaneIDs where !openPaneIDs.contains(paneID) {
            RemotePreviewCache.shared.evictSession(paneID)
        }
    }

    internal func routeRemoteEditSaved(_ session: RemoteEditSession) {
        let targetController = controller(containingPaneID: session.paneID) ?? primaryController
        targetController?.handleRemoteEditSaved(session)
    }

    internal func resolveTransientServerConfig(for entry: FileEntry) -> ServerConnectionConfig? {
        let active = activeController
        if let active, let config = active.resolveTransientServerConfig(for: entry) {
            return config
        }
        for controller in allControllers where controller !== active {
            if let config = controller.resolveTransientServerConfig(for: entry) {
                return config
            }
        }
        return nil
    }

    internal func routeIncomingExternalPlan(_ plan: AIActionPlan) {
        primaryController?.handleIncomingExternalPlan(plan)
    }

    @discardableResult
    public func createNewWindow(
        url: URL? = nil,
        sourceFrame: NSRect? = nil,
        parent: AppState = .shared
    ) -> MainWindowController {
        let canReuseShared = parent === AppState.shared && controller(for: parent) == nil
        let targetState: AppState
        if canReuseShared {
            if let url {
                parent.addTab(url: url, activate: true)
            } else if parent.tabs.isEmpty {
                parent.addTab(activate: true)
            }
            targetState = parent
        } else {
            let initialURL =
                url
                ?? parent.activePane?.currentURL
                ?? parent.settings.panePath(at: 0, fallback: FileManager.default.homeDirectoryForCurrentUser)
            let pref = parent.settings.resolvedSortPreference(for: initialURL)
            let pane = PaneState(
                currentURL: initialURL,
                viewMode: parent.settings.defaultViewMode,
                sortKey: pref.sortKey,
                sortAscending: pref.sortAscending,
                groupBy: pref.groupBy
            )
            let initialTab = WindowTab(layout: .single, panes: [pane], activePaneID: pane.id)
            targetState = AppState.makeWindowScoped(
                parent: parent,
                initialTabs: [initialTab],
                activeTabID: initialTab.id
            )
        }

        let controller = makeController(state: targetState)
        register(controller)
        managedControllers[ObjectIdentifier(controller)] = controller
        if let window = controller.window {
            if let baseFrame = sourceFrame ?? activeController?.window?.frame {
                let cascaded = cascadedFrame(from: baseFrame, size: window.frame.size)
                window.setFrame(cascaded, display: false)
            }
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            if windowControllerFactoryForTesting == nil, !AppState.isRunningUnitTests, !controller.hasBootstrapped {
                controller.bootstrap()
            }
            controller.applyInitialSplitPositions()
            window.layoutIfNeeded()
        }
        return controller
    }

    @discardableResult
    public func createWindow(
        withExtractedTab tab: WindowTab,
        nearScreenPoint screenPoint: NSPoint? = nil,
        sourceFrame: NSRect? = nil,
        parent: AppState = .shared
    ) -> MainWindowController {
        let windowState = AppState.makeWindowScoped(
            parent: parent,
            initialTabs: [tab],
            activeTabID: tab.id
        )
        let controller = makeController(state: windowState)
        register(controller)
        managedControllers[ObjectIdentifier(controller)] = controller
        if let window = controller.window {
            let defaultSize = sourceFrame?.size ?? window.frame.size
            let targetSize = NSSize(
                width: max(window.minSize.width, defaultSize.width),
                height: max(window.minSize.height, defaultSize.height)
            )
            let resolvedFrame: NSRect
            if let screenPoint {
                let origin = NSPoint(
                    x: screenPoint.x - targetSize.width * 0.25,
                    y: screenPoint.y - targetSize.height + 24
                )
                resolvedFrame = clampedFrameToVisibleScreen(
                    NSRect(origin: origin, size: targetSize),
                    preferredPoint: screenPoint
                )
            } else if let baseFrame = sourceFrame ?? activeController?.window?.frame {
                resolvedFrame = cascadedFrame(from: baseFrame, size: targetSize)
            } else {
                resolvedFrame = NSRect(origin: window.frame.origin, size: targetSize)
            }
            window.setFrame(resolvedFrame, display: false)
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            if windowControllerFactoryForTesting == nil, !AppState.isRunningUnitTests, !controller.hasBootstrapped {
                controller.bootstrap()
            }
            controller.applyInitialSplitPositions()
            window.layoutIfNeeded()
        }
        return controller
    }

    public func closeEmptyWindowIfNeeded(_ controller: MainWindowController) {
        guard controller.state.tabs.isEmpty else { return }
        if controller.state === AppState.shared && allControllers.count <= 1 {
            controller.state.addTab(activate: true)
            return
        }
        controller.window?.close()
    }

    internal func resetForTesting() {
        entries.removeAll()
        managedControllers.removeAll()
        nextRegistrationOrder = 0
        hasInstalledSharedCallbacks = false
        windowControllerFactoryForTesting = nil
    }

    private func makeController(state: AppState) -> MainWindowController {
        if let factory = windowControllerFactoryForTesting {
            return factory(state)
        }
        return MainWindowController(state: state)
    }

    private func cascadedFrame(from baseFrame: NSRect, size: NSSize) -> NSRect {
        let candidate = NSRect(
            x: baseFrame.origin.x + 28,
            y: baseFrame.origin.y - 28,
            width: size.width,
            height: size.height
        )
        return clampedFrameToVisibleScreen(candidate, preferredPoint: baseFrame.origin)
    }

    private func clampedFrameToVisibleScreen(_ frame: NSRect, preferredPoint: NSPoint) -> NSRect {
        let screen =
            NSScreen.screens.first(where: { $0.frame.contains(preferredPoint) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return frame }
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.origin.x, visible.minX), visible.maxX - width)
        let y = min(max(frame.origin.y, visible.minY), visible.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func compact() {
        entries = entries.filter { $0.value.controller != nil }
    }
}

@MainActor
public final class TabDragCoordinator {
    public static let shared = TabDragCoordinator()

    private enum DragKind {
        case tab(
            tabID: UUID,
            tabSnapshot: WindowTab,
            originalTabIndex: Int,
            originalActiveTabID: UUID?,
            fallbackSiblingTabID: UUID?,
            initialWindowTabCount: Int
        )
        case pane(
            tabID: UUID,
            paneID: UUID,
            paneSnapshot: PaneState
        )
        case paneTab(
            tabID: UUID,
            paneID: UUID,
            paneTabID: UUID,
            paneTabSnapshot: PaneTabItem,
            originalIndex: Int,
            sourceViewMode: ViewMode
        )
    }

    private struct DragSession {
        weak var sourceController: MainWindowController?
        weak var sourceTabBar: TabBarView?
        weak var sourcePaneView: PaneView?
        weak var sourcePaneTabStrip: PaneTabStripView?
        let sourceState: AppState
        let kind: DragKind
        var isPreviewingSiblingForDock: Bool = false
        let dragTitle: String
        let dragSymbolName: String
        let previewSnapshotImage: NSImage?
        let anchorOffsetInGhost: NSPoint
        var currentDestination: TabDragDestination = .none
        weak var highlightedGridController: MainWindowController?
        weak var highlightedTabBarController: MainWindowController?
        weak var highlightedPaneTabStrip: PaneTabStripView?

        var isPaneDrag: Bool {
            if case .pane = kind { return true }
            return false
        }

        var isPaneTabDrag: Bool {
            if case .paneTab = kind { return true }
            return false
        }

        var sourceTabID: UUID {
            switch kind {
            case .tab(let tabID, _, _, _, _, _), .pane(let tabID, _, _), .paneTab(let tabID, _, _, _, _, _):
                return tabID
            }
        }
    }

    private var session: DragSession?
    private lazy var ghostWindow = TabDragGhostWindow()
    private var localKeyMonitor: Any?

    public var isDragging: Bool { session != nil }
    internal var currentDestinationForTesting: TabDragDestination? { session?.currentDestination }
    internal var isPreviewingSiblingForDockForTesting: Bool { session?.isPreviewingSiblingForDock ?? false }

    private init() {}

    public func beginDrag(
        tab: WindowTab,
        originalIndex: Int,
        tabTitle: String,
        tabSymbolName: String,
        sourceTabBar: TabBarView,
        sourceState: AppState,
        tabRectInWindow: NSRect,
        windowPoint: NSPoint,
        screenPoint: NSPoint,
        sourceController: MainWindowController?
    ) {
        cancelDrag()

        let resolvedController = sourceController ?? GotooWindowManager.shared.controller(for: sourceState)
        let origActiveID = sourceState.activeTabID
        var fallbackSiblingID: UUID?
        if tab.id == origActiveID && sourceState.tabs.count > 1 {
            if originalIndex > 0 {
                fallbackSiblingID = sourceState.tabs[originalIndex - 1].id
            } else if originalIndex + 1 < sourceState.tabs.count {
                fallbackSiblingID = sourceState.tabs[originalIndex + 1].id
            }
        }
        let snapshotImage: NSImage?
        if tab.id == origActiveID, let grid = resolvedController?.workspaceGrid {
            snapshotImage = capturePreviewSnapshot(of: grid)
        } else {
            snapshotImage = nil
        }

        let offsetX = min(max(windowPoint.x - tabRectInWindow.minX + 8, 20), 204)
        let anchor = NSPoint(x: offsetX, y: 22)

        session = DragSession(
            sourceController: resolvedController,
            sourceTabBar: sourceTabBar,
            sourcePaneView: nil,
            sourcePaneTabStrip: nil,
            sourceState: sourceState,
            kind: .tab(
                tabID: tab.id,
                tabSnapshot: tab,
                originalTabIndex: originalIndex,
                originalActiveTabID: origActiveID,
                fallbackSiblingTabID: fallbackSiblingID,
                initialWindowTabCount: sourceState.tabs.count
            ),
            isPreviewingSiblingForDock: false,
            dragTitle: tabTitle,
            dragSymbolName: tabSymbolName,
            previewSnapshotImage: snapshotImage,
            anchorOffsetInGhost: anchor
        )

        sourceTabBar.setTabDragFeedback(draggingTabID: tab.id, insertionIndex: nil)
        installEscapeMonitor()
        updateDrag(atScreenPoint: screenPoint)
    }

    public func beginPaneDrag(
        pane: PaneState,
        inTabID tabID: UUID,
        paneTitle: String,
        paneSymbolName: String,
        sourcePaneView: PaneView,
        sourceState: AppState,
        paneRectInWindow _: NSRect,
        windowPoint _: NSPoint,
        screenPoint: NSPoint,
        sourceController: MainWindowController?
    ) {
        cancelDrag()

        let resolvedController = sourceController ?? GotooWindowManager.shared.controller(for: sourceState)
        let snapshotImage = capturePreviewSnapshot(of: sourcePaneView)
        let anchor = NSPoint(x: 112, y: 20)

        session = DragSession(
            sourceController: resolvedController,
            sourceTabBar: nil,
            sourcePaneView: sourcePaneView,
            sourcePaneTabStrip: nil,
            sourceState: sourceState,
            kind: .pane(tabID: tabID, paneID: pane.id, paneSnapshot: pane),
            isPreviewingSiblingForDock: false,
            dragTitle: paneTitle,
            dragSymbolName: paneSymbolName,
            previewSnapshotImage: snapshotImage,
            anchorOffsetInGhost: anchor
        )

        sourcePaneView.setDragSourceDimmed(true)
        installEscapeMonitor()
        updateDrag(atScreenPoint: screenPoint)
    }

    public func beginPaneTabDrag(
        paneTab: PaneTabItem,
        originalIndex: Int,
        inPaneID paneID: UUID,
        inTabID tabID: UUID,
        sourceViewMode: ViewMode,
        tabTitle: String,
        tabSymbolName: String,
        sourceStrip: PaneTabStripView,
        sourceState: AppState,
        tabRectInWindow: NSRect,
        windowPoint: NSPoint,
        screenPoint: NSPoint,
        sourceController: MainWindowController?
    ) {
        cancelDrag()

        let resolvedController = sourceController ?? GotooWindowManager.shared.controller(for: sourceState)
        let offsetX = min(max(windowPoint.x - tabRectInWindow.minX + 8, 20), 204)
        let anchor = NSPoint(x: offsetX, y: 20)

        session = DragSession(
            sourceController: resolvedController,
            sourceTabBar: nil,
            sourcePaneView: nil,
            sourcePaneTabStrip: sourceStrip,
            sourceState: sourceState,
            kind: .paneTab(
                tabID: tabID,
                paneID: paneID,
                paneTabID: paneTab.id,
                paneTabSnapshot: paneTab,
                originalIndex: originalIndex,
                sourceViewMode: sourceViewMode
            ),
            isPreviewingSiblingForDock: false,
            dragTitle: tabTitle,
            dragSymbolName: tabSymbolName,
            previewSnapshotImage: nil,
            anchorOffsetInGhost: anchor
        )

        sourceStrip.setExternalDragFeedback(draggingTabID: paneTab.id, insertionIndex: nil)
        installEscapeMonitor()
        updateDrag(atScreenPoint: screenPoint)
    }

    public func updateDrag(atScreenPoint screenPoint: NSPoint) {
        guard var current = session else { return }
        let destination = resolveDestination(atScreenPoint: screenPoint, session: &current)
        current.currentDestination = destination
        session = current

        applyVisualFeedback(for: destination, session: &current, screenPoint: screenPoint)
        session = current
    }

    public func endDrag(atScreenPoint screenPoint: NSPoint) {
        guard var current = session else { return }
        let destination = resolveDestination(atScreenPoint: screenPoint, session: &current)
        cleanupVisualFeedbackAndMonitor()
        session = nil

        executeDrop(destination: destination, session: current)
    }

    public func cancelDrag() {
        guard let current = session else { return }
        cleanupVisualFeedbackAndMonitor()
        session = nil

        if case .tab(
            let sourceTabID,
            _,
            let originalTabIndex,
            let originalActiveTabID,
            _,
            _
        ) = current.kind {
            if let currentIdx = current.sourceState.tabs.firstIndex(where: { $0.id == sourceTabID }),
                currentIdx != originalTabIndex
            {
                current.sourceState.moveTab(from: currentIdx, to: originalTabIndex)
            }
            if current.isPreviewingSiblingForDock, let origActive = originalActiveTabID {
                current.sourceState.selectTab(id: origActive)
            }
        }
    }

    private func capturePreviewSnapshot(of view: NSView) -> NSImage? {
        let bounds = view.bounds
        guard bounds.width >= 40, bounds.height >= 40,
            let rep = view.bitmapImageRepForCachingDisplay(in: bounds)
        else {
            return nil
        }
        view.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func resolveDestination(
        atScreenPoint screenPoint: NSPoint,
        session: inout DragSession
    ) -> TabDragDestination {
        switch session.kind {
        case .tab(let sourceTabID, let sourceTabSnapshot, _, _, let fallbackSiblingTabID, let initialWindowTabCount):
            return resolveTabDestination(
                atScreenPoint: screenPoint,
                session: &session,
                sourceTabID: sourceTabID,
                sourceTabSnapshot: sourceTabSnapshot,
                fallbackSiblingTabID: fallbackSiblingTabID,
                initialWindowTabCount: initialWindowTabCount
            )
        case .pane(let sourceTabID, let sourcePaneID, let paneSnapshot):
            return resolvePaneDestination(
                atScreenPoint: screenPoint,
                session: &session,
                sourceTabID: sourceTabID,
                sourcePaneID: sourcePaneID,
                paneSnapshot: paneSnapshot
            )
        case .paneTab(let sourceTabID, let sourcePaneID, _, let paneTabSnapshot, _, let sourceViewMode):
            return resolvePaneTabDestination(
                atScreenPoint: screenPoint,
                session: &session,
                sourceTabID: sourceTabID,
                sourcePaneID: sourcePaneID,
                paneTabSnapshot: paneTabSnapshot,
                sourceViewMode: sourceViewMode
            )
        }
    }

    private func expandedTabBarHitRect(for tabBar: TabBarView) -> NSRect? {
        guard !tabBar.isHidden, tabBar.bounds.height > 0 else { return nil }
        let tabBarRect = tabBar.convert(tabBar.bounds, to: nil)
        return NSRect(
            x: tabBarRect.minX - 8,
            y: tabBarRect.minY - TabDragGeometry.tabBarBottomGrace,
            width: tabBarRect.width + 16,
            height: tabBarRect.height + TabDragGeometry.tabBarBottomGrace + TabDragGeometry.tabBarTopGrace
        )
    }

    private func resolveTabDestination(
        atScreenPoint screenPoint: NSPoint,
        session: inout DragSession,
        sourceTabID: UUID,
        sourceTabSnapshot: WindowTab,
        fallbackSiblingTabID: UUID?,
        initialWindowTabCount: Int
    ) -> TabDragDestination {
        let controllers = GotooWindowManager.shared.allControllers

        for controller in controllers {
            guard let window = controller.window, window.isVisible else { continue }
            let hitFrame = NSRect(
                x: window.frame.minX - 8,
                y: window.frame.minY - TabDragGeometry.tabBarBottomGrace,
                width: window.frame.width + 16,
                height: window.frame.height + TabDragGeometry.tabBarBottomGrace + TabDragGeometry.tabBarTopGrace
            )
            guard hitFrame.contains(screenPoint) else { continue }

            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let tabBar = controller.tabBarView
            let controllerID = ObjectIdentifier(controller)

            if let expandedTabBarRect = expandedTabBarHitRect(for: tabBar),
                expandedTabBarRect.contains(windowPoint)
            {
                if controller.state === session.sourceState && session.isPreviewingSiblingForDock {
                    session.isPreviewingSiblingForDock = false
                    session.sourceState.selectTab(id: sourceTabID)
                }
                let pointInTabBar = tabBar.convert(windowPoint, from: nil)
                let targetIndex = tabBar.hitTestInsertionIndex(
                    at: pointInTabBar,
                    movingTab: sourceTabSnapshot,
                    sameWindow: controller.state === session.sourceState
                )
                return .tabBar(windowControllerID: controllerID, insertionIndex: targetIndex)
            }

            guard window.frame.contains(screenPoint) else { continue }

            let grid = controller.workspaceGrid
            let gridPoint = grid.convert(windowPoint, from: nil)
            let dropBounds = grid.contentDropBounds()
            if dropBounds.contains(gridPoint), let activeTargetTab = controller.state.activeTab {
                if controller.state === session.sourceState,
                    activeTargetTab.id == sourceTabID,
                    let siblingID = fallbackSiblingTabID
                {
                    session.isPreviewingSiblingForDock = true
                    session.sourceState.selectTab(id: siblingID)
                    controller.window?.layoutIfNeeded()
                    grid.layoutSubtreeIfNeeded()
                }
                if let effectiveTargetTab = controller.state.activeTab,
                    !(controller.state === session.sourceState && effectiveTargetTab.id == sourceTabID)
                {
                    let paneRects = grid.visiblePaneRectsInGrid()
                    let canFit =
                        effectiveTargetTab.visiblePaneCount + sourceTabSnapshot.visiblePaneCount
                        <= WindowTab.maxFreeLayoutPaneCount
                    if canFit,
                        let dock = TabDragGeometry.dockTarget(
                            at: gridPoint,
                            inWorkspaceBounds: dropBounds,
                            paneRects: paneRects,
                            isFlipped: grid.isFlipped
                        )
                    {
                        return makeDockDestination(controllerID: controllerID, dock: dock)
                    }
                }
            }

            if controller.state === session.sourceState {
                return .none
            }
            break
        }

        if initialWindowTabCount > 1 || session.sourceState.tabs.count > 1 {
            return .newWindow(screenPoint: screenPoint)
        }
        return .none
    }

    private func resolvePaneDestination(
        atScreenPoint screenPoint: NSPoint,
        session: inout DragSession,
        sourceTabID: UUID,
        sourcePaneID: UUID,
        paneSnapshot: PaneState
    ) -> TabDragDestination {
        let controllers = GotooWindowManager.shared.allControllers

        for controller in controllers {
            guard let window = controller.window, window.isVisible else { continue }
            let hitFrame = NSRect(
                x: window.frame.minX - 8,
                y: window.frame.minY - TabDragGeometry.tabBarBottomGrace,
                width: window.frame.width + 16,
                height: window.frame.height + TabDragGeometry.tabBarBottomGrace + TabDragGeometry.tabBarTopGrace
            )
            guard hitFrame.contains(screenPoint) else { continue }

            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let tabBar = controller.tabBarView
            let controllerID = ObjectIdentifier(controller)

            if let expandedTabBarRect = expandedTabBarHitRect(for: tabBar),
                expandedTabBarRect.contains(windowPoint)
            {
                let syntheticTab = WindowTab(layout: .single, panes: [paneSnapshot], activePaneID: paneSnapshot.id)
                let pointInTabBar = tabBar.convert(windowPoint, from: nil)
                let targetIndex = tabBar.hitTestInsertionIndex(
                    at: pointInTabBar,
                    movingTab: syntheticTab,
                    sameWindow: false
                )
                return .tabBar(windowControllerID: controllerID, insertionIndex: targetIndex)
            }

            guard window.frame.contains(screenPoint) else { continue }

            let grid = controller.workspaceGrid
            let gridPoint = grid.convert(windowPoint, from: nil)
            let dropBounds = grid.contentDropBounds()
            if dropBounds.contains(gridPoint), let activeTargetTab = controller.state.activeTab {
                if controller.state === session.sourceState && activeTargetTab.id == sourceTabID {
                    let allRects = grid.visiblePaneRectsInGrid()
                    if let sourceRect = allRects.first(where: { $0.paneID == sourcePaneID })?.rect,
                        sourceRect.contains(gridPoint)
                    {
                        return .none
                    }
                    let siblingRects = allRects.filter { $0.paneID != sourcePaneID }
                    if !siblingRects.isEmpty,
                        let dock = TabDragGeometry.dockTarget(
                            at: gridPoint,
                            inWorkspaceBounds: dropBounds,
                            paneRects: siblingRects,
                            isFlipped: grid.isFlipped
                        )
                    {
                        return makeDockDestination(controllerID: controllerID, dock: dock)
                    }
                } else if activeTargetTab.visiblePaneCount + 1 <= WindowTab.maxFreeLayoutPaneCount {
                    let paneRects = grid.visiblePaneRectsInGrid()
                    if let dock = TabDragGeometry.dockTarget(
                        at: gridPoint,
                        inWorkspaceBounds: dropBounds,
                        paneRects: paneRects,
                        isFlipped: grid.isFlipped
                    ) {
                        return makeDockDestination(controllerID: controllerID, dock: dock)
                    }
                }
            }

            if controller.state === session.sourceState {
                return .none
            }
            break
        }

        let sourcePaneCount = session.sourceState.tabs.first(where: { $0.id == sourceTabID })?.visiblePaneCount ?? 0
        if sourcePaneCount > 1 {
            return .newWindow(screenPoint: screenPoint)
        }
        return .none
    }

    private func resolvePaneTabDestination(
        atScreenPoint screenPoint: NSPoint,
        session: inout DragSession,
        sourceTabID: UUID,
        sourcePaneID: UUID,
        paneTabSnapshot: PaneTabItem,
        sourceViewMode: ViewMode
    ) -> TabDragDestination {
        let controllers = GotooWindowManager.shared.allControllers
        let sourcePaneTabCount =
            session.sourceState.tabs
            .first(where: { $0.id == sourceTabID })?
            .panes.first(where: { $0.id == sourcePaneID })?
            .paneTabs.count ?? 1

        for controller in controllers {
            guard let window = controller.window, window.isVisible else { continue }
            let hitFrame = NSRect(
                x: window.frame.minX - 8,
                y: window.frame.minY - TabDragGeometry.tabBarBottomGrace,
                width: window.frame.width + 16,
                height: window.frame.height + TabDragGeometry.tabBarBottomGrace + TabDragGeometry.tabBarTopGrace
            )
            guard hitFrame.contains(screenPoint) else { continue }

            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let tabBar = controller.tabBarView
            let controllerID = ObjectIdentifier(controller)

            if let expandedTabBarRect = expandedTabBarHitRect(for: tabBar),
                expandedTabBarRect.contains(windowPoint)
            {
                let syntheticTab = session.sourceState.makeWindowTab(from: paneTabSnapshot, viewMode: sourceViewMode)
                let pointInTabBar = tabBar.convert(windowPoint, from: nil)
                let targetIndex = tabBar.hitTestInsertionIndex(
                    at: pointInTabBar,
                    movingTab: syntheticTab,
                    sameWindow: false
                )
                return .tabBar(windowControllerID: controllerID, insertionIndex: targetIndex)
            }

            guard window.frame.contains(screenPoint) else { continue }

            let grid = controller.workspaceGrid
            let gridPoint = grid.convert(windowPoint, from: nil)
            let dropBounds = grid.contentDropBounds()
            if dropBounds.contains(gridPoint), let activeTargetTab = controller.state.activeTab {
                let allRects = grid.visiblePaneRectsInGrid()

                // 1. Hit-test any visible pane's tab strip (or top 26pt strip band for single-tab panes)
                for entry in allRects {
                    guard let paneView = grid.paneView(for: entry.paneID) else { continue }
                    let strip = paneView.paneTabStrip
                    let isSamePane = controller.state === session.sourceState && entry.paneID == sourcePaneID
                    let stripHitInWindow: NSRect
                    if !strip.isHidden, strip.bounds.height > 0 {
                        let rectInWin = strip.convert(strip.bounds, to: nil)
                        stripHitInWindow = NSRect(
                            x: rectInWin.minX - 4,
                            y: rectInWin.minY - 6,
                            width: rectInWin.width + 8,
                            height: rectInWin.height + 12
                        )
                    } else if !isSamePane {
                        let paneRectInWin = paneView.convert(paneView.bounds, to: nil)
                        let stripH = PaneTabStripView.preferredHeight
                        stripHitInWindow = NSRect(
                            x: paneRectInWin.minX,
                            y: paneRectInWin.maxY - stripH,
                            width: paneRectInWin.width,
                            height: stripH
                        )
                    } else {
                        continue
                    }

                    if stripHitInWindow.contains(windowPoint) {
                        let pointInStrip = strip.convert(windowPoint, from: nil)
                        let insertionIdx: Int
                        if !strip.isHidden, strip.bounds.height > 0 {
                            insertionIdx = strip.hitTestInsertionIndex(
                                at: pointInStrip,
                                movingTab: paneTabSnapshot,
                                samePane: isSamePane
                            )
                        } else {
                            let targetPaneTabs = activeTargetTab.panes.first(where: { $0.id == entry.paneID })?.paneTabs ?? []
                            let pinnedCount = targetPaneTabs.prefix(while: \.isPinned).count
                            insertionIdx = paneTabSnapshot.isPinned ? pinnedCount : targetPaneTabs.count
                        }
                        return .paneTabStrip(
                            windowControllerID: controllerID,
                            paneID: entry.paneID,
                            insertionIndex: insertionIdx
                        )
                    }
                }

                // 2. Hit-test pane edge split / outer wrap
                let willRemoveSourcePane =
                    controller.state === session.sourceState
                    && activeTargetTab.id == sourceTabID
                    && sourcePaneTabCount <= 1
                let canFit = willRemoveSourcePane || (activeTargetTab.visiblePaneCount + 1 <= WindowTab.maxFreeLayoutPaneCount)
                if canFit {
                    let candidateRects =
                        willRemoveSourcePane
                        ? allRects.filter { $0.paneID != sourcePaneID }
                        : allRects
                    if !candidateRects.isEmpty,
                        let dock = TabDragGeometry.dockTarget(
                            at: gridPoint,
                            inWorkspaceBounds: dropBounds,
                            paneRects: candidateRects,
                            isFlipped: grid.isFlipped
                        )
                    {
                        return makeDockDestination(controllerID: controllerID, dock: dock)
                    }
                }
            }

            if controller.state === session.sourceState {
                return .none
            }
            break
        }

        let sourcePaneCount = session.sourceState.tabs.first(where: { $0.id == sourceTabID })?.visiblePaneCount ?? 0
        if sourcePaneTabCount > 1 || sourcePaneCount > 1 || session.sourceState.tabs.count > 1 {
            return .newWindow(screenPoint: screenPoint)
        }
        return .none
    }

    private func makeDockDestination(
        controllerID: ObjectIdentifier,
        dock: (paneID: UUID?, edge: PaneDropEdge, wrapRoot: Bool, previewRect: NSRect)
    ) -> TabDragDestination {
        if dock.wrapRoot {
            return .wrapRoot(
                windowControllerID: controllerID,
                edge: dock.edge,
                previewRect: dock.previewRect
            )
        }
        if let paneID = dock.paneID {
            return .splitPane(
                windowControllerID: controllerID,
                paneID: paneID,
                edge: dock.edge,
                previewRect: dock.previewRect
            )
        }
        return .none
    }

    private func applyVisualFeedback(
        for destination: TabDragDestination,
        session: inout DragSession,
        screenPoint: NSPoint
    ) {
        if let prevGrid = session.highlightedGridController {
            let stillTargetsSameGrid: Bool
            switch destination {
            case .splitPane(let wcID, _, _, _), .wrapRoot(let wcID, _, _):
                stillTargetsSameGrid = ObjectIdentifier(prevGrid) == wcID
            default:
                stillTargetsSameGrid = false
            }
            if !stillTargetsSameGrid {
                prevGrid.workspaceGrid.clearDockPreview()
                session.highlightedGridController = nil
            }
        }

        if let prevTabController = session.highlightedTabBarController {
            let stillTargetsSameTabBar: Bool
            if case .tabBar(let wcID, _) = destination {
                stillTargetsSameTabBar = ObjectIdentifier(prevTabController) == wcID
            } else {
                stillTargetsSameTabBar = false
            }
            if !stillTargetsSameTabBar {
                if !session.isPaneDrag && !session.isPaneTabDrag && prevTabController.state === session.sourceState {
                    prevTabController.tabBarView.setTabDragFeedback(draggingTabID: session.sourceTabID, insertionIndex: nil)
                } else {
                    prevTabController.tabBarView.clearTabDragFeedback()
                }
                session.highlightedTabBarController = nil
            }
        }

        if let prevStrip = session.highlightedPaneTabStrip {
            let stillTargetsSameStrip: Bool
            if case .paneTabStrip(let wcID, let paneID, _) = destination,
                let targetController = controller(forID: wcID),
                targetController.workspaceGrid.paneView(for: paneID)?.paneTabStrip === prevStrip
            {
                stillTargetsSameStrip = true
            } else {
                stillTargetsSameStrip = false
            }
            if !stillTargetsSameStrip {
                if prevStrip === session.sourcePaneTabStrip,
                    case .paneTab(_, _, let paneTabID, _, _, _) = session.kind
                {
                    prevStrip.setExternalDragFeedback(draggingTabID: paneTabID, insertionIndex: nil)
                } else {
                    prevStrip.clearExternalDragFeedback()
                }
                session.highlightedPaneTabStrip = nil
            }
        }

        switch destination {
        case .tabBar(let wcID, let insertionIndex):
            if let targetController = controller(forID: wcID) {
                if !session.isPaneDrag && !session.isPaneTabDrag && targetController.state === session.sourceState {
                    if let currentIdx = session.sourceState.tabs.firstIndex(where: { $0.id == session.sourceTabID }),
                        currentIdx != insertionIndex
                    {
                        session.sourceState.moveTab(from: currentIdx, to: insertionIndex)
                    }
                    targetController.tabBarView.setTabDragFeedback(
                        draggingTabID: session.sourceTabID,
                        insertionIndex: nil
                    )
                } else {
                    targetController.tabBarView.setTabDragFeedback(
                        draggingTabID: nil,
                        insertionIndex: insertionIndex
                    )
                }
                session.highlightedTabBarController = targetController
            }

        case .paneTabStrip(let wcID, let paneID, let insertionIndex):
            if let targetController = controller(forID: wcID),
                let paneView = targetController.workspaceGrid.paneView(for: paneID)
            {
                let strip = paneView.paneTabStrip
                if !strip.isHidden, strip.bounds.height > 0 {
                    let draggedID: UUID?
                    if strip === session.sourcePaneTabStrip,
                        case .paneTab(_, _, let paneTabID, _, _, _) = session.kind
                    {
                        draggedID = paneTabID
                    } else {
                        draggedID = nil
                    }
                    strip.setExternalDragFeedback(draggingTabID: draggedID, insertionIndex: insertionIndex)
                    session.highlightedPaneTabStrip = strip
                } else if let paneRect = targetController.workspaceGrid.visiblePaneRectsInGrid().first(where: { $0.paneID == paneID })?.rect {
                    let stripH = PaneTabStripView.preferredHeight
                    let previewRect = NSRect(
                        x: paneRect.minX,
                        y: paneRect.maxY - stripH,
                        width: paneRect.width,
                        height: stripH
                    )
                    targetController.workspaceGrid.updateDockPreview(
                        rect: previewRect,
                        edge: .top,
                        isOuterWrap: false,
                        theme: targetController.state.resolvedTheme
                    )
                    session.highlightedGridController = targetController
                }
            }

        case .splitPane(let wcID, _, let edge, let previewRect):
            if let targetController = controller(forID: wcID) {
                targetController.workspaceGrid.updateDockPreview(
                    rect: previewRect,
                    edge: edge,
                    isOuterWrap: false,
                    theme: targetController.state.resolvedTheme
                )
                session.highlightedGridController = targetController
            }

        case .wrapRoot(let wcID, let edge, let previewRect):
            if let targetController = controller(forID: wcID) {
                targetController.workspaceGrid.updateDockPreview(
                    rect: previewRect,
                    edge: edge,
                    isOuterWrap: true,
                    theme: targetController.state.resolvedTheme
                )
                session.highlightedGridController = targetController
            }

        case .newWindow, .none:
            break
        }

        let showPreviewImage: NSImage?
        switch destination {
        case .tabBar, .paneTabStrip:
            showPreviewImage = nil
        case .splitPane, .wrapRoot, .newWindow, .none:
            showPreviewImage = session.previewSnapshotImage
        }
        ghostWindow.update(
            title: session.dragTitle,
            symbolName: session.dragSymbolName,
            destination: destination,
            isPaneDrag: session.isPaneDrag,
            isPaneTabDrag: session.isPaneTabDrag,
            previewImage: showPreviewImage,
            theme: session.sourceState.resolvedTheme,
            screenPoint: screenPoint,
            anchorOffset: session.anchorOffsetInGhost
        )
    }

    private func executeDrop(destination: TabDragDestination, session: DragSession) {
        switch session.kind {
        case .tab(let sourceTabID, _, let originalTabIndex, let originalActiveTabID, _, _):
            executeTabDrop(
                destination: destination,
                session: session,
                sourceTabID: sourceTabID,
                originalTabIndex: originalTabIndex,
                originalActiveTabID: originalActiveTabID
            )
        case .pane(let sourceTabID, let sourcePaneID, _):
            executePaneDrop(
                destination: destination,
                session: session,
                sourceTabID: sourceTabID,
                sourcePaneID: sourcePaneID
            )
        case .paneTab(let sourceTabID, let sourcePaneID, let paneTabID, _, let originalIndex, let sourceViewMode):
            executePaneTabDrop(
                destination: destination,
                session: session,
                sourceTabID: sourceTabID,
                sourcePaneID: sourcePaneID,
                paneTabID: paneTabID,
                originalIndex: originalIndex,
                sourceViewMode: sourceViewMode
            )
        }
    }

    private func executeTabDrop(
        destination: TabDragDestination,
        session: DragSession,
        sourceTabID: UUID,
        originalTabIndex: Int,
        originalActiveTabID: UUID?
    ) {
        switch destination {
        case .none, .paneTabStrip:
            if session.isPreviewingSiblingForDock, let origActive = originalActiveTabID {
                session.sourceState.selectTab(id: origActive)
            }

        case .tabBar(let wcID, let insertionIndex):
            guard let targetController = controller(forID: wcID) else { break }
            if targetController.state === session.sourceState {
                if let currentIdx = session.sourceState.tabs.firstIndex(where: { $0.id == sourceTabID }),
                    currentIdx != insertionIndex
                {
                    session.sourceState.moveTab(from: currentIdx, to: insertionIndex)
                }
            } else {
                guard let extracted = session.sourceState.extractTab(id: sourceTabID) else { break }
                targetController.state.insertTab(extracted, at: insertionIndex, activate: true)
                targetController.window?.makeKeyAndOrderFront(nil)
                if let sourceController = session.sourceController {
                    GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                }
            }

        case .splitPane(let wcID, let paneID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab
            else { break }
            if targetController.state === session.sourceState {
                session.sourceState.combineTab(
                    sourceTabID: sourceTabID,
                    into: targetTab.id,
                    targetPaneID: paneID,
                    edge: edge,
                    wrapRoot: false
                )
            } else {
                guard let extracted = session.sourceState.extractTab(id: sourceTabID) else { break }
                if targetController.state.combineExternalTab(
                    extracted,
                    into: targetTab.id,
                    targetPaneID: paneID,
                    edge: edge,
                    wrapRoot: false
                ) {
                    targetController.window?.makeKeyAndOrderFront(nil)
                    if let sourceController = session.sourceController {
                        GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                    }
                } else {
                    session.sourceState.insertTab(extracted, at: originalTabIndex, activate: true)
                }
            }

        case .wrapRoot(let wcID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab
            else { break }
            if targetController.state === session.sourceState {
                session.sourceState.combineTab(
                    sourceTabID: sourceTabID,
                    into: targetTab.id,
                    targetPaneID: nil,
                    edge: edge,
                    wrapRoot: true
                )
            } else {
                guard let extracted = session.sourceState.extractTab(id: sourceTabID) else { break }
                if targetController.state.combineExternalTab(
                    extracted,
                    into: targetTab.id,
                    targetPaneID: nil,
                    edge: edge,
                    wrapRoot: true
                ) {
                    targetController.window?.makeKeyAndOrderFront(nil)
                    if let sourceController = session.sourceController {
                        GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                    }
                } else {
                    session.sourceState.insertTab(extracted, at: originalTabIndex, activate: true)
                }
            }

        case .newWindow(let screenPoint):
            guard session.sourceState.tabs.count > 1,
                let extracted = session.sourceState.extractTab(id: sourceTabID)
            else { break }
            let parentRoot = session.sourceState.sharedParent ?? session.sourceState
            _ = GotooWindowManager.shared.createWindow(
                withExtractedTab: extracted,
                nearScreenPoint: screenPoint,
                sourceFrame: session.sourceController?.window?.frame,
                parent: parentRoot
            )
        }
    }

    private func executePaneDrop(
        destination: TabDragDestination,
        session: DragSession,
        sourceTabID: UUID,
        sourcePaneID: UUID
    ) {
        switch destination {
        case .none, .paneTabStrip:
            break

        case .tabBar(let wcID, let insertionIndex):
            guard let targetController = controller(forID: wcID),
                let extracted = session.sourceState.extractPane(id: sourcePaneID, fromTab: sourceTabID)
            else { break }
            targetController.state.insertTab(extracted, at: insertionIndex, activate: true)
            if targetController.state !== session.sourceState {
                targetController.window?.makeKeyAndOrderFront(nil)
            }

        case .splitPane(let wcID, let targetPaneID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab
            else { break }
            if targetController.state === session.sourceState && targetTab.id == sourceTabID {
                session.sourceState.movePane(
                    paneID: sourcePaneID,
                    inTab: sourceTabID,
                    targetPaneID: targetPaneID,
                    edge: edge,
                    wrapRoot: false
                )
            } else {
                guard targetTab.visiblePaneCount + 1 <= WindowTab.maxFreeLayoutPaneCount,
                    let extracted = session.sourceState.extractPane(id: sourcePaneID, fromTab: sourceTabID)
                else { break }
                if targetController.state.combineExternalTab(
                    extracted,
                    into: targetTab.id,
                    targetPaneID: targetPaneID,
                    edge: edge,
                    wrapRoot: false
                ) {
                    if targetController.state !== session.sourceState {
                        targetController.window?.makeKeyAndOrderFront(nil)
                    }
                } else {
                    session.sourceState.insertTab(extracted, at: nil, activate: true)
                }
            }

        case .wrapRoot(let wcID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab
            else { break }
            if targetController.state === session.sourceState && targetTab.id == sourceTabID {
                session.sourceState.movePane(
                    paneID: sourcePaneID,
                    inTab: sourceTabID,
                    targetPaneID: nil,
                    edge: edge,
                    wrapRoot: true
                )
            } else {
                guard targetTab.visiblePaneCount + 1 <= WindowTab.maxFreeLayoutPaneCount,
                    let extracted = session.sourceState.extractPane(id: sourcePaneID, fromTab: sourceTabID)
                else { break }
                if targetController.state.combineExternalTab(
                    extracted,
                    into: targetTab.id,
                    targetPaneID: nil,
                    edge: edge,
                    wrapRoot: true
                ) {
                    if targetController.state !== session.sourceState {
                        targetController.window?.makeKeyAndOrderFront(nil)
                    }
                } else {
                    session.sourceState.insertTab(extracted, at: nil, activate: true)
                }
            }

        case .newWindow(let screenPoint):
            guard let extracted = session.sourceState.extractPane(id: sourcePaneID, fromTab: sourceTabID) else { break }
            let parentRoot = session.sourceState.sharedParent ?? session.sourceState
            _ = GotooWindowManager.shared.createWindow(
                withExtractedTab: extracted,
                nearScreenPoint: screenPoint,
                sourceFrame: session.sourceController?.window?.frame,
                parent: parentRoot
            )
        }
    }

    private func executePaneTabDrop(
        destination: TabDragDestination,
        session: DragSession,
        sourceTabID _: UUID,
        sourcePaneID: UUID,
        paneTabID: UUID,
        originalIndex _: Int,
        sourceViewMode: ViewMode
    ) {
        switch destination {
        case .none:
            break

        case .paneTabStrip(let wcID, let targetPaneID, let insertionIndex):
            guard let targetController = controller(forID: wcID) else { break }
            if targetController.state === session.sourceState {
                let moved = session.sourceState.transferPaneTab(
                    id: paneTabID,
                    fromPane: sourcePaneID,
                    toPane: targetPaneID,
                    at: insertionIndex,
                    activate: true
                )
                if moved {
                    let reloadIDs = targetPaneID == sourcePaneID ? [] : [targetPaneID, sourcePaneID]
                    targetController.refreshAfterPaneTabMutation(reloadingPaneIDs: reloadIDs)
                }
            } else {
                guard let extracted = session.sourceState.extractPaneTab(id: paneTabID, fromPane: sourcePaneID) else { break }
                if targetController.state.insertPaneTab(extracted.tab, intoPane: targetPaneID, at: insertionIndex, activate: true) {
                    targetController.refreshAfterPaneTabMutation(reloadingPaneIDs: [targetPaneID])
                    targetController.window?.makeKeyAndOrderFront(nil)
                    if let sourceController = session.sourceController {
                        sourceController.refreshAfterPaneTabMutation(reloadingPaneIDs: [sourcePaneID])
                        GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                    }
                } else {
                    _ = session.sourceState.insertPaneTab(extracted.tab, intoPane: sourcePaneID, activate: true)
                }
            }

        case .tabBar(let wcID, let insertionIndex):
            guard let targetController = controller(forID: wcID),
                let extracted = session.sourceState.extractPaneTab(id: paneTabID, fromPane: sourcePaneID)
            else { break }
            let promotedTab = targetController.state.makeWindowTab(from: extracted.tab, viewMode: extracted.viewMode)
            targetController.state.insertTab(promotedTab, at: insertionIndex, activate: true)
            let newPaneIDs = promotedTab.activePaneID.map { [$0] } ?? []
            targetController.refreshAfterPaneTabMutation(reloadingPaneIDs: newPaneIDs)
            if targetController.state !== session.sourceState {
                targetController.window?.makeKeyAndOrderFront(nil)
                if let sourceController = session.sourceController {
                    sourceController.refreshAfterPaneTabMutation(reloadingPaneIDs: [sourcePaneID])
                    GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                }
            }

        case .splitPane(let wcID, let targetPaneID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab,
                let extracted = session.sourceState.extractPaneTab(id: paneTabID, fromPane: sourcePaneID)
            else { break }
            let newWindowTab = targetController.state.makeWindowTab(from: extracted.tab, viewMode: extracted.viewMode)
            if targetController.state.combineExternalTab(
                newWindowTab,
                into: targetTab.id,
                targetPaneID: targetPaneID,
                edge: edge,
                wrapRoot: false
            ) {
                var reloadIDs = newWindowTab.activePaneID.map { [$0] } ?? []
                if targetController.state === session.sourceState {
                    reloadIDs.append(sourcePaneID)
                }
                targetController.refreshAfterPaneTabMutation(reloadingPaneIDs: reloadIDs)
                if targetController.state !== session.sourceState {
                    targetController.window?.makeKeyAndOrderFront(nil)
                    if let sourceController = session.sourceController {
                        sourceController.refreshAfterPaneTabMutation(reloadingPaneIDs: [sourcePaneID])
                        GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                    }
                }
            } else {
                _ = session.sourceState.insertPaneTab(extracted.tab, intoPane: sourcePaneID, activate: true)
            }

        case .wrapRoot(let wcID, let edge, _):
            guard let targetController = controller(forID: wcID),
                let targetTab = targetController.state.activeTab,
                let extracted = session.sourceState.extractPaneTab(id: paneTabID, fromPane: sourcePaneID)
            else { break }
            let newWindowTab = targetController.state.makeWindowTab(from: extracted.tab, viewMode: extracted.viewMode)
            if targetController.state.combineExternalTab(
                newWindowTab,
                into: targetTab.id,
                targetPaneID: nil,
                edge: edge,
                wrapRoot: true
            ) {
                var reloadIDs = newWindowTab.activePaneID.map { [$0] } ?? []
                if targetController.state === session.sourceState {
                    reloadIDs.append(sourcePaneID)
                }
                targetController.refreshAfterPaneTabMutation(reloadingPaneIDs: reloadIDs)
                if targetController.state !== session.sourceState {
                    targetController.window?.makeKeyAndOrderFront(nil)
                    if let sourceController = session.sourceController {
                        sourceController.refreshAfterPaneTabMutation(reloadingPaneIDs: [sourcePaneID])
                        GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
                    }
                }
            } else {
                _ = session.sourceState.insertPaneTab(extracted.tab, intoPane: sourcePaneID, activate: true)
            }

        case .newWindow(let screenPoint):
            guard let extracted = session.sourceState.extractPaneTab(id: paneTabID, fromPane: sourcePaneID) else { break }
            let newWindowTab = session.sourceState.makeWindowTab(from: extracted.tab, viewMode: sourceViewMode)
            let parentRoot = session.sourceState.sharedParent ?? session.sourceState
            _ = GotooWindowManager.shared.createWindow(
                withExtractedTab: newWindowTab,
                nearScreenPoint: screenPoint,
                sourceFrame: session.sourceController?.window?.frame,
                parent: parentRoot
            )
            if let sourceController = session.sourceController {
                sourceController.refreshAfterPaneTabMutation(reloadingPaneIDs: [sourcePaneID])
                GotooWindowManager.shared.closeEmptyWindowIfNeeded(sourceController)
            }
        }
    }

    private func cleanupVisualFeedbackAndMonitor() {
        removeEscapeMonitor()
        ghostWindow.orderOut(nil)
        session?.sourceTabBar?.clearTabDragFeedback()
        session?.sourcePaneView?.setDragSourceDimmed(false)
        session?.sourcePaneView?.resetTopDragHandleAfterDrag()
        session?.sourcePaneTabStrip?.clearExternalDragFeedback()
        session?.highlightedTabBarController?.tabBarView.clearTabDragFeedback()
        session?.highlightedPaneTabStrip?.clearExternalDragFeedback()
        session?.highlightedGridController?.workspaceGrid.clearDockPreview()
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated {
                    self?.cancelDrag()
                }
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func controller(forID id: ObjectIdentifier) -> MainWindowController? {
        GotooWindowManager.shared.allControllers.first { ObjectIdentifier($0) == id }
    }
}
