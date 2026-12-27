import AppKit
import Foundation

// MARK: - Press-and-Hold Gesture Tracker

/// Detects a 500ms primary-button press-and-hold on file items while cancelling immediately
/// on pointer drag beyond threshold, early mouse release, double-click, scroll, or key press.
@MainActor
public final class PressAndHoldGestureTracker {
    public static let defaultHoldDuration: TimeInterval = 0.5
    public static let defaultDragThreshold: CGFloat = 5.0

    public let holdDuration: TimeInterval
    public let dragThreshold: CGFloat
    public private(set) var isArmed: Bool = false

    private var originScreenPoint: NSPoint = .zero
    private var onTrigger: (() -> Void)?
    nonisolated(unsafe) private var holdTimer: Timer?
    nonisolated(unsafe) private var localMonitor: Any?

    public init(
        holdDuration: TimeInterval = PressAndHoldGestureTracker.defaultHoldDuration,
        dragThreshold: CGFloat = PressAndHoldGestureTracker.defaultDragThreshold
    ) {
        self.holdDuration = holdDuration
        self.dragThreshold = dragThreshold
    }

    deinit {
        holdTimer?.invalidate()
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    public func beginHold(atScreenPoint point: NSPoint, onTrigger: @escaping () -> Void) {
        cancel()
        originScreenPoint = point
        self.onTrigger = onTrigger
        isArmed = true

        let timer = Timer(timeInterval: holdDuration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fireIfArmed()
            }
        }
        // Schedule in `.common` mode so the timer still fires inside AppKit's `.eventTracking` mouse loop.
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer

        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            guard let self, self.isArmed else { return event }
            switch event.type {
            case .leftMouseDragged:
                self.handlePointerMove(toScreenPoint: NSEvent.mouseLocation)
            default:
                self.cancel()
            }
            return event
        }
    }

    /// Cancels the armed hold if pointer displacement exceeds `dragThreshold`.
    /// Returns `true` if the hold was cancelled.
    @discardableResult
    public func handlePointerMove(toScreenPoint point: NSPoint) -> Bool {
        guard isArmed else { return false }
        let dx = point.x - originScreenPoint.x
        let dy = point.y - originScreenPoint.y
        if hypot(dx, dy) > dragThreshold {
            cancel()
            return true
        }
        return false
    }

    public func cancel() {
        isArmed = false
        onTrigger = nil
        holdTimer?.invalidate()
        holdTimer = nil
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func fireIfArmed() {
        guard isArmed else { return }
        let callback = onTrigger
        cancel()
        callback?()
    }
}

// MARK: - Shared Collection View Base

@MainActor
class FileBrowserCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onFocused: (() -> Void)?
    var onSelectionDidChangeAfterMouse: (() -> Void)?
    var onDropEnded: (() -> Void)?
    var onEmptyDropValidate: ((any NSDraggingInfo) -> NSDragOperation)?
    var onEmptyDropPerform: ((any NSDraggingInfo) -> Bool)?
    var onPressAndHoldItem: ((IndexPath, NSRect) -> Void)?
    let pressAndHoldTracker = PressAndHoldGestureTracker()

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if numberOfSections == 0 {
            return onEmptyDropValidate?(sender) ?? []
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if numberOfSections == 0 {
            return onEmptyDropValidate?(sender) ?? []
        }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if numberOfSections == 0 {
            return onEmptyDropPerform?(sender) ?? false
        }
        return super.performDragOperation(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if NSCollectionView.instancesRespond(to: #selector(NSDraggingDestination.draggingExited(_:))) {
            super.draggingExited(sender)
        }
        onDropEnded?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if NSCollectionView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            super.draggingEnded(sender)
        }
        onDropEnded?()
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if NSCollectionView.instancesRespond(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) {
            super.concludeDragOperation(sender)
        }
        onDropEnded?()
    }

    override func mouseDown(with event: NSEvent) {
        pressAndHoldTracker.cancel()
        onFocused?()
        let before = selectionIndexPaths

        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if event.clickCount == 1, modifiers.isEmpty, onPressAndHoldItem != nil {
            let pt = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: pt) {
                pressAndHoldTracker.beginHold(atScreenPoint: NSEvent.mouseLocation) { [weak self] in
                    guard let self else { return }
                    if !self.selectionIndexPaths.contains(ip) {
                        self.selectionIndexPaths = [ip]
                        self.delegate?.collectionView?(self, didSelectItemsAt: [ip])
                    }
                    let itemRect =
                        self.layoutAttributesForItem(at: ip)?.frame
                        ?? self.item(at: ip)?.view.frame
                        ?? NSRect(origin: pt, size: NSSize(width: 24, height: 24))
                    let winRect = self.convert(itemRect, to: nil)
                    let screenRect = self.window?.convertToScreen(winRect) ?? winRect
                    self.onPressAndHoldItem?(ip, screenRect)
                }
            }
        }

        super.mouseDown(with: event)
        pressAndHoldTracker.cancel()
        if selectionIndexPaths != before {
            onSelectionDidChangeAfterMouse?()
        }
        if event.clickCount == 2 {
            let pt = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: pt) {
                onDoubleClickItem?(ip)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onFocused?()
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt) {
            if !selectionIndexPaths.contains(ip) {
                selectionIndexPaths = [ip]
                delegate?.collectionView?(self, didSelectItemsAt: [ip])
            }
        } else {
            deselectAll(nil)
        }
        return super.menu(for: event)
    }
}

// MARK: - Shared Table View Base

@MainActor
class FileBrowserTableView: NSTableView, NSSpringLoadingDestination {
    var onKeyAction: ((NSEvent) -> Bool)?
    var onBecameFirstResponder: (() -> Void)?
    var onResignFirstResponder: (() -> Void)?
    var onDropEnded: (() -> Void)?
    var isBlankRowPoint: ((Int, NSPoint) -> Bool)?
    var onPressAndHoldRow: ((Int, NSRect) -> Void)?
    weak var springLoadingDestination: (any NSSpringLoadingDestination)?
    let marqueeController = TableMarqueeSelectionController()
    let pressAndHoldTracker = PressAndHoldGestureTracker()

    override func reloadData() {
        let hadSelection = !selectedRowIndexes.isEmpty
        super.reloadData()
        if !hadSelection || numberOfRows == 0 {
            marqueeController.resetAnchor()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onBecameFirstResponder?() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onResignFirstResponder?() }
        return ok
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if NSTableView.instancesRespond(to: #selector(NSDraggingDestination.draggingExited(_:))) {
            super.draggingExited(sender)
        }
        onDropEnded?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if NSTableView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            super.draggingEnded(sender)
        }
        onDropEnded?()
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if NSTableView.instancesRespond(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) {
            super.concludeDragOperation(sender)
        }
        onDropEnded?()
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        springLoadingDestination?.springLoadingEntered?(draggingInfo) ?? []
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        springLoadingDestination?.springLoadingUpdated?(draggingInfo) ?? []
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingHighlightChanged(draggingInfo)
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingActivated(activated, draggingInfo: draggingInfo)
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingDestination?.springLoadingExited?(draggingInfo)
    }

    override func mouseDown(with event: NSEvent) {
        pressAndHoldTracker.cancel()
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        onBecameFirstResponder?()
        if marqueeController.handleMouseDown(
            in: self, event: event,
            isBlankRowPoint: { [weak self] row, pt in
                self?.isBlankRowPoint?(row, pt) ?? false
            })
        {
            return
        }

        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if event.clickCount == 1, modifiers.isEmpty, onPressAndHoldRow != nil {
            let pt = convert(event.locationInWindow, from: nil)
            let row = self.row(at: pt)
            if row >= 0, !(isBlankRowPoint?(row, pt) ?? false) {
                pressAndHoldTracker.beginHold(atScreenPoint: NSEvent.mouseLocation) { [weak self] in
                    guard let self, row >= 0, row < self.numberOfRows else { return }
                    if !self.selectedRowIndexes.contains(row) {
                        self.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    }
                    let rowRect = self.rect(ofRow: row)
                    let winRect = self.convert(rowRect, to: nil)
                    let screenRect = self.window?.convertToScreen(winRect) ?? winRect
                    self.onPressAndHoldRow?(row, screenRect)
                }
            }
        }

        super.mouseDown(with: event)
        pressAndHoldTracker.cancel()
        if selectedRowIndexes.count == 1, let single = selectedRowIndexes.first {
            marqueeController.noteSingleRowSelection(single)
        } else if selectedRowIndexes.isEmpty {
            marqueeController.resetAnchor()
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKeyAction?(event) == true { return }
        super.keyDown(with: event)
    }
}

// MARK: - Table Row Hover Tracking

@MainActor
protocol HoverableRowView: NSTableRowView {
    var isHovered: Bool { get set }
}

struct TableRowHoverResolution: Equatable {
    let hoveredRow: Int
    let notifiedRow: Int

    init(hoveredRow: Int, notifiedRow: Int? = nil) {
        self.hoveredRow = hoveredRow
        self.notifiedRow = notifiedRow ?? hoveredRow
    }

    static let none = TableRowHoverResolution(hoveredRow: -1, notifiedRow: -1)
}

@MainActor
final class TableRowHoverController: NSObject {
    private weak var tableView: NSTableView?
    private(set) var hoveredRow: Int = -1
    private var hoverTrackingArea: NSTrackingArea?
    private weak var observedWindow: NSWindow?
    private weak var observedClipView: NSClipView?

    var resolveHover: ((NSTableView, Int, NSPoint) -> TableRowHoverResolution)?
    var onHoverRowChanged: ((Int) -> Void)?
    var onHoverExited: (() -> Void)?

    init(tableView: NSTableView) {
        self.tableView = tableView
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func updateTrackingAreas() {
        guard let tableView else { return }
        if let existing = hoverTrackingArea {
            tableView.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: tableView.bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: tableView,
            userInfo: nil
        )
        tableView.addTrackingArea(area)
        hoverTrackingArea = area
    }

    func handleSuperviewChanged() {
        if let oldClip = observedClipView {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: oldClip)
            observedClipView = nil
        }
        if let clip = tableView?.superview as? NSClipView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleScrollHoverInvalidation(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )
            observedClipView = clip
        }
        clearHover()
    }

    func handleWindowWillChange(to newWindow: NSWindow?) {
        if let oldWin = observedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: oldWin)
            observedWindow = nil
        }
        if let newWindow {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowResignHoverInvalidation(_:)),
                name: NSWindow.didResignKeyNotification,
                object: newWindow
            )
            observedWindow = newWindow
        }
        clearHover()
    }

    func handleMouseEvent(_ event: NSEvent) {
        guard let tableView else { return }
        let pt = tableView.convert(event.locationInWindow, from: nil)
        updateHover(at: pt)
    }

    func updateHover(at pointInTable: NSPoint) {
        guard let tableView else { return }
        let candidate = tableView.row(at: pointInTable)
        let resolution: TableRowHoverResolution
        if let resolveHover {
            resolution = resolveHover(tableView, candidate, pointInTable)
        } else if candidate >= 0,
            tableView.rowView(atRow: candidate, makeIfNecessary: false) is any HoverableRowView
        {
            resolution = TableRowHoverResolution(hoveredRow: candidate)
        } else {
            resolution = .none
        }
        setHoveredRow(resolution.hoveredRow)
        onHoverRowChanged?(resolution.notifiedRow)
    }

    func handleMouseExited() {
        clearHover()
        onHoverExited?()
    }

    func setHoveredRow(_ newRow: Int) {
        guard hoveredRow != newRow else { return }
        let oldRow = hoveredRow
        hoveredRow = newRow
        guard let tableView else { return }
        if oldRow >= 0, oldRow < tableView.numberOfRows,
            let oldRV = tableView.rowView(atRow: oldRow, makeIfNecessary: false) as? any HoverableRowView
        {
            oldRV.isHovered = false
        }
        if newRow >= 0, newRow < tableView.numberOfRows,
            let newRV = tableView.rowView(atRow: newRow, makeIfNecessary: false) as? any HoverableRowView
        {
            newRV.isHovered = true
        }
    }

    func clearHover() {
        setHoveredRow(-1)
    }

    @objc private func handleScrollHoverInvalidation(_ notification: Notification) {
        clearHover()
    }

    @objc private func handleWindowResignHoverInvalidation(_ notification: Notification) {
        clearHover()
        onHoverExited?()
    }
}

// MARK: - Spring-Loading Bridge

@MainActor
final class SpringLoadingBridge<Target: Equatable>: NSObject, NSSpringLoadingDestination {
    private var state = SpringLoadingState<Target>()
    private let resolveTarget: (any NSDraggingInfo) -> Target?
    private let onRefresh: () -> Void
    private let onActivate: (Target) -> Void
    private let continuous: Bool
    private let refreshOnEnter: Bool
    private let refreshOnEmptyExit: Bool
    private let exitBeforeActivate: Bool

    var target: Target? { state.target }
    var highlight: NSSpringLoadingHighlight { state.highlight }
    var isActivated: Bool { state.isActivated }

    init(
        continuous: Bool = false,
        refreshOnEnter: Bool = true,
        refreshOnEmptyExit: Bool = true,
        exitBeforeActivate: Bool = false,
        resolveTarget: @escaping (any NSDraggingInfo) -> Target?,
        onRefresh: @escaping () -> Void,
        onActivate: @escaping (Target) -> Void
    ) {
        self.continuous = continuous
        self.refreshOnEnter = refreshOnEnter
        self.refreshOnEmptyExit = refreshOnEmptyExit
        self.exitBeforeActivate = exitBeforeActivate
        self.resolveTarget = resolveTarget
        self.onRefresh = onRefresh
        self.onActivate = onActivate
        super.init()
    }

    @discardableResult
    func exit() -> Bool {
        state.exit()
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = resolveTarget(draggingInfo)
        let options = state.enter(target: target, continuous: continuous)
        if refreshOnEnter {
            onRefresh()
        }
        return options
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = resolveTarget(draggingInfo)
        let (options, targetChanged) = state.update(target: target, continuous: continuous)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            onRefresh()
        }
        return options
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if state.updateHighlight(draggingInfo.springLoadingHighlight) {
            onRefresh()
        }
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let activatedTarget = state.activate(activated)
        if exitBeforeActivate {
            guard let activatedTarget else { return }
            state.exit()
            onRefresh()
            onActivate(activatedTarget)
        } else {
            onRefresh()
            if let activatedTarget {
                onActivate(activatedTarget)
            }
        }
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        let hadState = state.exit()
        if hadState || refreshOnEmptyExit {
            onRefresh()
        }
    }
}
