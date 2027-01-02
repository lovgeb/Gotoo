import AppKit
import Foundation
import GotooAI

// MARK: - 视图 / 排序 / 布局枚举

/// Gotoo 核心视图模式（列表 / 图标 / 画廊 / 分栏 / 第五视图：空间语义）。
public enum ViewMode: String, CaseIterable, LegacyRawValueDecodable {
    case list
    case icons
    case gallery
    case columns
    case spatial

    public static let legacyRawValues: [String: Self] = [
        "列表": .list,
        "图标": .icons,
        "画廊": .gallery,
        "分栏": .columns,
        "空间": .spatial,
    ]

    public var localizedTitle: String {
        switch self {
        case .list: return GotooL10n.text("enum.viewMode.list", defaultValue: "List")
        case .icons: return GotooL10n.text("enum.viewMode.icons", defaultValue: "Icons")
        case .gallery: return GotooL10n.text("enum.viewMode.gallery", defaultValue: "Gallery")
        case .columns: return GotooL10n.text("enum.viewMode.columns", defaultValue: "Columns")
        case .spatial: return GotooL10n.text("enum.viewMode.spatial", defaultValue: "Spatial")
        }
    }

    public var symbol: String {
        switch self {
        case .list: return "list.bullet"
        case .icons: return "square.grid.2x2"
        case .gallery: return "photo.stack"
        case .columns: return "rectangle.split.3x1"
        case .spatial: return "sparkles.rectangle.stack"
        }
    }

    public var toolTip: String {
        switch self {
        case .list: return "列表视图 (⌘1)"
        case .icons: return "图标视图 (⌘2)"
        case .gallery: return "画廊视图 (⌘3)"
        case .columns: return "分栏视图 (⌘4)"
        case .spatial: return "空间语义视图 (⌘5)"
        }
    }

    public var shortcutActionID: ShortcutActionID {
        switch self {
        case .list: return .viewList
        case .icons: return .viewIcons
        case .gallery: return .viewGallery
        case .columns: return .viewColumns
        case .spatial: return .viewSpatial
        }
    }

    @MainActor
    public func liveToolTip() -> String {
        let base: String
        switch self {
        case .list: base = "列表视图"
        case .icons: base = "图标视图"
        case .gallery: base = "画廊视图"
        case .columns: base = "分栏视图"
        case .spatial: base = "空间语义视图"
        }
        return GotooTooltipController.tooltipText(base, action: shortcutActionID)
    }
}

public enum SortKey: String, CaseIterable, LegacyRawValueDecodable {
    case name
    case kind
    case fileExtension
    case size
    case sizeOnDisk
    case date
    case created
    case dateAdded
    case tag

    public static let legacyRawValues: [String: Self] = [
        "名称": .name,
        "类型": .kind,
        "扩展名": .fileExtension,
        "大小": .size,
        "占用空间": .sizeOnDisk,
        "修改时间": .date,
        "修改日期": .date,
        "创建时间": .created,
        "添加时间": .dateAdded,
        "标签": .tag,
    ]

    public var localizedTitle: String {
        switch self {
        case .name: return GotooL10n.text("enum.sortKey.name", defaultValue: "Name")
        case .kind: return GotooL10n.text("enum.sortKey.kind", defaultValue: "Kind")
        case .fileExtension: return GotooL10n.text("enum.sortKey.fileExtension", defaultValue: "Extension")
        case .size: return GotooL10n.text("enum.sortKey.size", defaultValue: "Size")
        case .sizeOnDisk: return GotooL10n.text("enum.sortKey.sizeOnDisk", defaultValue: "Size on Disk")
        case .date: return GotooL10n.text("enum.sortKey.date", defaultValue: "Date Modified")
        case .created: return GotooL10n.text("enum.sortKey.created", defaultValue: "Date Created")
        case .dateAdded: return GotooL10n.text("enum.sortKey.dateAdded", defaultValue: "Date Added")
        case .tag: return GotooL10n.text("enum.sortKey.tag", defaultValue: "Tags")
        }
    }

    /// 切换到新排序维度时的智能默认升降序（时间/大小默认降序，名称/类型/扩展名/标签默认升序）。
    public var defaultAscending: Bool {
        switch self {
        case .name, .kind, .fileExtension, .tag:
            return true
        case .size, .sizeOnDisk, .date, .created, .dateAdded:
            return false
        }
    }

    public var ascendingLabel: String {
        switch self {
        case .name, .kind, .fileExtension, .tag:
            return "升序 (A → Z)"
        case .size, .sizeOnDisk:
            return "升序 (小 → 大)"
        case .date, .created, .dateAdded:
            return "升序 (旧 → 新)"
        }
    }

    public var descendingLabel: String {
        switch self {
        case .name, .kind, .fileExtension, .tag:
            return "降序 (Z → A)"
        case .size, .sizeOnDisk:
            return "降序 (大 → 小)"
        case .date, .created, .dateAdded:
            return "降序 (新 → 旧)"
        }
    }

    public var listColumnID: String? {
        switch self {
        case .name: return "name"
        case .kind: return "kind"
        case .fileExtension: return nil
        case .size: return "size"
        case .sizeOnDisk: return "sizeOnDisk"
        case .date: return "date"
        case .created: return "created"
        case .dateAdded: return "dateAdded"
        case .tag: return "tags"
        }
    }

    public var symbolName: String {
        switch self {
        case .name: return "textformat.abc"
        case .kind: return "doc.text"
        case .fileExtension: return "chevron.left.forwardslash.chevron.right"
        case .size: return "internaldrive"
        case .sizeOnDisk: return "externaldrive"
        case .date: return "clock"
        case .created: return "calendar.badge.plus"
        case .dateAdded: return "tray.and.arrow.down"
        case .tag: return "tag"
        }
    }
}

public enum FolderPlacement: String, CaseIterable, LegacyRawValueDecodable {
    case top
    case mixed
    case bottom

    public static let legacyRawValues: [String: Self] = [
        "文件夹置顶": .top,
        "与文件混合": .mixed,
        "文件夹置底": .bottom,
    ]

    public var localizedTitle: String {
        switch self {
        case .top: return GotooL10n.text("enum.folderPlacement.top", defaultValue: "Folders on Top")
        case .mixed: return GotooL10n.text("enum.folderPlacement.mixed", defaultValue: "Mixed with Files")
        case .bottom: return GotooL10n.text("enum.folderPlacement.bottom", defaultValue: "Folders at Bottom")
        }
    }
}

public enum GroupByKey: String, CaseIterable, LegacyRawValueDecodable {
    case none
    case kind
    case fileExtension
    case date
    case created
    case dateAdded
    case size
    case tag

    public static let legacyRawValues: [String: Self] = [
        "不分组": .none,
        "类型": .kind,
        "种类": .kind,
        "扩展名": .fileExtension,
        "修改时间": .date,
        "创建时间": .created,
        "添加时间": .dateAdded,
        "大小": .size,
        "标签": .tag,
    ]

    public var localizedTitle: String {
        switch self {
        case .none: return GotooL10n.text("enum.groupByKey.none", defaultValue: "None")
        case .kind: return GotooL10n.text("enum.groupByKey.kind", defaultValue: "Kind")
        case .fileExtension: return GotooL10n.text("enum.groupByKey.fileExtension", defaultValue: "Extension")
        case .date: return GotooL10n.text("enum.groupByKey.date", defaultValue: "Date Modified")
        case .created: return GotooL10n.text("enum.groupByKey.created", defaultValue: "Date Created")
        case .dateAdded: return GotooL10n.text("enum.groupByKey.dateAdded", defaultValue: "Date Added")
        case .size: return GotooL10n.text("enum.groupByKey.size", defaultValue: "Size")
        case .tag: return GotooL10n.text("enum.groupByKey.tag", defaultValue: "Tags")
        }
    }

    public var symbolName: String {
        switch self {
        case .none: return "line.3.horizontal"
        case .kind: return "doc.text"
        case .fileExtension: return "chevron.left.forwardslash.chevron.right"
        case .date: return "clock"
        case .created: return "calendar.badge.plus"
        case .dateAdded: return "tray.and.arrow.down"
        case .size: return "internaldrive"
        case .tag: return "tag"
        }
    }
}

public struct FolderSortPreference: Codable, Equatable, Sendable {
    public var sortKey: SortKey
    public var sortAscending: Bool
    public var groupBy: GroupByKey
    public var viewMode: ViewMode?
    public var alwaysOpenInViewMode: Bool?
    public var iconScaleLevel: Int?
    public var visibleListColumns: [String]?
    public var calculateAllFolderSizes: Bool?

    public init(
        sortKey: SortKey = .dateAdded,
        sortAscending: Bool = false,
        groupBy: GroupByKey = .dateAdded,
        viewMode: ViewMode? = nil,
        alwaysOpenInViewMode: Bool? = nil,
        iconScaleLevel: Int? = nil,
        visibleListColumns: [String]? = nil,
        calculateAllFolderSizes: Bool? = nil
    ) {
        self.sortKey = sortKey
        self.sortAscending = sortAscending
        self.groupBy = groupBy
        self.viewMode = viewMode
        self.alwaysOpenInViewMode = alwaysOpenInViewMode
        self.iconScaleLevel = iconScaleLevel.map { max(-2, min(4, $0)) }
        if let cols = visibleListColumns, !cols.isEmpty {
            self.visibleListColumns = cols
        } else {
            self.visibleListColumns = nil
        }
        self.calculateAllFolderSizes = calculateAllFolderSizes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sortKey = try c.decodeIfPresent(SortKey.self, forKey: .sortKey) ?? .dateAdded
        sortAscending = try c.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? sortKey.defaultAscending
        groupBy = try c.decodeIfPresent(GroupByKey.self, forKey: .groupBy) ?? .dateAdded
        viewMode = try c.decodeIfPresent(ViewMode.self, forKey: .viewMode)
        alwaysOpenInViewMode = try c.decodeIfPresent(Bool.self, forKey: .alwaysOpenInViewMode)
        if let decodedScale = try c.decodeIfPresent(Int.self, forKey: .iconScaleLevel) {
            iconScaleLevel = max(-2, min(4, decodedScale))
        } else {
            iconScaleLevel = nil
        }
        if let decodedColumns = try c.decodeIfPresent([String].self, forKey: .visibleListColumns), !decodedColumns.isEmpty {
            visibleListColumns = decodedColumns
        } else {
            visibleListColumns = nil
        }
        calculateAllFolderSizes = try c.decodeIfPresent(Bool.self, forKey: .calculateAllFolderSizes)
    }
}

public struct FileEntryGroup: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let entries: [FileEntry]

    public init(id: String, title: String, entries: [FileEntry]) {
        self.id = id
        self.title = title
        self.entries = entries
    }
}

public enum PaneLayout: String, CaseIterable, LegacyRawValueDecodable {
    case single
    case vertical
    case horizontal
    case quartered
    case leftOneRightTwo
    case leftTwoRightOne
    case topOneBottomTwo
    case topTwoBottomOne

    public static let legacyRawValues: [String: Self] = [
        "单窗格": .single,
        "垂直双栏": .vertical,
        "水平双栏": .horizontal,
        "四分屏": .quartered,
        "三分屏（左一右二）": .leftOneRightTwo,
        "三分屏（左二右一）": .leftTwoRightOne,
        "三分屏（上一下二）": .topOneBottomTwo,
        "三分屏（上二下一）": .topTwoBottomOne,
    ]

    public var localizedTitle: String {
        switch self {
        case .single: return GotooL10n.text("enum.paneLayout.single", defaultValue: "Single Pane")
        case .vertical: return GotooL10n.text("enum.paneLayout.vertical", defaultValue: "Vertical Split")
        case .horizontal: return GotooL10n.text("enum.paneLayout.horizontal", defaultValue: "Horizontal Split")
        case .quartered: return GotooL10n.text("enum.paneLayout.quartered", defaultValue: "Quad Grid")
        case .leftOneRightTwo: return GotooL10n.text("enum.paneLayout.leftOneRightTwo", defaultValue: "Triple (1 Left, 2 Right)")
        case .leftTwoRightOne: return GotooL10n.text("enum.paneLayout.leftTwoRightOne", defaultValue: "Triple (2 Left, 1 Right)")
        case .topOneBottomTwo: return GotooL10n.text("enum.paneLayout.topOneBottomTwo", defaultValue: "Triple (1 Top, 2 Bottom)")
        case .topTwoBottomOne: return GotooL10n.text("enum.paneLayout.topTwoBottomOne", defaultValue: "Triple (2 Top, 1 Bottom)")
        }
    }

    public var symbol: String {
        switch self {
        case .single: return "gotoo.pane.split.1"
        case .vertical: return "gotoo.pane.split.2v"
        case .horizontal: return "gotoo.pane.split.2h"
        case .quartered: return "gotoo.pane.split.2x2"
        case .leftOneRightTwo: return "gotoo.pane.split.1l2r"
        case .leftTwoRightOne: return "gotoo.pane.split.2l1r"
        case .topOneBottomTwo: return "gotoo.pane.split.1t2b"
        case .topTwoBottomOne: return "gotoo.pane.split.2t1b"
        }
    }

    public var paneCount: Int {
        switch self {
        case .single: return 1
        case .vertical, .horizontal: return 2
        case .leftOneRightTwo, .leftTwoRightOne, .topOneBottomTwo, .topTwoBottomOne: return 3
        case .quartered: return 4
        }
    }

    public var displayName: String {
        switch self {
        case .leftOneRightTwo, .leftTwoRightOne, .topOneBottomTwo, .topTwoBottomOne:
            return "三分屏"
        case .single, .vertical, .horizontal, .quartered:
            return rawValue
        }
    }
}

public enum PaneSplitAxis: String, Codable, Sendable, Hashable {
    /// Arranges children side-by-side (left to right, vertical divider in NSSplitView).
    case horizontal
    /// Arranges children stacked (top to bottom, horizontal divider in NSSplitView).
    case vertical
}

public enum PaneDropEdge: String, Codable, Sendable, Hashable, CaseIterable {
    case left
    case right
    case top
    case bottom

    public var axis: PaneSplitAxis {
        switch self {
        case .left, .right:
            return .horizontal
        case .top, .bottom:
            return .vertical
        }
    }

    public var placesNewPaneFirst: Bool {
        switch self {
        case .left, .top:
            return true
        case .right, .bottom:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .left:
            return "左侧分屏"
        case .right:
            return "右侧分屏"
        case .top:
            return "上方分屏"
        case .bottom:
            return "下方分屏"
        }
    }

    public var outerDisplayName: String {
        switch self {
        case .left:
            return "左侧整栏分屏"
        case .right:
            return "右侧整栏分屏"
        case .top:
            return "顶部整栏分屏"
        case .bottom:
            return "底部整栏分屏"
        }
    }
}

public indirect enum PaneSplitNode: Codable, Equatable, Hashable, Sendable {
    case leaf(UUID)
    case split(axis: PaneSplitAxis, ratio: Double, first: PaneSplitNode, second: PaneSplitNode)

    public static func clampedRatio(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, 0.15), 0.85)
    }

    public static func fromPreset(_ layout: PaneLayout, paneIDs: [UUID]) -> PaneSplitNode? {
        guard let firstID = paneIDs.first else { return nil }
        guard paneIDs.count > 1 else { return .leaf(firstID) }

        switch layout {
        case .single:
            return .leaf(firstID)
        case .vertical:
            return .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .horizontal:
            return .split(axis: .vertical, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .leftOneRightTwo:
            if paneIDs.count >= 3 {
                return .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .leaf(firstID),
                    second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneIDs[1]), second: .leaf(paneIDs[2]))
                )
            }
            return .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .leftTwoRightOne:
            if paneIDs.count >= 3 {
                return .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .split(axis: .vertical, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1])),
                    second: .leaf(paneIDs[2])
                )
            }
            return .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .topOneBottomTwo:
            if paneIDs.count >= 3 {
                return .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .leaf(firstID),
                    second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneIDs[1]), second: .leaf(paneIDs[2]))
                )
            }
            return .split(axis: .vertical, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .topTwoBottomOne:
            if paneIDs.count >= 3 {
                return .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1])),
                    second: .leaf(paneIDs[2])
                )
            }
            return .split(axis: .vertical, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        case .quartered:
            if paneIDs.count >= 4 {
                return .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1])),
                    second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneIDs[2]), second: .leaf(paneIDs[3]))
                )
            }
            if paneIDs.count >= 3 {
                return .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .leaf(firstID),
                    second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneIDs[1]), second: .leaf(paneIDs[2]))
                )
            }
            return .split(axis: .horizontal, ratio: 0.5, first: .leaf(firstID), second: .leaf(paneIDs[1]))
        }
    }

    public var leafPaneIDs: [UUID] {
        switch self {
        case .leaf(let id):
            return [id]
        case .split(_, _, let first, let second):
            return first.leafPaneIDs + second.leafPaneIDs
        }
    }

    public var leafCount: Int {
        switch self {
        case .leaf:
            return 1
        case .split(_, _, let first, let second):
            return first.leafCount + second.leafCount
        }
    }

    public var signature: String {
        switch self {
        case .leaf(let id):
            return "L:\(id.uuidString)"
        case .split(let axis, let ratio, let first, let second):
            let tag = axis == .horizontal ? "H" : "V"
            let ratioTag = Int((Self.clampedRatio(ratio) * 100).rounded())
            return "\(tag):\(ratioTag)(\(first.signature)|\(second.signature))"
        }
    }

    public func contains(paneID: UUID) -> Bool {
        switch self {
        case .leaf(let id):
            return id == paneID
        case .split(_, _, let first, let second):
            return first.contains(paneID: paneID) || second.contains(paneID: paneID)
        }
    }

    public func inserting(
        subtree: PaneSplitNode,
        relativeTo targetPaneID: UUID,
        edge: PaneDropEdge,
        ratio: Double = 0.5
    ) -> PaneSplitNode? {
        let clamped = Self.clampedRatio(ratio)
        switch self {
        case .leaf(let id):
            guard id == targetPaneID else { return nil }
            return edge.placesNewPaneFirst
                ? .split(axis: edge.axis, ratio: clamped, first: subtree, second: .leaf(id))
                : .split(axis: edge.axis, ratio: clamped, first: .leaf(id), second: subtree)
        case .split(let axis, let existingRatio, let first, let second):
            if let updatedFirst = first.inserting(subtree: subtree, relativeTo: targetPaneID, edge: edge, ratio: clamped) {
                return .split(axis: axis, ratio: existingRatio, first: updatedFirst, second: second)
            }
            if let updatedSecond = second.inserting(subtree: subtree, relativeTo: targetPaneID, edge: edge, ratio: clamped) {
                return .split(axis: axis, ratio: existingRatio, first: first, second: updatedSecond)
            }
            return nil
        }
    }

    public func wrappingRoot(with subtree: PaneSplitNode, edge: PaneDropEdge, ratio: Double = 0.5) -> PaneSplitNode {
        let clamped = Self.clampedRatio(ratio)
        return edge.placesNewPaneFirst
            ? .split(axis: edge.axis, ratio: clamped, first: subtree, second: self)
            : .split(axis: edge.axis, ratio: clamped, first: self, second: subtree)
    }

    public func removing(paneID: UUID) -> PaneSplitNode? {
        switch self {
        case .leaf(let id):
            return id == paneID ? nil : self
        case .split(let axis, let ratio, let first, let second):
            let nextFirst = first.removing(paneID: paneID)
            let nextSecond = second.removing(paneID: paneID)
            switch (nextFirst, nextSecond) {
            case (nil, nil):
                return nil
            case (nil, let right?):
                return right
            case (let left?, nil):
                return left
            case (let left?, let right?):
                return .split(axis: axis, ratio: ratio, first: left, second: right)
            }
        }
    }

    public func matchingPresetLayout() -> PaneLayout? {
        switch self {
        case .leaf:
            return .single
        case .split(.horizontal, _, .leaf, .leaf):
            return .vertical
        case .split(.vertical, _, .leaf, .leaf):
            return .horizontal
        case .split(.horizontal, _, .leaf, .split(.vertical, _, .leaf, .leaf)):
            return .leftOneRightTwo
        case .split(.horizontal, _, .split(.vertical, _, .leaf, .leaf), .leaf):
            return .leftTwoRightOne
        case .split(.vertical, _, .leaf, .split(.horizontal, _, .leaf, .leaf)):
            return .topOneBottomTwo
        case .split(.vertical, _, .split(.horizontal, _, .leaf, .leaf), .leaf):
            return .topTwoBottomOne
        case .split(.vertical, _, .split(.horizontal, _, .leaf, .leaf), .split(.horizontal, _, .leaf, .leaf)),
            .split(.horizontal, _, .split(.vertical, _, .leaf, .leaf), .split(.vertical, _, .leaf, .leaf)):
            return .quartered
        default:
            return nil
        }
    }

    public func remappingPaneIDs(_ mapping: [UUID: UUID]) -> PaneSplitNode {
        switch self {
        case .leaf(let id):
            return .leaf(mapping[id] ?? id)
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis,
                ratio: ratio,
                first: first.remappingPaneIDs(mapping),
                second: second.remappingPaneIDs(mapping)
            )
        }
    }
}

public enum SearchScope: String, CaseIterable, LegacyRawValueDecodable {
    case currentFolder
    case semantic
    case spotlight
    case remote

    public static let legacyRawValues: [String: Self] = [
        "当前目录": .currentFolder,
        "语义索引": .semantic,
        "全盘 Spotlight": .spotlight,
        "远程": .remote,
    ]

    public var localizedTitle: String {
        switch self {
        case .currentFolder: return GotooL10n.text("enum.searchScope.currentFolder", defaultValue: "Current Folder")
        case .semantic: return GotooL10n.text("enum.searchScope.semantic", defaultValue: "Semantic Index")
        case .spotlight: return GotooL10n.text("enum.searchScope.spotlight", defaultValue: "Spotlight (All Disks)")
        case .remote: return GotooL10n.text("enum.searchScope.remote", defaultValue: "Remote")
        }
    }

    public var shortLabel: String {
        switch self {
        case .currentFolder:
            return GotooL10n.text("enum.searchScope.short.currentFolder", defaultValue: "Current")
        case .semantic:
            return GotooL10n.text("enum.searchScope.short.semantic", defaultValue: "Semantic")
        case .spotlight:
            return GotooL10n.text("enum.searchScope.short.spotlight", defaultValue: "All Disks")
        case .remote:
            return GotooL10n.text("enum.searchScope.short.remote", defaultValue: "Remote")
        }
    }
}

public enum PaneSearchBackend: String, Equatable, Hashable, Sendable {
    case local
    case remote
    case cloud
    case archive

    public var availableScopes: [SearchScope] {
        switch self {
        case .local:
            return [.currentFolder, .spotlight, .semantic]
        case .remote, .cloud:
            return [.remote]
        case .archive:
            return [.currentFolder]
        }
    }

    public var allowsScopeSelection: Bool {
        self == .local
    }

    public var allowsMatchContent: Bool {
        self == .local || self == .remote
    }

    public func normalizedScope(_ scope: SearchScope) -> SearchScope {
        switch self {
        case .local:
            return scope == .remote ? .currentFolder : scope
        case .remote, .cloud:
            return .remote
        case .archive:
            return .currentFolder
        }
    }
}

// MARK: - 云存储与磁盘卷模型

public enum CloudProviderKind: String, CaseIterable, LegacyRawValueDecodable {
    case googleDrive
    case cloud123
    case dropbox
    case oneDrive

    public static let legacyRawValues: [String: Self] = [
        "Google Drive": .googleDrive,
        "123云盘": .cloud123,
        "Dropbox": .dropbox,
        "OneDrive": .oneDrive,
    ]

    public var localizedTitle: String {
        switch self {
        case .googleDrive: return GotooL10n.text("enum.cloudProvider.googleDrive", defaultValue: "Google Drive")
        case .cloud123: return GotooL10n.text("enum.cloudProvider.cloud123", defaultValue: "123 Pan")
        case .dropbox: return GotooL10n.text("enum.cloudProvider.dropbox", defaultValue: "Dropbox")
        case .oneDrive: return GotooL10n.text("enum.cloudProvider.oneDrive", defaultValue: "OneDrive")
        }
    }

    public var displayName: String { localizedTitle }

    public var urlHost: String {
        switch self {
        case .googleDrive: return "gdrive"
        case .cloud123: return "123pan"
        case .dropbox: return "dropbox"
        case .oneDrive: return "onedrive"
        }
    }

    public var symbolName: String {
        switch self {
        case .googleDrive: return "externaldrive.badge.icloud"
        case .cloud123: return "icloud.and.arrow.up.fill"
        case .dropbox: return "shippingbox.fill"
        case .oneDrive: return "cloud.fill"
        }
    }

    public var rootFolderID: String {
        switch self {
        case .googleDrive: return "root"
        case .cloud123: return "0"
        case .dropbox: return "root"
        case .oneDrive: return "root"
        }
    }
}

public enum CloudSyncState: Equatable, Hashable, Sendable {
    case local
    case cloudOnly
    case materialized
    case downloading(Double?)
    case uploading(Double?)
    case conflict
    case error(String?)

    public var displayLabel: String {
        switch self {
        case .local:
            return "本地"
        case .cloudOnly:
            return "仅云端"
        case .materialized:
            return "已下载到本地"
        case .downloading(let progress):
            if let progress {
                let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
                return "正在下载 \(pct)%"
            }
            return "正在下载"
        case .uploading(let progress):
            if let progress {
                let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
                return "正在上传 \(pct)%"
            }
            return "正在上传"
        case .conflict:
            return "存在同步冲突"
        case .error(let message):
            if let message, !message.isEmpty {
                return "同步错误：\(message)"
            }
            return "同步错误"
        }
    }

    public var tooltipText: String {
        switch self {
        case .local:
            return "本地文件"
        case .cloudOnly:
            return "仅保存在云端，不占用本地磁盘空间"
        case .materialized:
            return "已下载到本地，可离线访问"
        case .downloading(let progress):
            if let progress {
                let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
                return "正在从云端下载 (\(pct)%)"
            }
            return "正在从云端下载…"
        case .uploading(let progress):
            if let progress {
                let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
                return "正在上传到云端 (\(pct)%)"
            }
            return "正在上传到云端…"
        case .conflict:
            return "云端与本地版本存在冲突"
        case .error(let message):
            return message ?? "云同步发生错误"
        }
    }

    public var symbolName: String? {
        switch self {
        case .local:
            return nil
        case .cloudOnly:
            return "icloud"
        case .materialized:
            return "checkmark.icloud"
        case .downloading:
            return "icloud.and.arrow.down"
        case .uploading:
            return "icloud.and.arrow.up"
        case .conflict, .error:
            return "exclamationmark.icloud"
        }
    }
}

public struct CloudQuotaInfo: Codable, Equatable, Hashable, Sendable {
    public var usedBytes: Int64
    public var totalBytes: Int64?
    public var accountEmailOrName: String?
    public var updatedAt: Date

    public init(
        usedBytes: Int64,
        totalBytes: Int64? = nil,
        accountEmailOrName: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
        self.accountEmailOrName = accountEmailOrName
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usedBytes = try c.decodeIfPresent(Int64.self, forKey: .usedBytes) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes)
        accountEmailOrName = try c.decodeIfPresent(String.self, forKey: .accountEmailOrName)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var usageFraction: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(usedBytes) / Double(total)))
    }
}

public struct CloudDriveAccount: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var provider: CloudProviderKind
    public var displayName: String
    public var accountIdentifier: String
    public var customClientID: String?
    public var customBaseURL: String?
    public var rootFolderID: String
    public var isEnabled: Bool
    public var lastQuota: CloudQuotaInfo?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        provider: CloudProviderKind,
        displayName: String,
        accountIdentifier: String = "",
        customClientID: String? = nil,
        customBaseURL: String? = nil,
        rootFolderID: String? = nil,
        isEnabled: Bool = true,
        lastQuota: CloudQuotaInfo? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.provider = provider
        self.displayName = displayName
        self.accountIdentifier = accountIdentifier
        self.customClientID = customClientID
        self.customBaseURL = customBaseURL
        self.rootFolderID = rootFolderID ?? provider.rootFolderID
        self.isEnabled = isEnabled
        self.lastQuota = lastQuota
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        provider = try c.decodeIfPresent(CloudProviderKind.self, forKey: .provider) ?? .googleDrive
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? provider.rawValue
        accountIdentifier = try c.decodeIfPresent(String.self, forKey: .accountIdentifier) ?? ""
        customClientID = try c.decodeIfPresent(String.self, forKey: .customClientID)
        customBaseURL = try c.decodeIfPresent(String.self, forKey: .customBaseURL)
        rootFolderID = try c.decodeIfPresent(String.self, forKey: .rootFolderID) ?? provider.rootFolderID
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        lastQuota = try c.decodeIfPresent(CloudQuotaInfo.self, forKey: .lastQuota)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public struct CloudBreadcrumb: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum CloudLocationURL {
    public static let scheme = "gotoo-cloud"

    public static func make(provider: CloudProviderKind, accountID: UUID, remoteID: String) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = provider.urlHost
        let trimmedLeading = remoteID.hasPrefix("/") ? String(remoteID.dropFirst()) : remoteID
        let cleanID = trimmedLeading.isEmpty ? provider.rootFolderID : trimmedLeading
        comps.path = "/\(accountID.uuidString)/\(cleanID)"
        if let url = comps.url {
            return url
        }
        return URL(string: "\(scheme)://\(provider.urlHost)/\(accountID.uuidString)/\(provider.rootFolderID)")
            ?? URL(fileURLWithPath: "/")
    }

    public static func isCloudURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
    }

    public static func parse(_ url: URL) -> (provider: CloudProviderKind, accountID: UUID, remoteID: String)? {
        guard url.scheme?.lowercased() == scheme,
            let host = url.host?.lowercased(),
            let provider = CloudProviderKind.allCases.first(where: { $0.urlHost == host })
        else {
            return nil
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard let first = comps.first, let accountID = UUID(uuidString: first) else {
            return nil
        }
        let remoteID: String
        if comps.count > 1 {
            let joined = comps.dropFirst().joined(separator: "/")
            if provider == .dropbox && joined != provider.rootFolderID {
                remoteID = "/\(joined)"
            } else {
                remoteID = joined
            }
        } else {
            remoteID = provider.rootFolderID
        }
        return (provider, accountID, remoteID)
    }
}

public enum ArchiveLocationURL {
    public static let scheme = "gotoo-archive"

    public static func make(archiveURL: URL, internalPath: String = "") -> URL {
        let stdArchive = archiveURL.standardizedFileURL
        let trimmedInternal = internalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanInternal = trimmedInternal.isEmpty ? "" : (ArchiveBrowseService.sanitizeRelativePath(trimmedInternal) ?? "")
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "local"
        comps.path = "/"
        var items = [URLQueryItem(name: "archive", value: stdArchive.path)]
        if !cleanInternal.isEmpty {
            items.append(URLQueryItem(name: "entry", value: cleanInternal))
        }
        comps.queryItems = items
        return comps.url ?? stdArchive
    }

    public static func parse(_ url: URL) -> (archiveURL: URL, internalPath: String)? {
        guard url.scheme?.lowercased() == scheme,
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let archivePath = comps.queryItems?.first(where: { $0.name == "archive" })?.value,
            !archivePath.isEmpty
        else {
            return nil
        }
        let rawEntry = (comps.queryItems?.first(where: { $0.name == "entry" })?.value ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanEntry = rawEntry.isEmpty ? "" : (ArchiveBrowseService.sanitizeRelativePath(rawEntry) ?? "")
        return (URL(fileURLWithPath: archivePath).standardizedFileURL, cleanEntry)
    }

    public static func isArchiveURL(_ url: URL) -> Bool {
        parse(url) != nil
    }

    public static func parentURL(for url: URL) -> URL? {
        guard let parsed = parse(url) else { return nil }
        if parsed.internalPath.isEmpty {
            return parsed.archiveURL.deletingLastPathComponent()
        }
        let parent = (parsed.internalPath as NSString).deletingLastPathComponent
        let cleanParent = (parent == "." || parent == "/") ? "" : parent
        return make(archiveURL: parsed.archiveURL, internalPath: cleanParent)
    }
}

public enum ProjectHubLocationURL {
    public static let scheme = "gotoo-hub"

    public static func make(hubID: UUID) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = hubID.uuidString.lowercased()
        if let url = comps.url {
            return url
        }
        return URL(string: "\(scheme)://\(hubID.uuidString.lowercased())") ?? URL(fileURLWithPath: "/")
    }

    public static func parse(_ url: URL) -> UUID? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        if let host = url.host, let id = UUID(uuidString: host) {
            return id
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        if let first = comps.first, let id = UUID(uuidString: first) {
            return id
        }
        return nil
    }

    public static func isHubURL(_ url: URL) -> Bool {
        parse(url) != nil
    }
}

public enum HomeLocationURL {
    public static let scheme = "gotoo-home"
    public static let startHost = "start"

    public static let startURL: URL = make()

    public static func make(section: String = startHost) -> URL {
        let cleaned = section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = cleaned.isEmpty ? startHost : cleaned
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        if let url = comps.url {
            return url
        }
        return URL(string: "\(scheme)://\(host)") ?? URL(fileURLWithPath: "/")
    }

    public static func parse(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !host.isEmpty else { return nil }
        return host
    }

    public static func isHomeURL(_ url: URL) -> Bool {
        parse(url) != nil
    }

    public static var localizedTitle: String {
        GotooL10n.text("home.title", defaultValue: "Home")
    }
}

public enum BookmarksLocationURL {
    public static let scheme = "gotoo-bookmarks"
    public static let allHost = "all"
    public static let favouritesHost = "favourites"
    public static let collectionHost = "collection"

    public enum Target: Hashable, Sendable {
        case all
        case favourites
        case collection(UUID)
    }

    public static let allURL: URL = make(.all)
    public static let favouritesURL: URL = make(.favourites)

    public static func make(_ target: Target) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        switch target {
        case .all:
            comps.host = allHost
        case .favourites:
            comps.host = favouritesHost
        case .collection(let id):
            comps.host = collectionHost
            comps.path = "/\(id.uuidString.lowercased())"
        }
        if let url = comps.url {
            return url
        }
        switch target {
        case .all:
            return URL(string: "\(scheme)://\(allHost)") ?? URL(fileURLWithPath: "/")
        case .favourites:
            return URL(string: "\(scheme)://\(favouritesHost)") ?? URL(fileURLWithPath: "/")
        case .collection(let id):
            return URL(string: "\(scheme)://\(collectionHost)/\(id.uuidString.lowercased())") ?? URL(fileURLWithPath: "/")
        }
    }

    public static func make(collectionID: UUID) -> URL {
        make(.collection(collectionID))
    }

    public static func collectionURL(id: UUID) -> URL {
        make(collectionID: id)
    }

    public static func parse(_ url: URL) -> Target? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch host {
        case allHost, "":
            return host.isEmpty ? nil : .all
        case favouritesHost, "favorites":
            return .favourites
        case collectionHost:
            let comps = url.pathComponents.filter { $0 != "/" }
            if let first = comps.first, let id = UUID(uuidString: first) {
                return .collection(id)
            }
            return nil
        default:
            if let id = UUID(uuidString: host) {
                return .collection(id)
            }
            return nil
        }
    }

    public static func isBookmarksURL(_ url: URL) -> Bool {
        parse(url) != nil
    }

    public static var localizedTitle: String {
        GotooL10n.text("bookmarks.title", defaultValue: "Bookmarks")
    }

    public static var localizedFavouritesTitle: String {
        GotooL10n.text("bookmarks.scope.favourites", defaultValue: "Favourites")
    }
}

public enum AboutMacLocationURL {
    public static let scheme = "gotoo-about-mac"
    public static let overviewHost = "overview"

    public static let overviewURL: URL = make()

    public static func make(section: String = overviewHost) -> URL {
        let cleaned = section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = cleaned.isEmpty ? overviewHost : cleaned
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        if let url = comps.url {
            return url
        }
        return URL(string: "\(scheme)://\(host)") ?? URL(fileURLWithPath: "/")
    }

    public static func parse(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !host.isEmpty else { return nil }
        return host
    }

    public static func isAboutMacURL(_ url: URL) -> Bool {
        parse(url) != nil
    }

    public static var localizedTitle: String {
        GotooL10n.text("aboutMac.title", defaultValue: "About This Mac")
    }
}

public enum VolumeSpaceDisplayMode: String, CaseIterable, LegacyRawValueDecodable {
    case inline
    case usageBar
    case off

    public static let legacyRawValues: [String: Self] = [
        "并排文本": .inline,
        "行内文字": .inline,
        "双行用量条": .usageBar,
        "关闭": .off,
    ]

    public var localizedTitle: String {
        switch self {
        case .inline: return GotooL10n.text("enum.volumeSpaceDisplay.inline", defaultValue: "Inline Text")
        case .usageBar: return GotooL10n.text("enum.volumeSpaceDisplay.usageBar", defaultValue: "Two-Line Usage Bar")
        case .off: return GotooL10n.text("enum.volumeSpaceDisplay.off", defaultValue: "Off")
        }
    }
}

public enum LocationIndicationMode: String, CaseIterable, LegacyRawValueDecodable {
    case off
    case outline
    case softGlow

    public static let legacyRawValues: [String: Self] = [
        "关闭": .off,
        "边框轮廓": .outline,
        "柔光环绕": .softGlow,
        "柔和微光": .softGlow,
    ]

    public var localizedTitle: String {
        switch self {
        case .off: return GotooL10n.text("enum.locationIndication.off", defaultValue: "Off")
        case .outline: return GotooL10n.text("enum.locationIndication.outline", defaultValue: "Border Outline")
        case .softGlow: return GotooL10n.text("enum.locationIndication.softGlow", defaultValue: "Soft Glow")
        }
    }
}

public struct VolumeInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public let volumeUUID: String?
    public let isStartupDisk: Bool
    public let isInternal: Bool
    public let isEjectable: Bool
    public let isRemovable: Bool
    public let isReadOnly: Bool
    public let fileSystem: String?
    public let totalBytes: Int64?
    public let availableBytes: Int64?

    public init(
        id: String,
        name: String,
        url: URL,
        volumeUUID: String?,
        isStartupDisk: Bool,
        isInternal: Bool,
        isEjectable: Bool,
        isRemovable: Bool,
        isReadOnly: Bool,
        fileSystem: String?,
        totalBytes: Int64?,
        availableBytes: Int64?
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.volumeUUID = volumeUUID
        self.isStartupDisk = isStartupDisk
        self.isInternal = isInternal
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isReadOnly = isReadOnly
        self.fileSystem = fileSystem
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    public var usedBytes: Int64? {
        guard let total = totalBytes, let avail = availableBytes else { return nil }
        return max(0, total - avail)
    }

    public var usageFraction: Double? {
        guard let total = totalBytes, total > 0, let used = usedBytes else { return nil }
        return min(1.0, max(0.0, Double(used) / Double(total)))
    }

    public var locationKey: String { id }
}

public enum LocationColorPalette {
    public static let options: [(name: String, hex: String)] = [
        ("红色", "#E5484D"),
        ("橙色", "#F76B15"),
        ("黄色", "#FFB224"),
        ("绿色", "#30A46C"),
        ("青色", "#00A2C7"),
        ("蓝色", "#3B82F6"),
        ("紫色", "#8E4EC6"),
        ("粉色", "#E93D82"),
    ]

    public static func nsColor(fromHex hex: String) -> NSColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6 || cleaned.count == 8,
            let value = UInt64(cleaned, radix: 16)
        else {
            return nil
        }
        if cleaned.count == 6 {
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        } else {
            let r = CGFloat((value >> 24) & 0xFF) / 255.0
            let g = CGFloat((value >> 16) & 0xFF) / 255.0
            let b = CGFloat((value >> 8) & 0xFF) / 255.0
            let a = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
    }
}

// MARK: - 文件条目

/// 预计算属性的文件/目录条目。列表滚动或绘制单元格时不执行任何磁盘 I/O。
public struct FileEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    public let isHidden: Bool
    public let fileSize: Int64?
    public let modificationDate: Date?
    public let creationDate: Date?
    public let addedDate: Date?
    public let localizedKind: String
    public let fileExtension: String
    public let tagNames: [String]
    public let tagColorIndices: [String: Int]
    public let hasHiddenExtension: Bool
    public let isExecutable: Bool
    public let isRemote: Bool
    public let remoteID: String?
    public let remoteParentIDs: [String]?
    public let mimeType: String?
    public let cloudSyncState: CloudSyncState?
    public let sizeOnDisk: Int64?
    public let posixPermissions: Int?
    public let ownerName: String?
    public let groupName: String?
    public let symlinkTarget: String?
    public let isBrokenSymlink: Bool
    public let remoteMD5Checksum: String?

    public init(
        url: URL,
        name: String? = nil,
        isDirectory: Bool,
        isPackage: Bool = false,
        isSymlink: Bool = false,
        isHidden: Bool = false,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil,
        creationDate: Date? = nil,
        addedDate: Date? = nil,
        localizedKind: String? = nil,
        tagNames: [String] = [],
        tagColorIndices: [String: Int] = [:],
        hasHiddenExtension: Bool = false,
        isExecutable: Bool = false,
        isRemote: Bool = false,
        remoteID: String? = nil,
        remoteParentIDs: [String]? = nil,
        mimeType: String? = nil,
        cloudSyncState: CloudSyncState? = nil,
        sizeOnDisk: Int64? = nil,
        posixPermissions: Int? = nil,
        ownerName: String? = nil,
        groupName: String? = nil,
        symlinkTarget: String? = nil,
        isBrokenSymlink: Bool = false,
        remoteMD5Checksum: String? = nil
    ) {
        let resolvedName = name ?? url.lastPathComponent
        let isVirtual = isRemote || !url.isFileURL
        let resolvedExt =
            (isVirtual || url.pathExtension.isEmpty)
            ? (resolvedName as NSString).pathExtension.lowercased()
            : url.pathExtension.lowercased()
        self.id = isVirtual ? url.absoluteString : url.standardizedFileURL.path
        self.url = url
        self.name = resolvedName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymlink = isSymlink
        self.isHidden = isHidden
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.addedDate = addedDate
        self.fileExtension = resolvedExt
        self.localizedKind = localizedKind ?? (isDirectory ? "文件夹" : (resolvedExt.isEmpty ? "文稿" : "\(resolvedExt.uppercased()) 文件"))
        self.tagNames = tagNames
        self.tagColorIndices = tagColorIndices
        self.hasHiddenExtension = hasHiddenExtension
        self.isExecutable = isExecutable
        self.isRemote = isRemote
        self.remoteID = remoteID
        self.remoteParentIDs = remoteParentIDs
        self.mimeType = mimeType
        self.cloudSyncState = cloudSyncState
        self.sizeOnDisk = sizeOnDisk
        self.posixPermissions = posixPermissions
        self.ownerName = ownerName
        self.groupName = groupName
        self.symlinkTarget = symlinkTarget
        self.isBrokenSymlink = isBrokenSymlink
        self.remoteMD5Checksum = Self.normalizedMD5Hex(remoteMD5Checksum)
    }

    private static func normalizedMD5Hex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 32,
            trimmed.unicodeScalars.allSatisfy({
                ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
            })
        else {
            return nil
        }
        return trimmed
    }

    public var isEffectiveFolder: Bool { isDirectory && !isPackage }
    public var isArchiveMember: Bool { ArchiveLocationURL.isArchiveURL(url) }

    internal static func archiveLocalizedKind(for entry: ArchiveEntry, fileExtension: String) -> String {
        if entry.isDirectory {
            return "文件夹"
        } else if entry.linkKind == .symlink {
            return "替身"
        } else if fileExtension.isEmpty {
            return "归档文稿"
        } else {
            return "\(fileExtension.uppercased()) 文件"
        }
    }

    public static func fromArchiveEntry(_ entry: ArchiveEntry, in archiveURL: URL) -> FileEntry {
        let memberURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: entry.path)
        let ext = (entry.name as NSString).pathExtension.lowercased()
        let kind = archiveLocalizedKind(for: entry, fileExtension: ext)
        let modDate = ArchiveBrowseService.parseModifiedDate(entry.modifiedText)
        return FileEntry(
            url: memberURL,
            name: entry.name,
            isDirectory: entry.isDirectory,
            isPackage: false,
            isSymlink: entry.linkKind == .symlink,
            isHidden: entry.name.hasPrefix("."),
            fileSize: entry.isDirectory ? nil : entry.uncompressedSize,
            modificationDate: modDate,
            creationDate: nil,
            addedDate: modDate,
            localizedKind: kind,
            tagNames: [],
            isExecutable: false,
            isRemote: false,
            remoteID: nil,
            mimeType: nil,
            cloudSyncState: nil,
            sizeOnDisk: entry.isDirectory ? nil : entry.uncompressedSize
        )
    }

    public var isGoogleWorkspaceDoc: Bool {
        guard let mimeType else { return false }
        return mimeType.hasPrefix("application/vnd.google-apps.") && mimeType != "application/vnd.google-apps.folder"
    }

    public var formattedSizeOnDisk: String {
        if isDirectory && !isPackage { return "—" }
        if let sizeOnDisk {
            if sizeOnDisk <= 0 { return "0 字节" }
            return FileSizeFormatter.formatSystem(sizeOnDisk)
        }
        if case .cloudOnly = cloudSyncState { return "0 字节" }
        if isRemote { return "0 字节" }
        return formattedSize
    }

    public func formattedSizeOnDisk(cachedDirectorySize: Int64?) -> String {
        if isDirectory && !isPackage {
            guard let cachedDirectorySize else { return "—" }
            if cachedDirectorySize <= 0 { return "0 字节" }
            return FileSizeFormatter.formatSystem(cachedDirectorySize)
        }
        return formattedSizeOnDisk
    }

    public var availabilityText: String {
        if isArchiveMember { return "只读归档" }
        return cloudSyncState?.displayLabel ?? (isRemote ? "仅云端" : "本地")
    }

    public var parent: URL? { url.deletingLastPathComponent() }

    public var isArchive: Bool {
        ["zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar"].contains(fileExtension)
    }

    public var isImage: Bool {
        ["jpg", "jpeg", "png", "gif", "webp", "tiff", "tif", "heic", "heif", "bmp", "svg", "icns"].contains(fileExtension)
    }

    public var isPDF: Bool {
        fileExtension == "pdf"
    }

    public var isVideo: Bool {
        ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "mts", "m2ts", "flv", "wmv", "3gp", "mpg", "mpeg", "ogv"].contains(fileExtension)
    }

    public var isConvertibleMedia: Bool {
        !isDirectory && !isRemote && !isArchiveMember && url.isFileURL && (isImage || isPDF || isVideo)
    }

    public var isHashableLocalItem: Bool {
        !isRemote && !isArchiveMember && url.isFileURL && cloudSyncState != .cloudOnly
    }

    public var isHashableItem: Bool {
        guard !isArchiveMember else { return false }
        if isHashableLocalItem {
            return true
        }
        if CloudLocationURL.isCloudURL(url) {
            return !isDirectory && !isGoogleWorkspaceDoc
        }
        if isRemote && !isDirectory {
            let scheme = url.scheme?.lowercased() ?? ""
            return ["sftp", "ftp", "ftps", "webdav", "webdavs", "http", "https"].contains(scheme)
        }
        return false
    }

    public func tagColorIndex(for tagName: String) -> Int? {
        if let direct = tagColorIndices[tagName] {
            return direct
        }
        let lower = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        for (key, value) in tagColorIndices where key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower {
            return value
        }
        return nil
    }

    public func displayName(showExtension: Bool) -> String {
        if isDirectory || fileExtension.isEmpty {
            if isPackage && hasHiddenExtension && !fileExtension.isEmpty {
                return (name as NSString).deletingPathExtension
            }
            return name
        }
        if !showExtension || hasHiddenExtension {
            return (name as NSString).deletingPathExtension
        }
        return name
    }

    private static let dateFormatStyle = Date.VerbatimFormatStyle(
        format:
            "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    public var formattedSize: String {
        if isDirectory && !isPackage { return "—" }
        guard let fileSize else { return "—" }
        return FileSizeFormatter.formatCompact(fileSize)
    }

    public func formattedSize(cachedDirectorySize: Int64?) -> String {
        if isDirectory && !isPackage {
            guard let cachedDirectorySize else { return "—" }
            return FileSizeFormatter.formatCompact(cachedDirectorySize)
        }
        return formattedSize
    }

    public var formattedDate: String {
        guard let modificationDate else { return "—" }
        return modificationDate.formatted(Self.dateFormatStyle)
    }

    public var formattedCreatedDate: String {
        guard let creationDate else { return "—" }
        return creationDate.formatted(Self.dateFormatStyle)
    }

    public var formattedAddedDate: String {
        guard let addedDate else { return "—" }
        return addedDate.formatted(Self.dateFormatStyle)
    }

    /// 供搜索结果与智能文件夹「位置」列展示的父目录路径（本机主目录自动缩写为 `~`，远程路径展示远端父目录）。
    public var formattedLocation: String {
        if isRemote {
            if let parsed = RemoteLocationURL.parse(url) {
                let parent = (parsed.remotePath as NSString).deletingLastPathComponent
                return parent.isEmpty ? "/" : parent
            }
            let path = url.path
            if !path.isEmpty {
                let parent = (path as NSString).deletingLastPathComponent
                return parent.isEmpty ? "/" : parent
            }
            return url.host ?? "远程"
        }
        let parentPath = url.deletingLastPathComponent().standardizedFileURL.path
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if parentPath == homePath {
            return "~"
        }
        if parentPath.hasPrefix(homePath + "/") {
            return "~" + String(parentPath.dropFirst(homePath.count))
        }
        return parentPath.isEmpty ? "/" : parentPath
    }

    public func hasSameDisplayMetadata(as other: FileEntry) -> Bool {
        id == other.id
            && name == other.name
            && isDirectory == other.isDirectory
            && isPackage == other.isPackage
            && isSymlink == other.isSymlink
            && isHidden == other.isHidden
            && fileSize == other.fileSize
            && modificationDate == other.modificationDate
            && tagNames == other.tagNames
            && tagColorIndices == other.tagColorIndices
            && hasHiddenExtension == other.hasHiddenExtension
            && cloudSyncState == other.cloudSyncState
            && sizeOnDisk == other.sizeOnDisk
    }

    public static func listContentEquals(_ lhs: [FileEntry], _ rhs: [FileEntry]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if !a.hasSameDisplayMetadata(as: b) { return false }
        }
        return true
    }

    public static func == (lhs: FileEntry, rhs: FileEntry) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Unified checksum calculation target supporting local files/folders, remote servers (SFTP/FTP/WebDAV),
/// and cloud drive entries (Google Drive / 123Pan).
public struct HashTarget: Identifiable, Hashable, Sendable {
    public enum Location: Hashable, Sendable {
        case local(url: URL, isDirectory: Bool)
        case sftp(
            config: ServerConnectionConfig,
            remotePath: String,
            password: String?,
            tailscaleRoute: TailscaleDialRoute?
        )
        case ftp(
            config: ServerConnectionConfig,
            remotePath: String,
            password: String?,
            tailscaleRoute: TailscaleDialRoute?
        )
        case webdav(
            config: ServerConnectionConfig,
            remotePath: String,
            password: String?,
            tailscaleRoute: TailscaleDialRoute?
        )
        case s3(
            config: ServerConnectionConfig,
            remotePath: String,
            password: String?,
            tailscaleRoute: TailscaleDialRoute?
        )
        case cloud(
            account: CloudDriveAccount,
            remoteID: String,
            mimeType: String?,
            cachedMD5: String?,
            materializedLocalURL: URL?
        )
    }

    public let id: String
    public let displayName: String
    public let url: URL
    public let byteCount: Int64?
    public let location: Location

    public init(
        id: String? = nil,
        displayName: String,
        url: URL,
        byteCount: Int64? = nil,
        location: Location
    ) {
        self.id = id ?? url.absoluteString
        self.displayName = displayName
        self.url = url
        self.byteCount = byteCount
        self.location = location
    }

    public static func local(url: URL, isDirectory: Bool? = nil, byteCount: Int64? = nil) -> HashTarget {
        let resolvedIsDir = isDirectory ?? ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
        return HashTarget(
            id: url.standardizedFileURL.path,
            displayName: url.lastPathComponent,
            url: url,
            byteCount: byteCount,
            location: .local(url: url, isDirectory: resolvedIsDir)
        )
    }

    public var isRemote: Bool {
        switch location {
        case .local:
            return false
        case .sftp, .ftp, .webdav, .s3, .cloud:
            return true
        }
    }

    public var isDirectory: Bool {
        if case .local(_, let isDir) = location {
            return isDir
        }
        return false
    }

    public var localURL: URL? {
        switch location {
        case .local(let url, _):
            return url
        case .cloud(_, _, _, _, let materializedLocalURL):
            return materializedLocalURL
        case .sftp, .ftp, .webdav, .s3:
            return nil
        }
    }

    public var protocolLabel: String {
        switch location {
        case .local:
            return "Local"
        case .sftp:
            return "SFTP"
        case .ftp(let config, _, _, _):
            return config.useTLS ? "FTPS" : "FTP"
        case .webdav:
            return "WebDAV"
        case .s3:
            return "S3"
        case .cloud(let account, _, _, _, _):
            return account.provider.displayName
        }
    }
}

// MARK: - 持久化收藏 / 工作区 / 标签页组 / 服务器

public enum BookmarkContentType: String, CaseIterable, Codable, Hashable, Sendable {
    case article
    case video
    case image
    case file
}

public enum BookmarkLayoutMode: String, CaseIterable, Codable, Hashable, Sendable {
    case grid
    case headlines
    case masonry
    case list
}

public enum BookmarkSortOrder: String, CaseIterable, Codable, Hashable, Sendable {
    case dateAdded
    case title
    case domain
}

public enum BookmarkFilterKind: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case articles
    case videos
    case images
    case files
    case favourites
}

public struct WebLinkMetadata: Codable, Hashable, Sendable {
    public var urlString: String
    public var title: String?
    public var siteName: String?
    public var host: String?
    public var previewImagePath: String?
    public var fetchedAt: Date?
    public var descriptionText: String?
    public var contentType: BookmarkContentType?

    public init(
        urlString: String,
        title: String? = nil,
        siteName: String? = nil,
        host: String? = nil,
        previewImagePath: String? = nil,
        fetchedAt: Date? = nil,
        descriptionText: String? = nil,
        contentType: BookmarkContentType? = nil
    ) {
        self.urlString = urlString
        self.title = title
        self.siteName = siteName
        self.host = host ?? URL(string: urlString)?.host
        self.previewImagePath = previewImagePath
        self.fetchedAt = fetchedAt
        self.descriptionText = descriptionText
        self.contentType = contentType
    }

    private enum CodingKeys: String, CodingKey {
        case urlString, title, siteName, host, previewImagePath, fetchedAt, descriptionText, contentType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        siteName = try c.decodeIfPresent(String.self, forKey: .siteName)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? URL(string: urlString)?.host
        previewImagePath = try c.decodeIfPresent(String.self, forKey: .previewImagePath)
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt)
        descriptionText = try c.decodeIfPresent(String.self, forKey: .descriptionText)
        contentType = try c.decodeIfPresent(BookmarkContentType.self, forKey: .contentType)
    }

    public var displayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let siteName = siteName?.trimmingCharacters(in: .whitespacesAndNewlines), !siteName.isEmpty {
            return siteName
        }
        if let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            return host
        }
        return urlString
    }

    public var displayDomain: String {
        if let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            return host
        }
        if let urlHost = URL(string: urlString)?.host, !urlHost.isEmpty {
            return urlHost
        }
        return urlString
    }
}

public enum SavedBookmarkKind: String, Codable, Hashable, Sendable {
    case localFolder
    case localFile
    case webLink
    case cloudItem
    case remoteItem
}

public struct BookmarkCollection: Codable, Identifiable, Hashable, Sendable {
    public static let defaultIconName = "books.vertical"

    public var id: UUID
    public var name: String
    public var iconName: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = BookmarkCollection.defaultIconName,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        let trimmedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.iconName = trimmedIcon.isEmpty ? Self.defaultIconName : trimmedIcon
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, iconName, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let decodedIcon = try c.decodeIfPresent(String.self, forKey: .iconName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconName = decodedIcon.isEmpty ? Self.defaultIconName : decodedIcon
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public enum DirectoryHotlistEntryKind: String, Codable, CaseIterable, Hashable, Sendable {
    case item
    case group
    case separator
}

public struct DirectoryHotlistEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: DirectoryHotlistEntryKind
    public var title: String
    public var primaryPath: String?
    public var primaryServerID: UUID?
    public var targetPath: String?
    public var targetServerID: UUID?
    public var iconName: String?
    public var groupID: UUID?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        kind: DirectoryHotlistEntryKind = .item,
        title: String = "",
        primaryPath: String? = nil,
        primaryServerID: UUID? = nil,
        targetPath: String? = nil,
        targetServerID: UUID? = nil,
        iconName: String? = nil,
        groupID: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.primaryPath = Self.normalizedOptionalString(primaryPath)
        self.primaryServerID = primaryServerID
        self.targetPath = Self.normalizedOptionalString(targetPath)
        self.targetServerID = targetServerID
        self.iconName = Self.normalizedOptionalString(iconName)
        self.groupID = groupID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private static func normalizedOptionalString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case primaryPath
        case primaryServerID
        case targetPath
        case targetServerID
        case iconName
        case groupID
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(DirectoryHotlistEntryKind.self, forKey: .kind) ?? .item
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        primaryPath = Self.normalizedOptionalString(try c.decodeIfPresent(String.self, forKey: .primaryPath))
        primaryServerID = try c.decodeIfPresent(UUID.self, forKey: .primaryServerID)
        targetPath = Self.normalizedOptionalString(try c.decodeIfPresent(String.self, forKey: .targetPath))
        targetServerID = try c.decodeIfPresent(UUID.self, forKey: .targetServerID)
        iconName = Self.normalizedOptionalString(try c.decodeIfPresent(String.self, forKey: .iconName))
        groupID = try c.decodeIfPresent(UUID.self, forKey: .groupID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var hasPrimary: Bool {
        primaryServerID != nil || primaryPath != nil
    }

    public var hasTarget: Bool {
        targetServerID != nil || targetPath != nil
    }

    public var isPaired: Bool {
        kind == .item && hasTarget
    }

    public var resolvedIconName: String {
        if let iconName, !iconName.isEmpty {
            return iconName
        }
        switch kind {
        case .group:
            return "folder.badge.gearshape"
        case .separator:
            return "minus"
        case .item:
            if isPaired {
                return "rectangle.split.2x1"
            }
            if primaryServerID != nil {
                return "externaldrive.connected.to.line.below"
            }
            return "folder.fill"
        }
    }

    public static func item(
        id: UUID = UUID(),
        title: String,
        primaryPath: String? = nil,
        primaryServerID: UUID? = nil,
        targetPath: String? = nil,
        targetServerID: UUID? = nil,
        iconName: String? = nil,
        groupID: UUID? = nil
    ) -> DirectoryHotlistEntry {
        DirectoryHotlistEntry(
            id: id,
            kind: .item,
            title: title,
            primaryPath: primaryPath,
            primaryServerID: primaryServerID,
            targetPath: targetPath,
            targetServerID: targetServerID,
            iconName: iconName,
            groupID: groupID
        )
    }

    public static func group(
        id: UUID = UUID(),
        title: String,
        iconName: String? = nil
    ) -> DirectoryHotlistEntry {
        DirectoryHotlistEntry(
            id: id,
            kind: .group,
            title: title,
            iconName: iconName
        )
    }

    public static func separator(
        id: UUID = UUID(),
        groupID: UUID? = nil
    ) -> DirectoryHotlistEntry {
        DirectoryHotlistEntry(
            id: id,
            kind: .separator,
            title: "",
            groupID: groupID
        )
    }
}

public struct SavedBookmark: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var path: String
    public var iconName: String
    public var kind: SavedBookmarkKind
    public var webURL: String?
    public var collectionIDs: [UUID]
    public var hasCustomTitle: Bool
    public var isStarred: Bool
    public var tags: [String]
    public var linkMetadata: WebLinkMetadata?
    public var linkedHubID: UUID?
    public var createdAt: Date?
    public var updatedAt: Date?

    /// Primary collection compatibility property backed by `collectionIDs`.
    public var collectionID: UUID? {
        get { collectionIDs.first }
        set {
            if let newValue {
                collectionIDs = [newValue]
            } else {
                collectionIDs = []
            }
        }
    }

    public static func deduplicatedCollectionIDs(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    public func belongsToCollection(_ id: UUID) -> Bool {
        collectionIDs.contains(id)
    }

    public init(
        id: UUID = UUID(),
        title: String,
        path: String,
        iconName: String = "bookmark.fill",
        kind: SavedBookmarkKind = .localFolder,
        webURL: String? = nil,
        collectionID: UUID? = nil,
        collectionIDs: [UUID]? = nil,
        hasCustomTitle: Bool = false,
        isStarred: Bool = false,
        tags: [String] = [],
        linkMetadata: WebLinkMetadata? = nil,
        linkedHubID: UUID? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.iconName = iconName
        self.kind = kind
        self.webURL = webURL
        var mergedCollections = collectionIDs ?? []
        if let collectionID {
            mergedCollections.insert(collectionID, at: 0)
        }
        self.collectionIDs = Self.deduplicatedCollectionIDs(mergedCollections)
        self.hasCustomTitle = hasCustomTitle
        self.isStarred = isStarred
        self.tags = tags
        self.linkMetadata = linkMetadata
        self.linkedHubID = linkedHubID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, path, iconName, kind, webURL
        case collectionID, collectionIDs, hasCustomTitle
        case isStarred, tags, linkMetadata, linkedHubID, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        let decodedIcon = try c.decodeIfPresent(String.self, forKey: .iconName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconName = decodedIcon.isEmpty ? "bookmark.fill" : decodedIcon
        let decodedWebURL = try c.decodeIfPresent(String.self, forKey: .webURL)
        webURL = decodedWebURL
        if let explicitKind = try c.decodeIfPresent(SavedBookmarkKind.self, forKey: .kind) {
            kind = explicitKind
        } else if let decodedWebURL, !decodedWebURL.isEmpty {
            kind = .webLink
        } else {
            kind = .localFolder
        }
        let decodedCollectionIDs = try c.decodeIfPresent([UUID].self, forKey: .collectionIDs)
        let legacyCollectionID = try c.decodeIfPresent(UUID.self, forKey: .collectionID)
        if let decodedCollectionIDs {
            if decodedCollectionIDs.isEmpty, let legacyCollectionID {
                collectionIDs = [legacyCollectionID]
            } else {
                collectionIDs = Self.deduplicatedCollectionIDs(decodedCollectionIDs)
            }
        } else if let legacyCollectionID {
            collectionIDs = [legacyCollectionID]
        } else {
            collectionIDs = []
        }
        hasCustomTitle = try c.decodeIfPresent(Bool.self, forKey: .hasCustomTitle) ?? false
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        linkMetadata = try c.decodeIfPresent(WebLinkMetadata.self, forKey: .linkMetadata)
        linkedHubID = try c.decodeIfPresent(UUID.self, forKey: .linkedHubID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(path, forKey: .path)
        try c.encode(iconName, forKey: .iconName)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(webURL, forKey: .webURL)
        let deduplicated = Self.deduplicatedCollectionIDs(collectionIDs)
        try c.encodeIfPresent(deduplicated.first, forKey: .collectionID)
        try c.encode(deduplicated, forKey: .collectionIDs)
        try c.encode(hasCustomTitle, forKey: .hasCustomTitle)
        try c.encode(isStarred, forKey: .isStarred)
        try c.encode(tags, forKey: .tags)
        try c.encodeIfPresent(linkMetadata, forKey: .linkMetadata)
        try c.encodeIfPresent(linkedHubID, forKey: .linkedHubID)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }

    public var effectiveContentType: BookmarkContentType {
        if let explicit = linkMetadata?.contentType {
            return explicit
        }
        if let url = resolvedWebURL {
            return LinkMetadataService.classifyContentType(url: url, ogType: nil, mimeType: nil)
        }
        return .file
    }

    public var effectiveCreatedAt: Date {
        createdAt ?? updatedAt ?? .distantPast
    }

    public var isWebLink: Bool {
        kind == .webLink || (webURL != nil && !(webURL ?? "").isEmpty)
    }

    public var resolvedWebURL: URL? {
        let raw = (webURL?.isEmpty == false ? webURL : nil) ?? (isWebLink ? path : nil)
        guard let raw, let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            return nil
        }
        return url
    }

    public var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasCustomTitle, !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if isWebLink, let metaTitle = linkMetadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !metaTitle.isEmpty {
            return metaTitle
        }
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if let host = resolvedWebURL?.host, !host.isEmpty {
            return host
        }
        return path
    }

    public var displaySubtitle: String? {
        if isWebLink {
            if let site = linkMetadata?.siteName?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty {
                return site
            }
            return linkMetadata?.displayDomain ?? resolvedWebURL?.host
        }
        return nil
    }
}

public enum ProjectHubItemKind: String, Codable, Hashable, Sendable {
    case folder
    case file
    case image
    case document
    case webLink
    case cloudItem
    case remoteItem
}

public enum ProjectHubCategoryFilter: String, CaseIterable, Hashable, Sendable {
    case all
    case folders
    case files
    case images
    case documents
    case links

    public func matches(_ item: ProjectHubItem) -> Bool {
        switch self {
        case .all:
            return true
        case .folders:
            return item.kind == .folder || (item.isDirectory && item.kind != .webLink)
        case .files:
            return !item.isDirectory && item.kind != .folder && item.kind != .webLink
        case .images:
            return item.kind == .image || item.isImageFile
        case .documents:
            return item.kind == .document || item.isDocumentFile
        case .links:
            return item.kind == .webLink
        }
    }
}

public enum ProjectHubItemAvailability: Equatable, Hashable, Sendable {
    case available
    case driveDisconnected(volumeName: String)
    case missingMoved
}

public struct ProjectHubMountedVolumeSnapshot: Equatable, Hashable, Sendable {
    public let uuid: String?
    public let name: String
    public let path: String

    public init(uuid: String?, name: String, path: String) {
        self.uuid = uuid
        self.name = name
        self.path = path
    }
}

public struct ProjectHubItem: Codable, Identifiable, Hashable, Sendable {
    public static let maxPinnedSlots = 6
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "ico", "psd", "raw", "dng",
    ]
    public static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "pages", "rtf", "txt", "md", "markdown", "xls", "xlsx", "numbers", "csv",
        "ppt", "pptx", "key", "epub", "odt", "ods", "odp", "json", "yaml", "yml", "xml",
    ]

    public var id: UUID
    public var kind: ProjectHubItemKind
    public var title: String
    public var target: String
    public var isDirectory: Bool
    public var isStarred: Bool
    public var tags: [String]
    public var linkMetadata: WebLinkMetadata?
    public var addedAt: Date
    public var note: String?
    public var volumeUUID: String?
    public var volumeName: String?
    public var pinnedSlot: Int?
    public var bookmarkData: Data?

    public init(
        id: UUID = UUID(),
        kind: ProjectHubItemKind,
        title: String,
        target: String,
        isDirectory: Bool = false,
        isStarred: Bool = false,
        tags: [String] = [],
        linkMetadata: WebLinkMetadata? = nil,
        addedAt: Date = Date(),
        note: String? = nil,
        volumeUUID: String? = nil,
        volumeName: String? = nil,
        pinnedSlot: Int? = nil,
        bookmarkData: Data? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.target = target
        self.isDirectory = isDirectory
        self.isStarred = isStarred
        self.tags = tags
        self.linkMetadata = linkMetadata
        self.addedAt = addedAt
        self.note = note
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.pinnedSlot = Self.sanitizedPinnedSlot(pinnedSlot)
        self.bookmarkData = bookmarkData
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, target, isDirectory, isStarred, tags, linkMetadata, addedAt, note
        case volumeUUID, volumeName, pinnedSlot, bookmarkData
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(ProjectHubItemKind.self, forKey: .kind) ?? .file
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        isDirectory = try c.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? (kind == .folder)
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        linkMetadata = try c.decodeIfPresent(WebLinkMetadata.self, forKey: .linkMetadata)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        note = try c.decodeIfPresent(String.self, forKey: .note)
        volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        volumeName = try c.decodeIfPresent(String.self, forKey: .volumeName)
        pinnedSlot = Self.sanitizedPinnedSlot(try c.decodeIfPresent(Int.self, forKey: .pinnedSlot))
        bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
    }

    public static func sanitizedPinnedSlot(_ slot: Int?) -> Int? {
        guard let slot, (1...maxPinnedSlots).contains(slot) else { return nil }
        return slot
    }

    public var resolvedURL: URL? {
        switch kind {
        case .webLink, .cloudItem, .remoteItem:
            return URL(string: target)
        case .folder, .file, .image, .document:
            guard !target.isEmpty else { return nil }
            return URL(fileURLWithPath: target).standardizedFileURL
        }
    }

    public var fileExtension: String {
        switch kind {
        case .webLink:
            return ""
        default:
            return ((target as NSString).pathExtension).lowercased()
        }
    }

    public var isImageFile: Bool {
        !isDirectory && Self.imageExtensions.contains(fileExtension)
    }

    public var isDocumentFile: Bool {
        !isDirectory && Self.documentExtensions.contains(fileExtension)
    }

    public var isLocalDiskReference: Bool {
        switch kind {
        case .folder, .file, .image, .document:
            return true
        case .webLink, .cloudItem, .remoteItem:
            return false
        }
    }

    public static func currentMountedVolumeSnapshots() -> [ProjectHubMountedVolumeSnapshot] {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeNameKey]
        guard
            let urls = FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: keys,
                options: [.skipHiddenVolumes]
            )
        else {
            return []
        }
        let keySet = Set(keys)
        return urls.map { url in
            let vals = try? url.resourceValues(forKeys: keySet)
            let stdPath = url.standardizedFileURL.path
            let fallbackName = stdPath == "/" ? "Macintosh HD" : url.lastPathComponent
            let name = vals?.volumeName ?? fallbackName
            return ProjectHubMountedVolumeSnapshot(
                uuid: vals?.volumeUUIDString,
                name: name,
                path: stdPath
            )
        }
    }

    public static func extractVolumeMetadata(for url: URL) -> (volumeUUID: String?, volumeName: String?, bookmarkData: Data?) {
        let std = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey]
        var uuid: String?
        var name: String?
        if let vals = try? std.resourceValues(forKeys: keys) {
            uuid = vals.volumeUUIDString
            name = vals.volumeName
        } else if let parentVals = try? std.deletingLastPathComponent().resourceValues(forKeys: keys) {
            uuid = parentVals.volumeUUIDString
            name = parentVals.volumeName
        }
        if name == nil, let inferred = inferredExternalVolumeName(forPath: std.path) {
            name = inferred
        }
        let bookmark = try? std.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return (uuid, name, bookmark)
    }

    private static func inferredExternalVolumeName(forPath path: String) -> String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        let rest = path.dropFirst("/Volumes/".count)
        guard let firstComponent = rest.split(separator: "/").first, !firstComponent.isEmpty else {
            return nil
        }
        return String(firstComponent)
    }

    public func resolveAvailability(
        mountedVolumes: [ProjectHubMountedVolumeSnapshot]? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ProjectHubItemAvailability {
        guard isLocalDiskReference else { return .available }
        guard !target.isEmpty else { return .missingMoved }
        if fileExists(target) {
            return .available
        }

        let volumes = mountedVolumes ?? Self.currentMountedVolumeSnapshots()
        let fallbackVolumeName: String = {
            if let recorded = volumeName?.trimmingCharacters(in: .whitespacesAndNewlines), !recorded.isEmpty {
                return recorded
            }
            if let inferred = Self.inferredExternalVolumeName(forPath: target) {
                return inferred
            }
            return GotooL10n.text("hub.volume.externalFallback", defaultValue: "External Drive")
        }()

        if let recordedUUID = volumeUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !recordedUUID.isEmpty {
            let isMounted = volumes.contains { vol in
                guard let volUUID = vol.uuid, !volUUID.isEmpty else { return false }
                return volUUID.caseInsensitiveCompare(recordedUUID) == .orderedSame
            }
            if !isMounted {
                return .driveDisconnected(volumeName: fallbackVolumeName)
            }
            return .missingMoved
        }

        if let inferredName = Self.inferredExternalVolumeName(forPath: target) {
            let expectedMountPath = "/Volumes/\(inferredName)"
            let isMounted =
                volumes.contains { $0.path == expectedMountPath || $0.name.caseInsensitiveCompare(inferredName) == .orderedSame }
                || fileExists(expectedMountPath)
            if !isMounted {
                return .driveDisconnected(volumeName: fallbackVolumeName)
            }
        }

        return .missingMoved
    }

    public var isAvailableLocally: Bool {
        resolveAvailability() == .available
    }

    public var displayTitle: String {
        if kind == .webLink {
            if let metaTitle = linkMetadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !metaTitle.isEmpty {
                return metaTitle
            }
            if !title.isEmpty { return title }
            return linkMetadata?.displayDomain ?? resolvedURL?.host ?? target
        }
        return title.isEmpty ? (target as NSString).lastPathComponent : title
    }

    public var displaySubtitle: String {
        switch kind {
        case .webLink:
            if let site = linkMetadata?.siteName?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty,
                let host = linkMetadata?.host ?? resolvedURL?.host, !host.isEmpty,
                site.caseInsensitiveCompare(host) != .orderedSame
            {
                return "\(site) · \(host)"
            }
            return linkMetadata?.displayDomain ?? resolvedURL?.host ?? target
        case .cloudItem:
            return GotooL10n.text("hub.item.source.cloud", defaultValue: "Cloud Drive")
        case .remoteItem:
            return GotooL10n.text("hub.item.source.remote", defaultValue: "Remote Server")
        case .folder, .file, .image, .document:
            return (target as NSString).abbreviatingWithTildeInPath
        }
    }

    public var symbolName: String {
        switch kind {
        case .folder:
            return "folder.fill"
        case .image:
            return "photo.fill"
        case .document:
            return "doc.text.fill"
        case .webLink:
            return "globe"
        case .cloudItem:
            return isDirectory ? "icloud.fill" : "icloud.and.arrow.down"
        case .remoteItem:
            return "server.rack"
        case .file:
            return "doc.fill"
        }
    }

    public static func from(url: URL, titleOverride: String? = nil) -> ProjectHubItem? {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        {
            let cleanTitle = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTitle = (cleanTitle?.isEmpty == false ? cleanTitle : nil) ?? host
            let meta = WebLinkMetadata(urlString: url.absoluteString, title: cleanTitle, siteName: host, host: host)
            return ProjectHubItem(
                kind: .webLink,
                title: fallbackTitle,
                target: url.absoluteString,
                isDirectory: false,
                linkMetadata: meta
            )
        }
        if let parsedCloud = CloudLocationURL.parse(url) {
            let name = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle =
                (name?.isEmpty == false ? name : nil)
                ?? (parsedCloud.remoteID.isEmpty ? parsedCloud.provider.displayName : parsedCloud.remoteID)
            return ProjectHubItem(
                kind: .cloudItem,
                title: resolvedTitle,
                target: url.absoluteString,
                isDirectory: true
            )
        }
        if let parsedRemote = RemoteLocationURL.parse(url) {
            let last = (parsedRemote.remotePath as NSString).lastPathComponent
            let name = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (name?.isEmpty == false ? name : nil) ?? (last.isEmpty || last == "/" ? parsedRemote.remotePath : last)
            let isDir = parsedRemote.remotePath.hasSuffix("/") || ((last as NSString).pathExtension.isEmpty)
            return ProjectHubItem(
                kind: .remoteItem,
                title: resolvedTitle,
                target: url.absoluteString,
                isDirectory: isDir
            )
        }
        if url.isFileURL {
            let std = url.standardizedFileURL
            let path = std.path
            var isDirObj: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirObj)
            let isDir = exists ? isDirObj.boolValue : std.hasDirectoryPath
            let ext = std.pathExtension.lowercased()
            let kind: ProjectHubItemKind
            if isDir {
                kind = .folder
            } else if imageExtensions.contains(ext) {
                kind = .image
            } else if documentExtensions.contains(ext) {
                kind = .document
            } else {
                kind = .file
            }
            let name = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (name?.isEmpty == false ? name : nil) ?? (std.lastPathComponent.isEmpty ? path : std.lastPathComponent)
            let volumeMeta = extractVolumeMetadata(for: std)
            return ProjectHubItem(
                kind: kind,
                title: resolvedTitle,
                target: path,
                isDirectory: isDir,
                volumeUUID: volumeMeta.volumeUUID,
                volumeName: volumeMeta.volumeName,
                bookmarkData: volumeMeta.bookmarkData
            )
        }
        return nil
    }
}

public struct ProjectHub: Codable, Identifiable, Hashable, Sendable {
    public static let defaultIconName = "square.grid.2x2"
    public static let iconChoices: [String] = [
        "square.grid.2x2",
        "briefcase.fill",
        "hammer.fill",
        "folder.fill",
        "globe",
        "sparkles",
        "book.closed.fill",
        "tray.full.fill",
    ]

    public var id: UUID
    public var name: String
    public var iconName: String
    public var items: [ProjectHubItem]
    public var createdAt: Date
    public var updatedAt: Date
    public var isArchived: Bool
    public var archivedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = ProjectHub.defaultIconName,
        items: [ProjectHubItem] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        isArchived: Bool = false,
        archivedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        let trimmedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.iconName = trimmedIcon.isEmpty ? Self.defaultIconName : trimmedIcon
        self.items = items
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isArchived = isArchived
        self.archivedAt = archivedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, iconName, items, createdAt, updatedAt, isArchived, archivedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let decodedIcon = try c.decodeIfPresent(String.self, forKey: .iconName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconName = decodedIcon.isEmpty ? Self.defaultIconName : decodedIcon
        items = try c.decodeIfPresent([ProjectHubItem].self, forKey: .items) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
    }

    public var hubURL: URL {
        ProjectHubLocationURL.make(hubID: id)
    }

    public var pinnedItems: [ProjectHubItem] {
        items
            .compactMap { item -> (slot: Int, item: ProjectHubItem)? in
                guard let slot = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) else { return nil }
                return (slot, item)
            }
            .sorted { $0.slot < $1.slot }
            .map(\.item)
    }

    public func pinnedItem(forSlot slot: Int) -> ProjectHubItem? {
        guard (1...ProjectHubItem.maxPinnedSlots).contains(slot) else { return nil }
        return items.first { $0.pinnedSlot == slot }
    }

    public func filteredItems(category: ProjectHubCategoryFilter, query: String) -> [ProjectHubItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard category.matches(item) else { return false }
            guard !q.isEmpty else { return true }
            return item.displayTitle.localizedCaseInsensitiveContains(q)
                || item.displaySubtitle.localizedCaseInsensitiveContains(q)
                || item.target.localizedCaseInsensitiveContains(q)
                || item.tags.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }
}

public struct SmartFolder: Codable, Identifiable, Hashable, Sendable {
    public static let defaultIconName = "folder.badge.gearshape"

    public var id: UUID
    public var name: String
    public var query: String
    public var ruleGroup: SearchRuleGroup?
    public var scope: SearchScope
    public var scopePath: String?
    public var matchContent: Bool
    public var rawSpotlightPredicate: String?
    public var rawSpotlightScopes: [String]?
    public var isReadOnly: Bool
    public var sourceFilePath: String?
    public var iconName: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        query: String,
        ruleGroup: SearchRuleGroup? = nil,
        scope: SearchScope = .spotlight,
        scopePath: String? = nil,
        matchContent: Bool = false,
        rawSpotlightPredicate: String? = nil,
        rawSpotlightScopes: [String]? = nil,
        isReadOnly: Bool = false,
        sourceFilePath: String? = nil,
        iconName: String = SmartFolder.defaultIconName,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.query = query
        self.ruleGroup = ruleGroup
        self.scope = scope
        self.scopePath = scopePath
        self.matchContent = matchContent
        self.rawSpotlightPredicate = rawSpotlightPredicate
        self.rawSpotlightScopes = rawSpotlightScopes
        self.isReadOnly = isReadOnly
        self.sourceFilePath = sourceFilePath
        self.iconName = iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultIconName : iconName
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case query
        case ruleGroup
        case scope
        case scopePath
        case matchContent
        case rawSpotlightPredicate
        case rawSpotlightScopes
        case isReadOnly
        case sourceFilePath
        case iconName
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "智能文件夹"
        query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        ruleGroup = try c.decodeIfPresent(SearchRuleGroup.self, forKey: .ruleGroup)
        scope = try c.decodeIfPresent(SearchScope.self, forKey: .scope) ?? .spotlight
        scopePath = try c.decodeIfPresent(String.self, forKey: .scopePath)
        matchContent = try c.decodeIfPresent(Bool.self, forKey: .matchContent) ?? false
        rawSpotlightPredicate = try c.decodeIfPresent(String.self, forKey: .rawSpotlightPredicate)
        rawSpotlightScopes = try c.decodeIfPresent([String].self, forKey: .rawSpotlightScopes)
        isReadOnly = try c.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        sourceFilePath = try c.decodeIfPresent(String.self, forKey: .sourceFilePath)
        let decodedIcon = try c.decodeIfPresent(String.self, forKey: .iconName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconName = decodedIcon.isEmpty ? Self.defaultIconName : decodedIcon
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// Returns the effective structured `SearchQuery`, preferring persisted `ruleGroup` and falling back to `query`.
    public var effectiveSearchQuery: SearchQuery {
        if let ruleGroup {
            return SearchQuery(ruleGroup: ruleGroup, rawQuery: query.isEmpty ? nil : query)
        }
        return SearchQuery(rawQuery: query)
    }
}

public struct SavedWindowFrame: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(rect: NSRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var nsRect: NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }

    public func isApproximatelyEqual(to other: SavedWindowFrame, tolerance: Double = 8.0) -> Bool {
        abs(x - other.x) <= tolerance
            && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}

/// Sizing behavior for the standalone Peek window.
public enum PeekSizingMode: String, Codable, CaseIterable, Sendable {
    case fixed
    case perFile
}

public struct WorkspaceWindowLayout: Codable, Hashable, Sendable {
    public var windowFrame: SavedWindowFrame?
    public var showSidebar: Bool
    public var sidebarWidth: Double
    public var sidebarCompactRail: Bool
    public var showPreview: Bool
    public var previewWidth: Double
    public var previewCompactWidth: Bool
    public var rightPanelMode: RightPanelMode
    public var showStash: Bool
    public var activeTabIndex: Int

    public init(
        windowFrame: SavedWindowFrame? = nil,
        showSidebar: Bool = true,
        sidebarWidth: Double = Double(DesignTokens.sidebarDefaultWidth),
        sidebarCompactRail: Bool = false,
        showPreview: Bool = true,
        previewWidth: Double = Double(DesignTokens.previewDefaultWidth),
        previewCompactWidth: Bool = false,
        rightPanelMode: RightPanelMode = .preview,
        showStash: Bool = false,
        activeTabIndex: Int = 0
    ) {
        self.windowFrame = windowFrame
        self.showSidebar = showSidebar
        self.sidebarWidth = sidebarWidth
        self.sidebarCompactRail = sidebarCompactRail
        self.showPreview = showPreview
        self.previewWidth = previewWidth
        self.previewCompactWidth = previewCompactWidth
        self.rightPanelMode = rightPanelMode
        self.showStash = showStash
        self.activeTabIndex = activeTabIndex
    }

    private enum CodingKeys: String, CodingKey {
        case windowFrame, showSidebar, sidebarWidth, sidebarCompactRail, showPreview, previewWidth, previewCompactWidth, rightPanelMode, showStash,
            activeTabIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        windowFrame = try c.decodeIfPresent(SavedWindowFrame.self, forKey: .windowFrame)
        showSidebar = try c.decodeIfPresent(Bool.self, forKey: .showSidebar) ?? true
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? Double(DesignTokens.sidebarDefaultWidth)
        sidebarCompactRail = try c.decodeIfPresent(Bool.self, forKey: .sidebarCompactRail) ?? false
        showPreview = try c.decodeIfPresent(Bool.self, forKey: .showPreview) ?? true
        previewWidth = try c.decodeIfPresent(Double.self, forKey: .previewWidth) ?? Double(DesignTokens.previewDefaultWidth)
        previewCompactWidth = try c.decodeIfPresent(Bool.self, forKey: .previewCompactWidth) ?? false
        rightPanelMode = try c.decodeIfPresent(RightPanelMode.self, forKey: .rightPanelMode) ?? .preview
        showStash = try c.decodeIfPresent(Bool.self, forKey: .showStash) ?? false
        activeTabIndex = try c.decodeIfPresent(Int.self, forKey: .activeTabIndex) ?? 0
    }
}

public enum TabTintColor: String, CaseIterable, Codable, Hashable, Sendable {
    case red
    case orange
    case yellow
    case green
    case blue
    case purple
    case gray

    public var localizedName: String {
        switch self {
        case .red:
            return GotooL10n.text("tabTint.color.red", defaultValue: "Red")
        case .orange:
            return GotooL10n.text("tabTint.color.orange", defaultValue: "Orange")
        case .yellow:
            return GotooL10n.text("tabTint.color.yellow", defaultValue: "Yellow")
        case .green:
            return GotooL10n.text("tabTint.color.green", defaultValue: "Green")
        case .blue:
            return GotooL10n.text("tabTint.color.blue", defaultValue: "Blue")
        case .purple:
            return GotooL10n.text("tabTint.color.purple", defaultValue: "Purple")
        case .gray:
            return GotooL10n.text("tabTint.color.gray", defaultValue: "Gray")
        }
    }

    public var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        }
    }

    public func dotColor(for theme: ResolvedTheme) -> NSColor {
        switch self {
        case .yellow:
            return theme.isDark ? NSColor.systemYellow : NSColor.systemYellow.blended(withFraction: 0.18, of: .systemOrange) ?? .systemYellow
        default:
            return nsColor
        }
    }

    public func pillFillColor(for theme: ResolvedTheme, isActive: Bool, isHovered: Bool) -> NSColor {
        let base = nsColor
        let alpha: CGFloat
        if isActive {
            alpha = theme.isDark ? 0.18 : 0.12
        } else if isHovered {
            alpha = theme.isDark ? 0.14 : 0.10
        } else {
            alpha = theme.isDark ? 0.09 : 0.07
        }
        return base.withAlphaComponent(alpha)
    }

    public func pillBorderColor(for theme: ResolvedTheme, isActive: Bool) -> NSColor {
        if theme.isIncreasedContrast {
            return dotColor(for: theme).withAlphaComponent(isActive ? 0.85 : 0.65)
        }
        if isActive {
            return dotColor(for: theme).withAlphaComponent(theme.isDark ? 0.34 : 0.26)
        }
        return dotColor(for: theme).withAlphaComponent(theme.isDark ? 0.20 : 0.16)
    }

    public func menuSwatchImage(diameter: CGFloat = 10) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        let img = NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 0.75, dy: 0.75)
            let path = NSBezierPath(ovalIn: inset)
            self.nsColor.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.16).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
        img.isTemplate = false
        return img
    }
}

public struct FolderNoteChecklistItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var isDone: Bool

    public init(id: UUID = UUID(), text: String, isDone: Bool = false) {
        self.id = id
        self.text = text
        self.isDone = isDone
    }

    public var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEmpty: Bool {
        trimmedText.isEmpty
    }
}

public struct FolderNote: Codable, Hashable, Sendable {
    public var text: String
    public var color: TabTintColor?
    public var checklist: [FolderNoteChecklistItem]

    private enum CodingKeys: String, CodingKey {
        case text
        case color
        case checklist
    }

    public init(text: String, color: TabTintColor? = nil, checklist: [FolderNoteChecklistItem] = []) {
        self.text = text
        self.color = color
        self.checklist = checklist
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.color = try container.decodeIfPresent(TabTintColor.self, forKey: .color)
        self.checklist = try container.decodeIfPresent([FolderNoteChecklistItem].self, forKey: .checklist) ?? []
    }

    public var nonEmptyChecklist: [FolderNoteChecklistItem] {
        checklist.filter { !$0.isEmpty }
    }

    public var totalCount: Int {
        nonEmptyChecklist.count
    }

    public var completedCount: Int {
        nonEmptyChecklist.reduce(0) { $0 + ($1.isDone ? 1 : 0) }
    }

    public var hasChecklist: Bool {
        totalCount > 0
    }

    public var progressBadgeText: String? {
        guard hasChecklist else { return nil }
        return "\(completedCount)/\(totalCount)"
    }

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasChecklist
    }

    public var firstLine: String {
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        let items = nonEmptyChecklist
        if let firstUnchecked = items.first(where: { !$0.isDone }) {
            return firstUnchecked.trimmedText
        }
        if let firstAny = items.first {
            return firstAny.trimmedText
        }
        return ""
    }

    public var finderCommentFallbackText: String {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return
            nonEmptyChecklist
            .map { ($0.isDone ? "[x] " : "[ ] ") + $0.trimmedText }
            .joined(separator: "\n")
    }
}

public struct SavedPaneTab: Codable, Hashable, Sendable {
    public var path: String
    public var customTitle: String?
    public var tintColor: TabTintColor?
    public var isPinned: Bool
    public var isLocked: Bool

    public init(
        path: String,
        customTitle: String? = nil,
        tintColor: TabTintColor? = nil,
        isPinned: Bool = false,
        isLocked: Bool = false
    ) {
        self.path = path
        self.customTitle = customTitle
        self.tintColor = tintColor
        self.isPinned = isPinned
        self.isLocked = isLocked
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case customTitle
        case tintColor
        case isPinned
        case isLocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        tintColor = try c.decodeIfPresent(TabTintColor.self, forKey: .tintColor)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
    }
}

public struct SavedWorkspaceTab: Codable, Hashable, Sendable {
    public var layout: PaneLayout
    public var panePaths: [String]
    public var customTitle: String?
    public var tintColor: TabTintColor?
    public var viewModes: [ViewMode]
    public var isPinned: Bool
    public var syncBrowsing: Bool
    public var activePaneIndex: Int
    public var paneTabs: [[SavedPaneTab]]?
    public var activePaneTabIndices: [Int]?

    public init(
        layout: PaneLayout,
        panePaths: [String],
        customTitle: String? = nil,
        tintColor: TabTintColor? = nil,
        viewModes: [ViewMode] = [],
        isPinned: Bool = false,
        syncBrowsing: Bool = false,
        activePaneIndex: Int = 0,
        paneTabs: [[SavedPaneTab]]? = nil,
        activePaneTabIndices: [Int]? = nil
    ) {
        self.layout = layout
        self.panePaths = panePaths
        self.customTitle = customTitle
        self.tintColor = tintColor
        self.viewModes = viewModes
        self.isPinned = isPinned
        self.syncBrowsing = syncBrowsing
        self.activePaneIndex = activePaneIndex
        self.paneTabs = paneTabs
        self.activePaneTabIndices = activePaneTabIndices
    }

    private enum CodingKeys: String, CodingKey {
        case layout, panePaths, customTitle, tintColor, viewModes, isPinned, syncBrowsing, activePaneIndex, paneTabs, activePaneTabIndices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layout = try c.decode(PaneLayout.self, forKey: .layout)
        panePaths = try c.decode([String].self, forKey: .panePaths)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        tintColor = try c.decodeIfPresent(TabTintColor.self, forKey: .tintColor)
        viewModes = try c.decodeIfPresent([ViewMode].self, forKey: .viewModes) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        syncBrowsing = try c.decodeIfPresent(Bool.self, forKey: .syncBrowsing) ?? false
        activePaneIndex = try c.decodeIfPresent(Int.self, forKey: .activePaneIndex) ?? 0
        paneTabs = try c.decodeIfPresent([[SavedPaneTab]].self, forKey: .paneTabs)
        activePaneTabIndices = try c.decodeIfPresent([Int].self, forKey: .activePaneTabIndices)
    }
}

public struct SavedWorkspace: Codable, Identifiable, Hashable, Sendable {
    public static let defaultIconName = "square.stack.3d.up"
    public static let iconChoices: [String] = [
        "square.stack.3d.up",
        "folder.fill",
        "hammer.fill",
        "terminal.fill",
        "doc.text.fill",
        "photo.on.rectangle.angled",
        "globe",
        "sparkles",
        "archivebox.fill",
        "briefcase.fill",
    ]

    public var id: UUID
    public var name: String
    public var tabs: [SavedWorkspaceTab]
    public var updatedAt: Date
    public var iconName: String
    public var windowLayout: WorkspaceWindowLayout?
    public var linkedHubID: UUID?

    public init(
        id: UUID = UUID(),
        name: String,
        tabs: [SavedWorkspaceTab],
        updatedAt: Date = Date(),
        iconName: String = SavedWorkspace.defaultIconName,
        windowLayout: WorkspaceWindowLayout? = nil,
        linkedHubID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.tabs = tabs
        self.updatedAt = updatedAt
        self.iconName = iconName
        self.windowLayout = windowLayout
        self.linkedHubID = linkedHubID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, tabs, updatedAt, iconName, windowLayout, linkedHubID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        tabs = try c.decode([SavedWorkspaceTab].self, forKey: .tabs)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        let decodedIcon = try c.decodeIfPresent(String.self, forKey: .iconName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconName = decodedIcon.isEmpty ? SavedWorkspace.defaultIconName : decodedIcon
        windowLayout = try c.decodeIfPresent(WorkspaceWindowLayout.self, forKey: .windowLayout)
        linkedHubID = try c.decodeIfPresent(UUID.self, forKey: .linkedHubID)
    }

    public var layoutSummaryText: String {
        let tabCount = max(1, tabs.count)
        let firstLayout = tabs.first?.layout.displayName ?? PaneLayout.single.displayName
        var parts: [String] = ["\(tabCount) 标签", firstLayout]
        if let wl = windowLayout {
            var panels: [String] = []
            if wl.showSidebar { panels.append("侧栏") }
            if wl.showPreview {
                panels.append(wl.rightPanelMode == .terminal ? "终端" : "检查器")
            }
            if wl.showStash { panels.append("暂存架") }
            if !panels.isEmpty {
                parts.append(panels.joined(separator: "/"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

public struct WorkspaceChangeSummary: Equatable, Sendable {
    public let hasChanges: Bool
    public let tabDelta: Int
    public let paneLayoutChanged: Bool
    public let pathOrViewChanged: Bool
    public let windowLayoutChanged: Bool

    public init(
        hasChanges: Bool = false,
        tabDelta: Int = 0,
        paneLayoutChanged: Bool = false,
        pathOrViewChanged: Bool = false,
        windowLayoutChanged: Bool = false
    ) {
        self.hasChanges = hasChanges
        self.tabDelta = tabDelta
        self.paneLayoutChanged = paneLayoutChanged
        self.pathOrViewChanged = pathOrViewChanged
        self.windowLayoutChanged = windowLayoutChanged
    }

    public var shortDescription: String {
        guard hasChanges else { return "已同步" }
        if tabDelta > 0 { return "+\(tabDelta) 标签" }
        if tabDelta < 0 { return "-\(-tabDelta) 标签" }
        if paneLayoutChanged { return "分栏变动" }
        if windowLayoutChanged { return "布局变动" }
        if pathOrViewChanged { return "路径变动" }
        return "已变动"
    }
}

public struct SavedTabGroup: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var tabs: [SavedWorkspaceTab]
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, tabs: [SavedWorkspaceTab], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.tabs = tabs
        self.createdAt = createdAt
    }
}

public enum ServerProtocolKind: String, CaseIterable, Codable, Sendable {
    case webdav = "WebDAV"
    case sftp = "SFTP"
    case ssh = "SSH"
    case smb = "SMB"
    case ftp = "FTP"
    case s3 = "S3"

    public var defaultPort: Int {
        switch self {
        case .webdav, .s3: return 443
        case .sftp, .ssh: return 22
        case .smb: return 445
        case .ftp: return 21
        }
    }
}

/// How a saved server connection overrides global post-transfer checksum verification.
public enum ServerChecksumVerificationOverride: String, CaseIterable, Codable, Hashable, Sendable {
    case inherit
    case enabled
    case disabled

    public var localizedTitle: String {
        switch self {
        case .inherit:
            return GotooL10n.text("enum.serverChecksumOverride.inherit", defaultValue: "Inherit Global")
        case .enabled:
            return GotooL10n.text("enum.serverChecksumOverride.enabled", defaultValue: "Enabled")
        case .disabled:
            return GotooL10n.text("enum.serverChecksumOverride.disabled", defaultValue: "Disabled")
        }
    }
}

public enum ServerProxyMode: String, CaseIterable, Codable, Hashable, Sendable {
    case none
    case http
    case socks5

    public var localizedTitle: String {
        switch self {
        case .none:
            return GotooL10n.text("connectServer.proxyMode.none", defaultValue: "None")
        case .http:
            return GotooL10n.text("connectServer.proxyMode.http", defaultValue: "HTTP CONNECT")
        case .socks5:
            return GotooL10n.text("connectServer.proxyMode.socks5", defaultValue: "SOCKS5")
        }
    }

    public var defaultPort: Int {
        switch self {
        case .none:
            return 0
        case .http:
            return 8080
        case .socks5:
            return 1080
        }
    }
}

public struct ServerProxyConfig: Codable, Hashable, Sendable {
    public var mode: ServerProxyMode
    public var host: String
    public var port: Int
    public var username: String?

    public init(
        mode: ServerProxyMode = .none,
        host: String = "",
        port: Int = 0,
        username: String? = nil
    ) {
        self.mode = mode
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.host = trimmedHost
        self.port = port
        let trimmedUser = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = (trimmedUser?.isEmpty == false) ? trimmedUser : nil
    }

    public var isEnabled: Bool {
        mode != .none && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...65535).contains(port)
    }

    public var formattedEndpoint: String {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if cleanHost.contains(":") {
            return "[\(cleanHost)]:\(port)"
        }
        return "\(cleanHost):\(port)"
    }

    private static let forbiddenShellCharacters = CharacterSet(charactersIn: ";|&`$(){}[]<>'\"\\!*?~")

    public static func validateHost(_ raw: String) -> Result<String, FileOpError> {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard !trimmed.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.proxyHostRequired",
                        defaultValue: "Please enter a proxy host."
                    )
                )
            )
        }
        let hasControlOrSpace = trimmed.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        let hasForbidden = trimmed.unicodeScalars.contains { forbiddenShellCharacters.contains($0) }
        guard !trimmed.hasPrefix("-"), !hasControlOrSpace, !hasForbidden else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidProxyHost",
                        defaultValue: "Invalid proxy host: cannot start with '-' or contain whitespace or shell characters."
                    )
                )
            )
        }
        let allowedHostChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-")
        guard trimmed.unicodeScalars.allSatisfy({ allowedHostChars.contains($0) }) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidProxyHost",
                        defaultValue: "Invalid proxy host: cannot start with '-' or contain whitespace or shell characters."
                    )
                )
            )
        }
        return .success(trimmed)
    }

    public static func validatePort(_ port: Int) -> Result<Int, FileOpError> {
        guard (1...65535).contains(port) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidProxyPort",
                        defaultValue: "Invalid proxy port: enter a number between 1 and 65535."
                    )
                )
            )
        }
        return .success(port)
    }

    public static func validateUsername(_ raw: String?) -> Result<String?, FileOpError> {
        guard let raw else { return .success(nil) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }
        let hasControlOrSpace = trimmed.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        let hasForbidden = trimmed.unicodeScalars.contains { forbiddenShellCharacters.contains($0) }
        let hasColon = trimmed.contains(":")
        guard !trimmed.hasPrefix("-"), !hasControlOrSpace, !hasForbidden, !hasColon else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidProxyUsername",
                        defaultValue: "Invalid proxy username: cannot start with '-' or contain whitespace or shell characters."
                    )
                )
            )
        }
        return .success(trimmed)
    }

    public func validated() -> Result<ServerProxyConfig, FileOpError> {
        if mode == .none {
            return .success(ServerProxyConfig(mode: .none, host: "", port: 0, username: nil))
        }
        let validHost: String
        switch Self.validateHost(host) {
        case .success(let value): validHost = value
        case .failure(let err): return .failure(err)
        }
        let validPort: Int
        switch Self.validatePort(port) {
        case .success(let value): validPort = value
        case .failure(let err): return .failure(err)
        }
        let validUser: String?
        switch Self.validateUsername(username) {
        case .success(let value): validUser = value
        case .failure(let err): return .failure(err)
        }
        return .success(ServerProxyConfig(mode: mode, host: validHost, port: validPort, username: validUser))
    }
}

public enum FTPTLSMode: String, CaseIterable, Codable, Hashable, Sendable {
    case plain
    case explicit
    case implicit

    public var usesTLS: Bool {
        self != .plain
    }

    public var localizedTitle: String {
        switch self {
        case .plain:
            return GotooL10n.text("enum.ftpTLSMode.plain", defaultValue: "Plain FTP (No Encryption)")
        case .explicit:
            return GotooL10n.text("enum.ftpTLSMode.explicit", defaultValue: "Explicit FTPS (AUTH TLS)")
        case .implicit:
            return GotooL10n.text("enum.ftpTLSMode.implicit", defaultValue: "Implicit FTPS (TLS)")
        }
    }
}

public enum FTPDataMode: String, CaseIterable, Codable, Hashable, Sendable {
    case passive
    case passiveIPv4
    case active

    public var localizedTitle: String {
        switch self {
        case .passive:
            return GotooL10n.text("enum.ftpDataMode.passive", defaultValue: "Passive (EPSV / PASV)")
        case .passiveIPv4:
            return GotooL10n.text("enum.ftpDataMode.passiveIPv4", defaultValue: "Passive (IPv4 PASV Fallback)")
        case .active:
            return GotooL10n.text("enum.ftpDataMode.active", defaultValue: "Active (PORT)")
        }
    }
}

public enum FTPTransferType: String, CaseIterable, Codable, Hashable, Sendable {
    case binary
    case ascii
    case auto

    public var localizedTitle: String {
        switch self {
        case .binary:
            return GotooL10n.text("enum.ftpTransferType.binary", defaultValue: "Binary (TYPE I)")
        case .ascii:
            return GotooL10n.text("enum.ftpTransferType.ascii", defaultValue: "ASCII (TYPE A)")
        case .auto:
            return GotooL10n.text("enum.ftpTransferType.auto", defaultValue: "Auto by Extension")
        }
    }
}

public enum FTPCharacterEncoding: String, CaseIterable, Codable, Hashable, Sendable {
    case utf8 = "utf-8"
    case isoLatin1 = "iso-8859-1"
    case windows1252 = "windows-1252"
    case gb18030 = "gb18030"
    case shiftJIS = "shift_jis"
    case big5 = "big5"

    public var stringEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .isoLatin1:
            return .isoLatin1
        case .windows1252:
            return .windowsCP1252
        case .gb18030:
            return String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            )
        case .shiftJIS:
            return .shiftJIS
        case .big5:
            return String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.big5.rawValue)
                )
            )
        }
    }

    public var localizedTitle: String {
        switch self {
        case .utf8:
            return GotooL10n.text("enum.ftpCharset.utf8", defaultValue: "UTF-8 (Default)")
        case .isoLatin1:
            return GotooL10n.text("enum.ftpCharset.isoLatin1", defaultValue: "ISO-8859-1 (Western European)")
        case .windows1252:
            return GotooL10n.text("enum.ftpCharset.windows1252", defaultValue: "Windows-1252 (Western)")
        case .gb18030:
            return GotooL10n.text("enum.ftpCharset.gb18030", defaultValue: "GB18030 (Simplified Chinese)")
        case .shiftJIS:
            return GotooL10n.text("enum.ftpCharset.shiftJIS", defaultValue: "Shift_JIS (Japanese)")
        case .big5:
            return GotooL10n.text("enum.ftpCharset.big5", defaultValue: "Big5 (Traditional Chinese)")
        }
    }
}

public struct ServerConnectionConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ServerProtocolKind
    public var host: String
    public var port: Int
    public var username: String
    public var basePath: String
    public var useTLS: Bool
    public var allowInsecureTLS: Bool
    public var sshIdentityFile: String?
    public var proxyJump: String?
    public var useTailscaleSSH: Bool
    public var groupPath: [String]
    public var skipRuleOverrideMode: ServerSkipRuleOverrideMode
    public var disabledSkipPresetKeys: [String]
    public var customSkipRules: [TransferSkipRule]
    public var updatedAt: Date?
    public var webURL: String?
    public var webRootPath: String?
    public var conflictPolicyOverride: ConflictPolicyOption?
    public var checksumVerificationOverride: ServerChecksumVerificationOverride
    public var transferMetadataOverrideMode: ServerTransferMetadataOverrideMode
    public var preserveTimestampsOverride: Bool?
    public var preservePermissionsOverride: Bool?
    public var uploadFileModeOverride: String?
    public var uploadFolderModeOverride: String?
    public var s3Region: String?
    public var s3Bucket: String?
    public var s3UsePathStyle: Bool
    public var s3SessionTokenKeychainKey: String?
    public var ftpTLSMode: FTPTLSMode
    public var ftpDataMode: FTPDataMode
    public var ftpTransferType: FTPTransferType
    public var ftpASCIIExtensions: [String]
    public var ftpCharacterEncoding: FTPCharacterEncoding
    public var maxConcurrentTransfers: Int?
    public var connectTimeoutSeconds: Int?
    public var keepAliveIntervalSeconds: Int?
    public var controlPersistSeconds: Int?
    public var customProxy: ServerProxyConfig?

    public static let defaultFTPASCIIExtensions: [String] = [
        "txt", "csv", "tsv", "log", "md", "html", "htm", "css", "js", "json", "xml",
        "yaml", "yml", "ini", "conf", "cfg", "sh", "py", "rb", "php", "pl", "sql",
    ]

    public static func legacyFTPTLSMode(useTLS: Bool, port: Int) -> FTPTLSMode {
        guard useTLS else { return .plain }
        return port == 990 ? .implicit : .explicit
    }

    public static func normalizeFTPASCIIExtensions(_ extensions: [String]) -> [String] {
        var seen: Set<String> = []
        var normalized: [String] = []
        for raw in extensions {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            normalized.append(trimmed)
        }
        return normalized
    }

    public static func parseFTPASCIIExtensions(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",; \t\r\n")
        return normalizeFTPASCIIExtensions(raw.components(separatedBy: separators))
    }

    public var ftpASCIIExtensionsDisplayString: String {
        ftpASCIIExtensions.joined(separator: ", ")
    }

    public static func normalizeGroupPath(_ path: [String]) -> [String] {
        path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func parseGroupPath(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: "/>\\")
        return normalizeGroupPath(raw.components(separatedBy: separators))
    }

    public static func normalizedWebURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            var components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
            !host.isEmpty
        else {
            return nil
        }
        components.scheme = scheme
        return components.url?.absoluteString
    }

    public static func normalizedWebRootPath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let segments = normalizedPathSegments(trimmed) else { return nil }
        if segments.isEmpty {
            return "/"
        }
        return "/" + segments.joined(separator: "/")
    }

    private static func normalizedPathSegments(_ path: String) -> [String]? {
        var resolved: [String] = []
        for rawSegment in path.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(rawSegment)
            if segment == "." {
                continue
            }
            if segment == ".." {
                if resolved.isEmpty {
                    return nil
                }
                resolved.removeLast()
                continue
            }
            resolved.append(segment)
        }
        return resolved
    }

    public var hasValidWebURL: Bool {
        Self.normalizedWebURL(webURL) != nil
    }

    public func mappedWebURL(forRemotePath remotePath: String, isDirectory: Bool = false) -> URL? {
        guard let normalizedBase = Self.normalizedWebURL(webURL),
            var components = URLComponents(string: normalizedBase),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
            !host.isEmpty
        else {
            return nil
        }

        let effectiveRoot = Self.normalizedWebRootPath(webRootPath) ?? Self.normalizedWebRootPath(basePath) ?? "/"
        guard let rootSegments = Self.normalizedPathSegments(effectiveRoot),
            let targetSegments = Self.normalizedPathSegments(remotePath)
        else {
            return nil
        }

        guard targetSegments.count >= rootSegments.count,
            Array(targetSegments.prefix(rootSegments.count)) == rootSegments
        else {
            return nil
        }

        let relativeSegments = targetSegments.dropFirst(rootSegments.count)
        var segmentAllowed = CharacterSet.urlPathAllowed
        segmentAllowed.remove(charactersIn: "/?#%")

        var encodedRelative: [String] = []
        encodedRelative.reserveCapacity(relativeSegments.count)
        for segment in relativeSegments {
            guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) else {
                return nil
            }
            encodedRelative.append(encoded)
        }

        var baseEncodedPath = components.percentEncodedPath
        while baseEncodedPath.hasSuffix("/") {
            baseEncodedPath.removeLast()
        }

        var joinedPath = baseEncodedPath
        for segment in encodedRelative {
            joinedPath += "/\(segment)"
        }
        if isDirectory {
            if !joinedPath.hasSuffix("/") {
                joinedPath += "/"
            }
        } else if joinedPath.isEmpty {
            joinedPath = "/"
        }

        components.scheme = scheme
        components.percentEncodedPath = joinedPath
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public var groupPathDisplayString: String {
        groupPath.joined(separator: " / ")
    }

    public init(
        id: UUID = UUID(),
        name: String,
        kind: ServerProtocolKind,
        host: String,
        port: Int? = nil,
        username: String = "",
        basePath: String = "/",
        useTLS: Bool = true,
        allowInsecureTLS: Bool = false,
        sshIdentityFile: String? = nil,
        proxyJump: String? = nil,
        useTailscaleSSH: Bool = false,
        groupPath: [String] = [],
        skipRuleOverrideMode: ServerSkipRuleOverrideMode = .inherit,
        disabledSkipPresetKeys: [String] = [],
        customSkipRules: [TransferSkipRule] = [],
        updatedAt: Date? = nil,
        webURL: String? = nil,
        webRootPath: String? = nil,
        conflictPolicyOverride: ConflictPolicyOption? = nil,
        checksumVerificationOverride: ServerChecksumVerificationOverride = .inherit,
        transferMetadataOverrideMode: ServerTransferMetadataOverrideMode = .inherit,
        preserveTimestampsOverride: Bool? = nil,
        preservePermissionsOverride: Bool? = nil,
        uploadFileModeOverride: String? = nil,
        uploadFolderModeOverride: String? = nil,
        s3Region: String? = nil,
        s3Bucket: String? = nil,
        s3UsePathStyle: Bool = false,
        s3SessionTokenKeychainKey: String? = nil,
        ftpTLSMode: FTPTLSMode? = nil,
        ftpDataMode: FTPDataMode = .passive,
        ftpTransferType: FTPTransferType = .binary,
        ftpASCIIExtensions: [String] = ServerConnectionConfig.defaultFTPASCIIExtensions,
        ftpCharacterEncoding: FTPCharacterEncoding = .utf8,
        maxConcurrentTransfers: Int? = nil,
        connectTimeoutSeconds: Int? = nil,
        keepAliveIntervalSeconds: Int? = nil,
        controlPersistSeconds: Int? = nil,
        customProxy: ServerProxyConfig? = nil
    ) {
        let resolvedPort = port ?? kind.defaultPort
        let resolvedFTPTLSMode = ftpTLSMode ?? Self.legacyFTPTLSMode(useTLS: useTLS, port: resolvedPort)
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = resolvedPort
        self.username = username
        self.basePath = basePath
        self.useTLS = (kind == .ftp && ftpTLSMode != nil) ? resolvedFTPTLSMode.usesTLS : useTLS
        self.allowInsecureTLS = allowInsecureTLS
        self.sshIdentityFile = sshIdentityFile
        self.proxyJump = proxyJump
        self.useTailscaleSSH = useTailscaleSSH
        self.groupPath = Self.normalizeGroupPath(groupPath)
        self.skipRuleOverrideMode = skipRuleOverrideMode
        self.disabledSkipPresetKeys = disabledSkipPresetKeys
        self.customSkipRules = customSkipRules
        self.updatedAt = updatedAt
        self.webURL = Self.normalizedWebURL(webURL)
        self.webRootPath = Self.normalizedWebRootPath(webRootPath)
        self.conflictPolicyOverride = conflictPolicyOverride
        self.checksumVerificationOverride = checksumVerificationOverride
        self.transferMetadataOverrideMode = transferMetadataOverrideMode
        self.preserveTimestampsOverride = preserveTimestampsOverride
        self.preservePermissionsOverride = preservePermissionsOverride
        self.uploadFileModeOverride = TransferMetadataPolicy.normalizeOctalMode(uploadFileModeOverride)
        self.uploadFolderModeOverride = TransferMetadataPolicy.normalizeOctalMode(uploadFolderModeOverride)
        let trimmedRegion = s3Region?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.s3Region = (trimmedRegion?.isEmpty == false) ? trimmedRegion : nil
        let trimmedBucket = s3Bucket?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.s3Bucket = (trimmedBucket?.isEmpty == false) ? trimmedBucket : nil
        self.s3UsePathStyle = s3UsePathStyle
        let trimmedTokenKey = s3SessionTokenKeychainKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.s3SessionTokenKeychainKey = (trimmedTokenKey?.isEmpty == false) ? trimmedTokenKey : nil
        self.ftpTLSMode = resolvedFTPTLSMode
        self.ftpDataMode = ftpDataMode
        self.ftpTransferType = ftpTransferType
        self.ftpASCIIExtensions = Self.normalizeFTPASCIIExtensions(ftpASCIIExtensions)
        self.ftpCharacterEncoding = ftpCharacterEncoding
        self.maxConcurrentTransfers = maxConcurrentTransfers.map { max(1, min(16, $0)) }
        self.connectTimeoutSeconds = connectTimeoutSeconds.map { max(1, min(300, $0)) }
        self.keepAliveIntervalSeconds = keepAliveIntervalSeconds.map { max(0, min(600, $0)) }
        self.controlPersistSeconds = controlPersistSeconds.map { max(10, min(3600, $0)) }
        if let customProxy, customProxy.mode != .none {
            self.customProxy = customProxy
        } else {
            self.customProxy = nil
        }
    }

    public var effectiveMaxConcurrentTransfers: Int? {
        guard let value = maxConcurrentTransfers, value > 0 else { return nil }
        return max(1, min(16, value))
    }

    public func effectiveConnectTimeoutSeconds(default defaultValue: Int) -> Int {
        guard let value = connectTimeoutSeconds, value > 0 else { return defaultValue }
        return max(1, min(300, value))
    }

    public var effectiveKeepAliveIntervalSeconds: Int? {
        guard kind != .smb, let value = keepAliveIntervalSeconds else { return nil }
        let clamped = max(0, min(600, value))
        return clamped > 0 ? clamped : nil
    }

    public var effectiveControlPersistSeconds: Int? {
        guard let value = controlPersistSeconds, value > 0 else { return nil }
        return max(10, min(3600, value))
    }

    public var activeCustomProxy: ServerProxyConfig? {
        guard kind != .smb, let customProxy, customProxy.mode != .none else { return nil }
        return customProxy
    }

    public var effectiveS3Region: String {
        let trimmed = s3Region?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "us-east-1" : trimmed
    }

    public var effectiveS3SessionTokenAccountKey: String {
        let trimmed = s3SessionTokenKeychainKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "\(id.uuidString):s3-session-token" : trimmed
    }

    public func effectiveConflictPolicy(globalDefault: ConflictPolicyOption) -> ConflictPolicyOption {
        conflictPolicyOverride ?? globalDefault
    }

    public func effectiveChecksumVerificationEnabled(globalDefault: Bool) -> Bool {
        switch checksumVerificationOverride {
        case .inherit:
            return globalDefault
        case .enabled:
            return true
        case .disabled:
            return false
        }
    }

    public func effectiveTransferMetadataPolicy(
        global: TransferMetadataPolicy = TransferMetadataPolicy.currentGlobal()
    ) -> TransferMetadataPolicy {
        switch transferMetadataOverrideMode {
        case .inherit:
            return global
        case .custom:
            return TransferMetadataPolicy(
                preserveTimestamps: preserveTimestampsOverride ?? global.preserveTimestamps,
                preservePermissions: preservePermissionsOverride ?? global.preservePermissions,
                defaultUploadFileMode: uploadFileModeOverride,
                defaultUploadFolderMode: uploadFolderModeOverride
            )
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(ServerProtocolKind.self, forKey: .kind)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? kind.defaultPort
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        basePath = try c.decodeIfPresent(String.self, forKey: .basePath) ?? "/"
        useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? true
        allowInsecureTLS = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureTLS) ?? false
        sshIdentityFile = try c.decodeIfPresent(String.self, forKey: .sshIdentityFile)
        proxyJump = try c.decodeIfPresent(String.self, forKey: .proxyJump)
        useTailscaleSSH = try c.decodeIfPresent(Bool.self, forKey: .useTailscaleSSH) ?? false
        let decodedGroupPath = try c.decodeIfPresent([String].self, forKey: .groupPath) ?? []
        groupPath = Self.normalizeGroupPath(decodedGroupPath)
        skipRuleOverrideMode = try c.decodeIfPresent(ServerSkipRuleOverrideMode.self, forKey: .skipRuleOverrideMode) ?? .inherit
        disabledSkipPresetKeys = try c.decodeIfPresent([String].self, forKey: .disabledSkipPresetKeys) ?? []
        customSkipRules = try c.decodeIfPresent([TransferSkipRule].self, forKey: .customSkipRules) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        webURL = Self.normalizedWebURL(try c.decodeIfPresent(String.self, forKey: .webURL))
        webRootPath = Self.normalizedWebRootPath(try c.decodeIfPresent(String.self, forKey: .webRootPath))
        conflictPolicyOverride = try c.decodeIfPresent(ConflictPolicyOption.self, forKey: .conflictPolicyOverride)
        checksumVerificationOverride =
            try c.decodeIfPresent(ServerChecksumVerificationOverride.self, forKey: .checksumVerificationOverride) ?? .inherit
        transferMetadataOverrideMode =
            try c.decodeIfPresent(ServerTransferMetadataOverrideMode.self, forKey: .transferMetadataOverrideMode) ?? .inherit
        preserveTimestampsOverride = try c.decodeIfPresent(Bool.self, forKey: .preserveTimestampsOverride)
        preservePermissionsOverride = try c.decodeIfPresent(Bool.self, forKey: .preservePermissionsOverride)
        uploadFileModeOverride = TransferMetadataPolicy.normalizeOctalMode(
            try c.decodeIfPresent(String.self, forKey: .uploadFileModeOverride)
        )
        uploadFolderModeOverride = TransferMetadataPolicy.normalizeOctalMode(
            try c.decodeIfPresent(String.self, forKey: .uploadFolderModeOverride)
        )
        let decodedRegion = try c.decodeIfPresent(String.self, forKey: .s3Region)?.trimmingCharacters(in: .whitespacesAndNewlines)
        s3Region = (decodedRegion?.isEmpty == false) ? decodedRegion : nil
        let decodedBucket = try c.decodeIfPresent(String.self, forKey: .s3Bucket)?.trimmingCharacters(in: .whitespacesAndNewlines)
        s3Bucket = (decodedBucket?.isEmpty == false) ? decodedBucket : nil
        s3UsePathStyle = try c.decodeIfPresent(Bool.self, forKey: .s3UsePathStyle) ?? false
        let decodedTokenKey = try c.decodeIfPresent(String.self, forKey: .s3SessionTokenKeychainKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        s3SessionTokenKeychainKey = (decodedTokenKey?.isEmpty == false) ? decodedTokenKey : nil
        if let decodedFTPTLSMode = try c.decodeIfPresent(FTPTLSMode.self, forKey: .ftpTLSMode) {
            ftpTLSMode = decodedFTPTLSMode
            if kind == .ftp {
                useTLS = decodedFTPTLSMode.usesTLS
            }
        } else {
            ftpTLSMode = Self.legacyFTPTLSMode(useTLS: useTLS, port: port)
        }
        ftpDataMode = try c.decodeIfPresent(FTPDataMode.self, forKey: .ftpDataMode) ?? .passive
        ftpTransferType = try c.decodeIfPresent(FTPTransferType.self, forKey: .ftpTransferType) ?? .binary
        if let decodedASCIIExtensions = try c.decodeIfPresent([String].self, forKey: .ftpASCIIExtensions) {
            ftpASCIIExtensions = Self.normalizeFTPASCIIExtensions(decodedASCIIExtensions)
        } else {
            ftpASCIIExtensions = Self.defaultFTPASCIIExtensions
        }
        ftpCharacterEncoding = try c.decodeIfPresent(FTPCharacterEncoding.self, forKey: .ftpCharacterEncoding) ?? .utf8
        maxConcurrentTransfers = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentTransfers).map { max(1, min(16, $0)) }
        connectTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .connectTimeoutSeconds).map { max(1, min(300, $0)) }
        keepAliveIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .keepAliveIntervalSeconds).map { max(0, min(600, $0)) }
        controlPersistSeconds = try c.decodeIfPresent(Int.self, forKey: .controlPersistSeconds).map { max(10, min(3600, $0)) }
        let decodedProxy = try c.decodeIfPresent(ServerProxyConfig.self, forKey: .customProxy)
        customProxy = (decodedProxy != nil && decodedProxy?.mode != ServerProxyMode.none) ? decodedProxy : nil
    }

    public var displayURL: String {
        switch kind {
        case .webdav:
            let scheme = useTLS ? "https" : "http"
            return "\(scheme)://\(host):\(port)\(basePath)"
        case .sftp:
            return "sftp://\(username.isEmpty ? "" : "\(username)@")\(host):\(port)\(basePath)"
        case .ssh:
            return "ssh://\(username.isEmpty ? "" : "\(username)@")\(host):\(port)\(basePath == "/" ? "" : basePath)"
        case .smb:
            return "smb://\(host)\(basePath)"
        case .ftp:
            let scheme = ftpTLSMode.usesTLS ? "ftps" : "ftp"
            return "\(scheme)://\(host):\(port)\(basePath)"
        case .s3:
            if let bucket = s3Bucket, !bucket.isEmpty {
                let prefix = basePath == "/" ? "" : basePath
                return "s3://\(bucket)\(prefix)"
            }
            let scheme = useTLS ? "https" : "http"
            let isDefaultPort = (useTLS && port == 443) || (!useTLS && port == 80)
            let portPart = isDefaultPort ? "" : ":\(port)"
            return "\(scheme)://\(host)\(portPart)\(basePath)"
        }
    }
}

public enum RemoteLocationURL {
    public static let scheme = "gotoo-remote"

    public static func make(serverID: UUID, remotePath: String) -> URL {
        let normalizedPath: String
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            normalizedPath = "/"
        } else if trimmed == "~" || trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") {
            normalizedPath = trimmed
        } else {
            normalizedPath = "/\(trimmed)"
        }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverID.uuidString
        comps.path = "/"
        comps.queryItems = [URLQueryItem(name: "path", value: normalizedPath)]
        return comps.url
            ?? URL(string: "\(scheme)://\(serverID.uuidString)/?path=%2F")
            ?? URL(fileURLWithPath: "/")
    }

    public static func parse(_ url: URL) -> (serverID: UUID, remotePath: String)? {
        guard url.scheme?.lowercased() == scheme,
            let host = url.host,
            let serverID = UUID(uuidString: host)
        else {
            return nil
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let pathValue = comps?.queryItems?.first(where: { $0.name == "path" })?.value ?? "/"
        let clean = pathValue.isEmpty ? "/" : pathValue
        return (serverID, clean)
    }
}

// MARK: - 侧栏节点（引用类型，保证 NSOutlineView 身份稳定）

public enum SidebarItemKind: String, Codable, Sendable {
    case section
    case location
    case bookmark
    case bookmarkCollection
    case smartFolder
    case volume
    case cloud
    case cloudAccount
    case workspace
    case projectHub
    case synclet
    case tag
    case server
    case serverGroup
    case sshConfigHost
    case tailscaleNode
    case tailscaleStatus
    case recent
    case trash
    case aiInbox
    case aiDedupe
    case aiTimeline
    case smartClean
}

/// 远程服务器或云端账号的连接健康状态，用于侧栏状态徽标与低打扰异常提示。
public enum RemoteConnectionHealth: Sendable, Equatable {
    case idle
    case connected
    case needsAttention(String)
    case failed(String)
}

public final class SidebarNode: Identifiable {
    public let id: String
    public let kind: SidebarItemKind
    public var title: String
    public var iconName: String
    public var path: String?
    public var tagColor: NSColor?
    public var subtitle: String?
    public var workspaceID: UUID?
    public var projectHubID: UUID?
    public var syncPresetID: UUID?
    public var syncPreset: SyncPreset?
    public var bookmarkID: UUID?
    public var bookmark: SavedBookmark?
    public var bookmarkCollectionID: UUID?
    public var smartFolderID: UUID?
    public var smartFolder: SmartFolder?
    public var serverID: UUID?
    public var serverGroupPath: [String]?
    public var children: [SidebarNode]
    public var cloudAccountID: UUID?
    public var volumeInfo: VolumeInfo?
    public var locationKey: String?
    public var locationColorHex: String?
    public var usageFraction: Double?
    public var isEjectable: Bool
    public var isUnavailable: Bool
    public var sshConfigAlias: String?
    public var tailscaleNodeID: String?
    public var isOnline: Bool?
    public var supportsTailscaleSSH: Bool
    public var isLocalMachine: Bool
    public var isHiddenItem: Bool
    public var statusBadgeText: String?
    public var statusIndicatorTone: GotooIndicatorTone?
    public var statusSymbolName: String?
    public var statusTooltip: String?

    public init(
        id: String,
        kind: SidebarItemKind,
        title: String,
        iconName: String = "",
        path: String? = nil,
        tagColor: NSColor? = nil,
        subtitle: String? = nil,
        workspaceID: UUID? = nil,
        projectHubID: UUID? = nil,
        syncPresetID: UUID? = nil,
        syncPreset: SyncPreset? = nil,
        bookmarkID: UUID? = nil,
        bookmark: SavedBookmark? = nil,
        bookmarkCollectionID: UUID? = nil,
        smartFolderID: UUID? = nil,
        smartFolder: SmartFolder? = nil,
        serverID: UUID? = nil,
        serverGroupPath: [String]? = nil,
        children: [SidebarNode] = [],
        cloudAccountID: UUID? = nil,
        volumeInfo: VolumeInfo? = nil,
        locationKey: String? = nil,
        locationColorHex: String? = nil,
        usageFraction: Double? = nil,
        isEjectable: Bool = false,
        isUnavailable: Bool = false,
        sshConfigAlias: String? = nil,
        tailscaleNodeID: String? = nil,
        isOnline: Bool? = nil,
        supportsTailscaleSSH: Bool = false,
        isLocalMachine: Bool = false,
        isHiddenItem: Bool = false,
        statusBadgeText: String? = nil,
        statusIndicatorTone: GotooIndicatorTone? = nil,
        statusSymbolName: String? = nil,
        statusTooltip: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.iconName = iconName
        self.path = path
        self.tagColor = tagColor
        self.subtitle = subtitle
        self.workspaceID = workspaceID
        self.projectHubID = projectHubID
        self.syncPresetID = syncPresetID
        self.syncPreset = syncPreset
        self.bookmarkID = bookmarkID
        self.bookmark = bookmark
        self.bookmarkCollectionID = bookmarkCollectionID
        self.smartFolderID = smartFolderID
        self.smartFolder = smartFolder
        self.serverID = serverID
        self.serverGroupPath = serverGroupPath
        self.children = children
        self.cloudAccountID = cloudAccountID
        self.volumeInfo = volumeInfo
        self.locationKey = locationKey
        self.locationColorHex = locationColorHex
        self.usageFraction = usageFraction
        self.isEjectable = isEjectable
        self.isUnavailable = isUnavailable
        self.sshConfigAlias = sshConfigAlias
        self.tailscaleNodeID = tailscaleNodeID
        self.isOnline = isOnline
        self.supportsTailscaleSSH = supportsTailscaleSSH
        self.isLocalMachine = isLocalMachine
        self.isHiddenItem = isHiddenItem
        self.statusBadgeText = statusBadgeText
        self.statusIndicatorTone = statusIndicatorTone
        self.statusSymbolName = statusSymbolName
        self.statusTooltip = statusTooltip
    }

    public var isSelectable: Bool { kind != .section && kind != .serverGroup }

    /// 远程服务器与 Tailscale 节点采用两行堆叠布局（名称在上、IP/地址在下），节省侧栏横向空间。
    public var usesStackedSubtitleLayout: Bool {
        switch kind {
        case .server, .sshConfigHost, .tailscaleNode, .tailscaleStatus:
            return !(subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        default:
            return false
        }
    }

    public var hideableItemKey: String? {
        switch kind {
        case .server:
            return serverID.map(Self.serverHideKey(id:))
        case .sshConfigHost:
            return sshConfigAlias.map(Self.sshConfigHideKey(alias:))
        case .tailscaleNode:
            return tailscaleNodeID.map(Self.tailscaleHideKey(nodeID:))
        case .cloudAccount:
            return cloudAccountID.map(Self.cloudAccountHideKey(id:))
        case .cloud:
            return path.map(Self.cloudPathHideKey(path:))
        case .volume:
            guard let vol = volumeInfo, !vol.isStartupDisk else { return nil }
            return Self.volumeHideKey(locationKey: vol.locationKey)
        case .location:
            if id.hasPrefix("finder-fav-"), let path {
                return Self.finderFavoriteHideKey(path: path)
            }
            return nil
        default:
            return nil
        }
    }

    public static func serverHideKey(id: UUID) -> String { "server:\(id.uuidString.lowercased())" }
    public static func sshConfigHideKey(alias: String) -> String { "sshcfg:\(alias.lowercased())" }
    public static func tailscaleHideKey(nodeID: String) -> String { "tailscale:\(nodeID.lowercased())" }
    public static func cloudAccountHideKey(id: UUID) -> String { "cloud-acc:\(id.uuidString.lowercased())" }
    public static func cloudPathHideKey(path: String) -> String { "cloud:\(path)" }
    public static func volumeHideKey(locationKey: String) -> String { "vol:\(locationKey)" }
    public static func finderFavoriteHideKey(path: String) -> String { "finder-fav:\(path)" }
}

// MARK: - 窗格与标签页状态

public enum PaneLoadSource: Equatable, Sendable {
    case localDirectory(DirectoryLoadError)
    case localFlatView
    case cloudDirectory(accountID: UUID, folderID: String)
    case cloudSearch(accountID: UUID, query: String)
    case webdav(serverID: UUID, path: String)
    case sftp(serverID: UUID, path: String)
    case ftp(serverID: UUID, path: String)
    case s3(serverID: UUID, path: String)
    case remoteSearch(serverID: UUID, path: String, query: String)
    case archiveDirectory(archiveURL: URL, internalPath: String)
    case archiveSearch(archiveURL: URL, internalPath: String, query: String)
}

public enum FlatViewScope: Equatable, Hashable, Sendable {
    case currentFolder
    case selectedFolders([URL])

    public var isSelectedFolders: Bool {
        if case .selectedFolders = self { return true }
        return false
    }

    public func rootURLs(paneRoot: URL) -> [URL] {
        switch self {
        case .currentFolder:
            return [paneRoot]
        case .selectedFolders(let urls):
            return urls
        }
    }
}

public enum FlatViewTruncationReason: Equatable, Hashable, Sendable {
    case maxItems(limit: Int)
    case maxDepth(limit: Int)
    case both(maxItems: Int, maxDepth: Int)

    public var localizedMessage: String {
        switch self {
        case .maxItems(let limit):
            return String(
                format: GotooL10n.text(
                    "flatView.truncated.maxItems",
                    defaultValue: "Showing the first %lld items (flat view item limit reached)."
                ),
                Int64(limit)
            )
        case .maxDepth(let limit):
            return String(
                format: GotooL10n.text(
                    "flatView.truncated.maxDepth",
                    defaultValue: "Subfolders deeper than %lld levels were skipped."
                ),
                Int64(limit)
            )
        case .both(let maxItems, let maxDepth):
            return String(
                format: GotooL10n.text(
                    "flatView.truncated.both",
                    defaultValue: "Showing up to %lld items within %lld folder levels (flat view limits reached)."
                ),
                Int64(maxItems),
                Int64(maxDepth)
            )
        }
    }
}

public struct FlatViewOptions: Equatable, Hashable, Sendable {
    public static let defaultMaxDepth: Int = 32
    public static let defaultMaxItemCount: Int = 20_000
    public static let minMaxDepth: Int = 1
    public static let maxAllowedDepth: Int = 128
    public static let minMaxItemCount: Int = 100
    public static let maxAllowedItemCount: Int = 200_000

    public var maxDepth: Int
    public var maxItemCount: Int

    public init(
        maxDepth: Int = Self.defaultMaxDepth,
        maxItemCount: Int = Self.defaultMaxItemCount
    ) {
        self.maxDepth = max(0, maxDepth)
        self.maxItemCount = max(0, maxItemCount)
    }

    public static func clamped(maxDepth: Int, maxItemCount: Int) -> FlatViewOptions {
        FlatViewOptions(
            maxDepth: min(maxAllowedDepth, max(minMaxDepth, maxDepth)),
            maxItemCount: min(maxAllowedItemCount, max(minMaxItemCount, maxItemCount))
        )
    }
}

public struct FlatViewState: Equatable, Hashable, Sendable {
    public var scope: FlatViewScope
    public var maxDepth: Int
    public var maxItemCount: Int
    public var truncationReason: FlatViewTruncationReason?

    public init(
        scope: FlatViewScope = .currentFolder,
        maxDepth: Int = FlatViewOptions.defaultMaxDepth,
        maxItemCount: Int = FlatViewOptions.defaultMaxItemCount,
        truncationReason: FlatViewTruncationReason? = nil
    ) {
        self.scope = scope
        self.maxDepth = max(0, maxDepth)
        self.maxItemCount = max(0, maxItemCount)
        self.truncationReason = truncationReason
    }

    public var options: FlatViewOptions {
        FlatViewOptions(maxDepth: maxDepth, maxItemCount: maxItemCount)
    }
}

public enum PaneLoadAction: Equatable, Sendable {
    case retry
    case clearSearch
    case reconnectCloud(accountID: UUID)
    case editServer(serverID: UUID)
    case recoverSSHHostKey(SSHHostKeyMismatchInfo)
    case viewProtocolTranscript
    case goBack
    case openSystemSettings
    case goUp

    public var defaultTitle: String {
        switch self {
        case .retry:
            return "重试"
        case .clearSearch:
            return "清除搜索"
        case .reconnectCloud:
            return "重新连接云盘"
        case .editServer:
            return "编辑服务器连接"
        case .recoverSSHHostKey(let info):
            return info.isUnknownHostKey
                ? GotooL10n.text("paneLoad.action.verifyHostKey", defaultValue: "Verify Host Key…")
                : GotooL10n.text("paneLoad.action.recoverHostKey", defaultValue: "Inspect Host Key…")
        case .viewProtocolTranscript:
            return GotooL10n.text("paneLoad.action.viewTranscript", defaultValue: "View Transcript")
        case .goBack:
            return "返回上一页"
        case .openSystemSettings:
            return "打开系统设置"
        case .goUp:
            return "返回上一级"
        }
    }

    public var symbolName: String {
        switch self {
        case .retry:
            return "arrow.clockwise"
        case .clearSearch:
            return "xmark.circle"
        case .reconnectCloud:
            return "icloud.and.arrow.up"
        case .editServer:
            return "server.rack"
        case .recoverSSHHostKey:
            return "key.horizontal.fill"
        case .viewProtocolTranscript:
            return "doc.text.magnifyingglass"
        case .goBack:
            return "chevron.left"
        case .openSystemSettings:
            return "gearshape.fill"
        case .goUp:
            return "arrow.up"
        }
    }

    public var defaultTooltip: String {
        switch self {
        case .retry:
            return "重新读取此文件夹 (⌘R)"
        case .openSystemSettings:
            return "打开 macOS 隐私与安全性中的完全磁盘访问权限"
        case .goUp:
            return "返回上一级文件夹 (⌘↑)"
        case .clearSearch, .reconnectCloud, .editServer, .recoverSSHHostKey, .viewProtocolTranscript, .goBack:
            return defaultTitle
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .retry:
            return "重试读取此文件夹"
        case .openSystemSettings:
            return "打开系统设置中的隐私与安全性"
        case .goUp:
            return "返回上一级文件夹"
        case .clearSearch, .reconnectCloud, .editServer, .recoverSSHHostKey, .viewProtocolTranscript, .goBack:
            return defaultTitle
        }
    }
}

public enum PaneLoadState: Equatable, Sendable {
    case idle
    case loading(source: PaneLoadSource, message: String)
    case failed(source: PaneLoadSource, title: String, message: String, actions: [PaneLoadAction])

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var errorMessage: String? {
        if case .failed(_, _, let message, _) = self { return message }
        return nil
    }

    /// 复制、快照或同步窗格状态时避免把进行中的异步加载态带入新窗格造成永久加载。
    public var sanitizedForCopy: PaneLoadState {
        isLoading ? .idle : self
    }
}

public struct PaneTabItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var currentURL: URL
    public var backStack: [URL]
    public var forwardStack: [URL]
    public var customTitle: String?
    public var tintColor: TabTintColor?
    public var activeServerID: UUID?
    public var remotePath: String?
    public var activeCloudAccountID: UUID?
    public var cloudFolderID: String?
    public var cloudBreadcrumbs: [CloudBreadcrumb]
    public var activeArchiveURL: URL?
    public var archiveInternalPath: String
    public var flatViewState: FlatViewState?
    public var isPinned: Bool
    public var isLocked: Bool

    public var isProtected: Bool {
        isPinned || isLocked
    }

    public init(
        id: UUID = UUID(),
        currentURL: URL,
        backStack: [URL] = [],
        forwardStack: [URL] = [],
        customTitle: String? = nil,
        tintColor: TabTintColor? = nil,
        activeServerID: UUID? = nil,
        remotePath: String? = nil,
        activeCloudAccountID: UUID? = nil,
        cloudFolderID: String? = nil,
        cloudBreadcrumbs: [CloudBreadcrumb] = [],
        activeArchiveURL: URL? = nil,
        archiveInternalPath: String = "",
        flatViewState: FlatViewState? = nil,
        isPinned: Bool = false,
        isLocked: Bool = false
    ) {
        self.id = id
        self.currentURL = currentURL
        self.backStack = backStack
        self.forwardStack = forwardStack
        self.customTitle = customTitle
        self.tintColor = tintColor
        self.activeServerID = activeServerID
        self.remotePath = remotePath
        self.activeCloudAccountID = activeCloudAccountID
        self.cloudFolderID = cloudFolderID
        self.cloudBreadcrumbs = cloudBreadcrumbs
        self.activeArchiveURL = activeArchiveURL
        self.archiveInternalPath = archiveInternalPath
        self.flatViewState = flatViewState
        self.isPinned = isPinned
        self.isLocked = isLocked
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if ProjectHubLocationURL.isHubURL(currentURL) {
            return GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        }
        if HomeLocationURL.isHomeURL(currentURL) {
            return HomeLocationURL.localizedTitle
        }
        if AboutMacLocationURL.isAboutMacURL(currentURL) {
            return AboutMacLocationURL.localizedTitle
        }
        if BookmarksLocationURL.isBookmarksURL(currentURL) {
            return BookmarksLocationURL.localizedTitle
        }
        if activeCloudAccountID != nil {
            return cloudBreadcrumbs.last?.name ?? currentURL.lastPathComponent
        }
        if let archiveURL = activeArchiveURL ?? ArchiveLocationURL.parse(currentURL)?.archiveURL {
            let internalPath =
                archiveInternalPath.isEmpty
                ? (ArchiveLocationURL.parse(currentURL)?.internalPath ?? "")
                : archiveInternalPath
            if !internalPath.isEmpty {
                return (internalPath as NSString).lastPathComponent
            }
            return archiveURL.lastPathComponent
        }
        if let remotePath, activeServerID != nil {
            let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "/" { return "/" }
            return (trimmed as NSString).lastPathComponent
        }
        let name = currentURL.lastPathComponent
        return name.isEmpty ? currentURL.path : name
    }
}

public struct SearchContentSnippet: Equatable, Hashable, Sendable {
    public let text: String
    public let matchLocation: Int
    public let matchLength: Int
    public let matchedTerm: String

    public var matchRange: NSRange {
        NSRange(location: matchLocation, length: matchLength)
    }

    public init(text: String, matchRange: NSRange, matchedTerm: String) {
        self.text = text
        self.matchLocation = max(0, matchRange.location)
        self.matchLength = max(0, matchRange.length)
        self.matchedTerm = matchedTerm
    }
}

public enum PaneEmptyAction: Equatable, Hashable, Sendable {
    case newFolder
    case newFile
    case paste
    case showHiddenFiles
    case clearFilter
    case searchThisMac
    case enableContentSearch

    public var title: String {
        switch self {
        case .newFolder:
            return GotooL10n.text("emptyState.action.newFolder", defaultValue: "New Folder")
        case .newFile:
            return GotooL10n.text("emptyState.action.newFile", defaultValue: "New File")
        case .paste:
            return GotooL10n.text("emptyState.action.paste", defaultValue: "Paste")
        case .showHiddenFiles:
            return GotooL10n.text("emptyState.action.showHiddenFiles", defaultValue: "Show Hidden Files")
        case .clearFilter:
            return GotooL10n.text("emptyState.action.clearFilter", defaultValue: "Clear Filter")
        case .searchThisMac:
            return GotooL10n.text("emptyState.action.searchThisMac", defaultValue: "Search This Mac")
        case .enableContentSearch:
            return GotooL10n.text("emptyState.action.enableContentSearch", defaultValue: "Enable Content Search")
        }
    }

    public var symbolName: String {
        switch self {
        case .newFolder:
            return "folder.badge.plus"
        case .newFile:
            return "doc.badge.plus"
        case .paste:
            return "doc.on.clipboard"
        case .showHiddenFiles:
            return "eye"
        case .clearFilter:
            return "xmark.circle"
        case .searchThisMac:
            return "magnifyingglass"
        case .enableContentSearch:
            return "doc.text.magnifyingglass"
        }
    }

    public var accessibilityDescription: String {
        switch self {
        case .newFolder:
            return GotooL10n.text("emptyState.a11y.newFolder", defaultValue: "Create a new folder in this directory")
        case .newFile:
            return GotooL10n.text("emptyState.a11y.newFile", defaultValue: "Create a new empty file in this directory")
        case .paste:
            return GotooL10n.text("emptyState.a11y.paste", defaultValue: "Paste files from the clipboard into this directory")
        case .showHiddenFiles:
            return GotooL10n.text("emptyState.a11y.showHiddenFiles", defaultValue: "Show hidden files in this directory")
        case .clearFilter:
            return GotooL10n.text("emptyState.a11y.clearFilter", defaultValue: "Clear the active quick filter")
        case .searchThisMac:
            return GotooL10n.text("emptyState.a11y.searchThisMac", defaultValue: "Expand the current search to This Mac")
        case .enableContentSearch:
            return GotooL10n.text("emptyState.a11y.enableContentSearch", defaultValue: "Search inside file contents for the current query")
        }
    }

    public var tooltipText: String {
        switch self {
        case .newFolder:
            return "\(title) ⇧⌘N"
        case .newFile:
            return title
        case .paste:
            return "\(title) ⌘V"
        case .showHiddenFiles:
            return "\(title) ⇧⌘."
        case .clearFilter:
            return "\(title) Esc"
        case .searchThisMac:
            return title
        case .enableContentSearch:
            return title
        }
    }

    public var isPrimary: Bool {
        switch self {
        case .showHiddenFiles, .clearFilter, .searchThisMac:
            return true
        case .newFolder, .newFile, .paste, .enableContentSearch:
            return false
        }
    }
}

public enum PaneEmptyState: Equatable, Hashable, Sendable {
    case emptyFolder(canPaste: Bool)
    case hiddenOnly(hiddenCount: Int)
    case emptyTrash
    case quickFilterNoMatch(query: String)
    case searchNoMatch(query: String, canSearchThisMac: Bool, canEnableContentSearch: Bool)
    case readOnlyEmpty

    public var symbolName: String {
        switch self {
        case .emptyFolder:
            return "folder"
        case .hiddenOnly:
            return "eye.slash"
        case .emptyTrash:
            return "trash"
        case .quickFilterNoMatch:
            return "line.3.horizontal.decrease.circle"
        case .searchNoMatch:
            return "magnifyingglass"
        case .readOnlyEmpty:
            return "lock.doc"
        }
    }

    public var title: String {
        switch self {
        case .emptyFolder:
            return GotooL10n.text("emptyState.emptyFolder.title", defaultValue: "This Folder Is Empty")
        case .hiddenOnly(let hiddenCount):
            if hiddenCount == 1 {
                return GotooL10n.text("emptyState.hiddenOnly.title.one", defaultValue: "1 Hidden Item")
            }
            return String(
                format: GotooL10n.text("emptyState.hiddenOnly.title.other", defaultValue: "%lld Hidden Items"),
                Int64(hiddenCount)
            )
        case .emptyTrash:
            return GotooL10n.text("emptyState.emptyTrash.title", defaultValue: "Trash Is Empty")
        case .quickFilterNoMatch(let query):
            return String(
                format: GotooL10n.text("emptyState.quickFilterNoMatch.title", defaultValue: "No Items Matching \"%@\""),
                query
            )
        case .searchNoMatch(let query, _, _):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return GotooL10n.text("emptyState.searchNoMatch.title.generic", defaultValue: "No Search Results")
            }
            return String(
                format: GotooL10n.text("emptyState.searchNoMatch.title", defaultValue: "No Results for \"%@\""),
                trimmed
            )
        case .readOnlyEmpty:
            return GotooL10n.text("emptyState.readOnlyEmpty.title", defaultValue: "Read-Only Folder Is Empty")
        }
    }

    public var subtitle: String {
        switch self {
        case .emptyFolder:
            return GotooL10n.text(
                "emptyState.emptyFolder.subtitle",
                defaultValue: "Create a folder or file, or drag items here to get started."
            )
        case .hiddenOnly(let hiddenCount):
            if hiddenCount == 1 {
                return GotooL10n.text(
                    "emptyState.hiddenOnly.subtitle.one",
                    defaultValue: "There is 1 hidden item in this folder while hidden files are turned off."
                )
            }
            return String(
                format: GotooL10n.text(
                    "emptyState.hiddenOnly.subtitle.other",
                    defaultValue: "There are %lld hidden items in this folder while hidden files are turned off."
                ),
                Int64(hiddenCount)
            )
        case .emptyTrash:
            return GotooL10n.text(
                "emptyState.emptyTrash.subtitle",
                defaultValue: "Items you move to Trash will appear here."
            )
        case .quickFilterNoMatch:
            return GotooL10n.text(
                "emptyState.quickFilterNoMatch.subtitle",
                defaultValue: "Clear the quick filter or try a different keyword."
            )
        case .searchNoMatch(_, let canSearchThisMac, let canEnableContentSearch):
            if canSearchThisMac && canEnableContentSearch {
                return GotooL10n.text(
                    "emptyState.searchNoMatch.subtitle.both",
                    defaultValue: "Try searching This Mac or enabling content search to match inside files."
                )
            }
            if canSearchThisMac {
                return GotooL10n.text(
                    "emptyState.searchNoMatch.subtitle.thisMac",
                    defaultValue: "No matches in this folder. Try expanding the search to This Mac."
                )
            }
            if canEnableContentSearch {
                return GotooL10n.text(
                    "emptyState.searchNoMatch.subtitle.content",
                    defaultValue: "No filename matches found. Try enabling content search."
                )
            }
            return GotooL10n.text(
                "emptyState.searchNoMatch.subtitle.generic",
                defaultValue: "Try broadening your query or adjusting search filters."
            )
        case .readOnlyEmpty:
            return GotooL10n.text(
                "emptyState.readOnlyEmpty.subtitle",
                defaultValue: "This location does not contain any items and cannot be modified."
            )
        }
    }

    public var actions: [PaneEmptyAction] {
        switch self {
        case .emptyFolder(let canPaste):
            return canPaste ? [.newFolder, .newFile, .paste] : [.newFolder, .newFile]
        case .hiddenOnly:
            return [.showHiddenFiles]
        case .emptyTrash:
            return []
        case .quickFilterNoMatch:
            return [.clearFilter]
        case .searchNoMatch(_, let canSearchThisMac, let canEnableContentSearch):
            var result: [PaneEmptyAction] = []
            if canSearchThisMac {
                result.append(.searchThisMac)
            }
            if canEnableContentSearch {
                result.append(.enableContentSearch)
            }
            return result
        case .readOnlyEmpty:
            return []
        }
    }

    public var accessibilityLabel: String {
        "\(title). \(subtitle)"
    }

    public static func resolve(
        quickFilterQuery: String = "",
        isSearching: Bool = false,
        searchQuery: String = "",
        searchScope: SearchScope = .currentFolder,
        searchMatchContent: Bool = false,
        allowsMatchContent: Bool = true,
        allowsSpotlightScope: Bool = true,
        isTrashDirectory: Bool = false,
        hiddenItemCount: Int = 0,
        showHiddenFiles: Bool = false,
        isReadOnly: Bool = false,
        canPaste: Bool = false
    ) -> PaneEmptyState {
        let trimmedFilter = quickFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFilter.isEmpty {
            return .quickFilterNoMatch(query: trimmedFilter)
        }
        if isSearching {
            let canSearchThisMac = allowsSpotlightScope && searchScope != .spotlight
            let canEnableContentSearch = allowsMatchContent && !searchMatchContent
            return .searchNoMatch(
                query: searchQuery,
                canSearchThisMac: canSearchThisMac,
                canEnableContentSearch: canEnableContentSearch
            )
        }
        if isTrashDirectory {
            return .emptyTrash
        }
        if !showHiddenFiles && hiddenItemCount > 0 {
            return .hiddenOnly(hiddenCount: hiddenItemCount)
        }
        if isReadOnly {
            return .readOnlyEmpty
        }
        return .emptyFolder(canPaste: canPaste)
    }
}

public struct PaneState: Identifiable, Sendable {
    public let id: UUID
    public var paneTabs: [PaneTabItem]
    public var activePaneTabID: UUID
    public var viewMode: ViewMode
    public var sortKey: SortKey = .dateAdded
    public var sortAscending: Bool = false
    public var groupBy: GroupByKey = .dateAdded
    public var searchQuery: String = ""
    public var searchScope: SearchScope = .currentFolder
    public var searchMatchContent: Bool = false
    public var isSearching: Bool = false
    public var isSearchFilterBarVisible: Bool = false
    public var activeSmartFolderID: UUID? = nil
    public var activeSmartFolderName: String? = nil
    public var activeSearchRuleGroup: SearchRuleGroup? = nil
    public var activeRawSpotlightPredicate: String? = nil
    public var activeRawSpotlightScopes: [String]? = nil
    public var entries: [FileEntry] = []
    public var hiddenItemCount: Int = 0
    public var searchSnippets: [URL: SearchContentSnippet] = [:]
    public var selection: Set<URL> = []
    public var resolvedSelectedEntries: [FileEntry] = []
    public var archiveAllEntries: [ArchiveEntry] = []
    public var loadState: PaneLoadState = .idle

    private var activePaneTabIndex: Int {
        paneTabs.firstIndex(where: { $0.id == activePaneTabID }) ?? 0
    }

    public var activePaneTab: PaneTabItem {
        get {
            paneTabs[safe: activePaneTabIndex] ?? PaneTabItem(id: activePaneTabID, currentURL: FileManager.default.homeDirectoryForCurrentUser)
        }
        set {
            if let idx = paneTabs.firstIndex(where: { $0.id == activePaneTabID }) {
                paneTabs[idx] = newValue
            } else if !paneTabs.isEmpty {
                paneTabs[0] = newValue
                activePaneTabID = newValue.id
            } else {
                paneTabs = [newValue]
                activePaneTabID = newValue.id
            }
        }
    }

    private mutating func mutateActivePaneTab(_ body: (inout PaneTabItem) -> Void) {
        if let idx = paneTabs.firstIndex(where: { $0.id == activePaneTabID }) {
            body(&paneTabs[idx])
        } else if !paneTabs.isEmpty {
            activePaneTabID = paneTabs[0].id
            body(&paneTabs[0])
        } else {
            var tab = PaneTabItem(id: activePaneTabID, currentURL: FileManager.default.homeDirectoryForCurrentUser)
            body(&tab)
            paneTabs = [tab]
            activePaneTabID = tab.id
        }
    }

    public var currentURL: URL {
        get { activePaneTab.currentURL }
        set { mutateActivePaneTab { $0.currentURL = newValue } }
    }

    public var backStack: [URL] {
        get { activePaneTab.backStack }
        set { mutateActivePaneTab { $0.backStack = newValue } }
    }

    public var forwardStack: [URL] {
        get { activePaneTab.forwardStack }
        set { mutateActivePaneTab { $0.forwardStack = newValue } }
    }

    public var activeServerID: UUID? {
        get { activePaneTab.activeServerID }
        set { mutateActivePaneTab { $0.activeServerID = newValue } }
    }

    public var remotePath: String? {
        get { activePaneTab.remotePath }
        set { mutateActivePaneTab { $0.remotePath = newValue } }
    }

    public var activeCloudAccountID: UUID? {
        get { activePaneTab.activeCloudAccountID }
        set { mutateActivePaneTab { $0.activeCloudAccountID = newValue } }
    }

    public var cloudFolderID: String? {
        get { activePaneTab.cloudFolderID }
        set { mutateActivePaneTab { $0.cloudFolderID = newValue } }
    }

    public var cloudBreadcrumbs: [CloudBreadcrumb] {
        get { activePaneTab.cloudBreadcrumbs }
        set { mutateActivePaneTab { $0.cloudBreadcrumbs = newValue } }
    }

    public var activeArchiveURL: URL? {
        get { activePaneTab.activeArchiveURL }
        set { mutateActivePaneTab { $0.activeArchiveURL = newValue } }
    }

    public var archiveInternalPath: String {
        get { activePaneTab.archiveInternalPath }
        set { mutateActivePaneTab { $0.archiveInternalPath = newValue } }
    }

    public var flatViewState: FlatViewState? {
        get { activePaneTab.flatViewState }
        set { mutateActivePaneTab { $0.flatViewState = newValue } }
    }

    public var isLocalDirectoryPane: Bool {
        activeServerID == nil
            && activeCloudAccountID == nil
            && !isBrowsingArchive
            && !isShowingHome
            && !isShowingAboutMac
            && !ProjectHubLocationURL.isHubURL(currentURL)
            && currentURL.isFileURL
    }

    public var isFlatViewActive: Bool {
        flatViewState != nil && isLocalDirectoryPane && !isSearching && activeSmartFolderID == nil
    }

    public mutating func resetFlatViewState() {
        flatViewState = nil
        switch loadState {
        case .loading(let source, _):
            if case .localFlatView = source {
                loadState = .idle
            }
        case .failed(let source, _, _, _):
            if case .localFlatView = source {
                loadState = .idle
            }
        case .idle:
            break
        }
    }

    public static func makeLocalLoadErrorState(error: DirectoryLoadError, canGoUp: Bool) -> PaneLoadState {
        var actions: [PaneLoadAction] = []
        if error.showsPrivacySettingsAction {
            actions.append(.openSystemSettings)
        }
        actions.append(.retry)
        if canGoUp {
            actions.append(.goUp)
        }
        return .failed(
            source: .localDirectory(error),
            title: error.title,
            message: error.detailMessage,
            actions: actions
        )
    }

    public var isBrowsingArchive: Bool {
        activeArchiveURL != nil || ArchiveLocationURL.isArchiveURL(currentURL)
    }

    public var isShowingHome: Bool {
        HomeLocationURL.isHomeURL(currentURL)
    }

    public var isShowingAboutMac: Bool {
        AboutMacLocationURL.isAboutMacURL(currentURL)
    }

    public var isShowingBookmarks: Bool {
        BookmarksLocationURL.isBookmarksURL(currentURL)
    }

    public var isCustomVirtualScreen: Bool {
        isShowingHome || isShowingAboutMac || isShowingBookmarks || ProjectHubLocationURL.isHubURL(currentURL)
    }

    public var supportsFolderViewOptions: Bool {
        !isSearching && activeSmartFolderID == nil && !isCustomVirtualScreen
    }

    public var searchBackend: PaneSearchBackend {
        if activeCloudAccountID != nil {
            return .cloud
        }
        if activeServerID != nil {
            return .remote
        }
        if isBrowsingArchive {
            return .archive
        }
        return .local
    }

    public var localLoadError: DirectoryLoadError? {
        get {
            guard case .failed(let source, _, _, _) = loadState,
                case .localDirectory(let error) = source
            else { return nil }
            return error
        }
        set {
            if let error = newValue {
                let canGoUp = currentURL.isFileURL && currentURL.deletingLastPathComponent().path != currentURL.path
                loadState = Self.makeLocalLoadErrorState(error: error, canGoUp: canGoUp)
            } else if case .failed(let source, _, _, _) = loadState,
                case .localDirectory = source
            {
                loadState = .idle
            }
        }
    }

    public mutating func resetSearchState(preserveScope: Bool = true) {
        isSearching = false
        searchQuery = ""
        searchMatchContent = false
        searchSnippets = [:]
        isSearchFilterBarVisible = false
        activeSmartFolderID = nil
        activeSmartFolderName = nil
        activeSearchRuleGroup = nil
        activeRawSpotlightPredicate = nil
        activeRawSpotlightScopes = nil
        if !preserveScope {
            searchScope = .currentFolder
        }
    }

    public var cloudErrorMessage: String? {
        get {
            guard case .failed(let source, _, let message, _) = loadState else { return nil }
            switch source {
            case .localDirectory, .localFlatView, .archiveDirectory, .archiveSearch:
                return nil
            case .cloudDirectory, .cloudSearch:
                return message
            case .webdav, .sftp, .ftp, .s3, .remoteSearch:
                return activeCloudAccountID != nil ? message : nil
            }
        }
        set {
            if let message = newValue {
                let accountID = activeCloudAccountID ?? UUID()
                let folderID = cloudFolderID ?? "root"
                loadState = .failed(
                    source: .cloudDirectory(accountID: accountID, folderID: folderID),
                    title: "读取云端目录失败",
                    message: message,
                    actions: [.retry, .reconnectCloud(accountID: accountID)]
                )
            } else if case .failed(let source, _, _, _) = loadState {
                if case .cloudDirectory = source { loadState = .idle } else if case .cloudSearch = source { loadState = .idle }
            }
        }
    }

    public var remoteErrorMessage: String? {
        get {
            guard case .failed(let source, _, let message, _) = loadState else { return nil }
            switch source {
            case .webdav, .sftp, .ftp, .s3, .remoteSearch:
                return message
            case .localDirectory, .localFlatView, .cloudDirectory, .cloudSearch, .archiveDirectory, .archiveSearch:
                return nil
            }
        }
        set {
            if let message = newValue {
                let serverID = activeServerID ?? UUID()
                let path = remotePath ?? "/"
                loadState = .failed(
                    source: .webdav(serverID: serverID, path: path),
                    title: "远程连接失败",
                    message: message,
                    actions: [.retry, .editServer(serverID: serverID)]
                )
            } else if case .failed(let source, _, _, _) = loadState {
                if case .webdav = source {
                    loadState = .idle
                } else if case .sftp = source {
                    loadState = .idle
                } else if case .ftp = source {
                    loadState = .idle
                } else if case .s3 = source {
                    loadState = .idle
                } else if case .remoteSearch = source {
                    loadState = .idle
                }
            }
        }
    }

    public init(
        id: UUID = UUID(),
        currentURL: URL,
        viewMode: ViewMode = .list,
        sortKey: SortKey = .dateAdded,
        sortAscending: Bool = false,
        groupBy: GroupByKey = .dateAdded,
        activeServerID: UUID? = nil,
        remotePath: String? = nil,
        activeCloudAccountID: UUID? = nil,
        cloudFolderID: String? = nil,
        cloudBreadcrumbs: [CloudBreadcrumb] = [],
        cloudErrorMessage: String? = nil,
        localLoadError: DirectoryLoadError? = nil,
        remoteErrorMessage: String? = nil,
        activeArchiveURL: URL? = nil,
        archiveInternalPath: String = "",
        archiveAllEntries: [ArchiveEntry] = [],
        loadState: PaneLoadState = .idle,
        paneTabs: [PaneTabItem]? = nil,
        activePaneTabID: UUID? = nil
    ) {
        self.id = id
        if let paneTabs, !paneTabs.isEmpty {
            self.paneTabs = paneTabs
            if let activePaneTabID, paneTabs.contains(where: { $0.id == activePaneTabID }) {
                self.activePaneTabID = activePaneTabID
            } else {
                self.activePaneTabID = paneTabs[0].id
            }
        } else {
            let initialTab = PaneTabItem(
                currentURL: currentURL,
                activeServerID: activeServerID,
                remotePath: remotePath,
                activeCloudAccountID: activeCloudAccountID,
                cloudFolderID: cloudFolderID,
                cloudBreadcrumbs: cloudBreadcrumbs,
                activeArchiveURL: activeArchiveURL,
                archiveInternalPath: archiveInternalPath
            )
            self.paneTabs = [initialTab]
            self.activePaneTabID = initialTab.id
        }
        self.viewMode = viewMode
        self.sortKey = sortKey
        self.sortAscending = sortAscending
        self.groupBy = groupBy
        self.archiveAllEntries = archiveAllEntries
        if loadState != .idle {
            self.loadState = loadState
        } else if let localLoadError {
            let canGoUp = currentURL.isFileURL && currentURL.deletingLastPathComponent().path != currentURL.path
            self.loadState = Self.makeLocalLoadErrorState(error: localLoadError, canGoUp: canGoUp)
        } else if let cloudErrorMessage, !cloudErrorMessage.isEmpty {
            let accID = activeCloudAccountID ?? UUID()
            self.loadState = .failed(
                source: .cloudDirectory(accountID: accID, folderID: cloudFolderID ?? "root"),
                title: "读取云端目录失败",
                message: cloudErrorMessage,
                actions: [.retry, .reconnectCloud(accountID: accID)]
            )
        } else if let remoteErrorMessage, !remoteErrorMessage.isEmpty {
            let srvID = activeServerID ?? UUID()
            self.loadState = .failed(
                source: .webdav(serverID: srvID, path: remotePath ?? "/"),
                title: "远程连接失败",
                message: remoteErrorMessage,
                actions: [.retry, .editServer(serverID: srvID)]
            )
        } else {
            self.loadState = .idle
        }
    }

    public var selectedEntries: [FileEntry] {
        let rootMatched = entries.filter { selection.contains($0.url) }
        if !rootMatched.isEmpty { return rootMatched }
        if !resolvedSelectedEntries.isEmpty {
            return resolvedSelectedEntries.filter { selection.contains($0.url) }
        }
        return []
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
}

public struct SyncRelativeDelta: Equatable, Hashable, Sendable {
    public let upLevels: Int
    public let downSegments: [String]

    public init(upLevels: Int = 0, downSegments: [String] = []) {
        self.upLevels = max(0, upLevels)
        self.downSegments = downSegments
    }
}

public enum SyncBrowseAnchor: Equatable, Hashable, Sendable {
    case local(URL)
    case remote(serverID: UUID, basePath: String)
    case cloud(accountID: UUID, rootFolderID: String, breadcrumbs: [CloudBreadcrumb])

    public static func from(pane: PaneState) -> SyncBrowseAnchor? {
        if pane.isBrowsingArchive {
            return nil
        }
        if let cloudID = pane.activeCloudAccountID {
            let folderID = pane.cloudFolderID ?? pane.cloudBreadcrumbs.last?.id ?? "root"
            let crumbs: [CloudBreadcrumb]
            if pane.cloudBreadcrumbs.isEmpty {
                crumbs = [CloudBreadcrumb(id: folderID, name: folderID)]
            } else {
                crumbs = pane.cloudBreadcrumbs
            }
            return .cloud(accountID: cloudID, rootFolderID: folderID, breadcrumbs: crumbs)
        }
        if let serverID = pane.activeServerID {
            let normalized = normalizeRemotePath(pane.remotePath ?? "/")
            return .remote(serverID: serverID, basePath: normalized)
        }
        if pane.currentURL.isFileURL {
            return .local(pane.currentURL.standardizedFileURL)
        }
        return nil
    }

    public static func normalizeRemotePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return "/" }
        let parts = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        guard !parts.isEmpty else { return "/" }
        return "/" + parts.joined(separator: "/")
    }

    public static func remoteSegments(_ path: String) -> [String] {
        let normalized = normalizeRemotePath(path)
        guard normalized != "/" else { return [] }
        return normalized.split(separator: "/").map(String.init).filter { !$0.isEmpty }
    }

    private static func localSegments(_ url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    }

    /// Computes the relative path delta from `self` (the anchor) to `current` (the current location).
    /// Returns `nil` when `current` belongs to a different backend, server, or cloud account.
    public func relativeDelta(to current: SyncBrowseAnchor) -> SyncRelativeDelta? {
        switch (self, current) {
        case (.local(let anchorURL), .local(let currentURL)):
            let anchorParts = Self.localSegments(anchorURL)
            let currentParts = Self.localSegments(currentURL)
            var common = 0
            while common < anchorParts.count, common < currentParts.count, anchorParts[common] == currentParts[common] {
                common += 1
            }
            return SyncRelativeDelta(
                upLevels: anchorParts.count - common,
                downSegments: Array(currentParts.dropFirst(common))
            )

        case (.remote(let anchorSrv, let anchorPath), .remote(let currentSrv, let currentPath)):
            guard anchorSrv == currentSrv else { return nil }
            let anchorParts = Self.remoteSegments(anchorPath)
            let currentParts = Self.remoteSegments(currentPath)
            var common = 0
            while common < anchorParts.count, common < currentParts.count, anchorParts[common] == currentParts[common] {
                common += 1
            }
            return SyncRelativeDelta(
                upLevels: anchorParts.count - common,
                downSegments: Array(currentParts.dropFirst(common))
            )

        case (.cloud(let anchorAcc, _, let anchorCrumbs), .cloud(let currentAcc, _, let currentCrumbs)):
            guard anchorAcc == currentAcc else { return nil }
            var common = 0
            while common < anchorCrumbs.count, common < currentCrumbs.count, anchorCrumbs[common].id == currentCrumbs[common].id {
                common += 1
            }
            guard common > 0 else { return nil }
            let down = currentCrumbs.dropFirst(common).map(\.name)
            return SyncRelativeDelta(
                upLevels: anchorCrumbs.count - common,
                downSegments: down
            )

        default:
            return nil
        }
    }

    /// Applies `delta` to a `.local` anchor, returning the target local URL if within root bounds.
    public func applyingLocal(_ delta: SyncRelativeDelta) -> URL? {
        guard case .local(let anchorURL) = self else { return nil }
        var parts = Self.localSegments(anchorURL)
        guard delta.upLevels <= parts.count else { return nil }
        if delta.upLevels > 0 {
            parts.removeLast(delta.upLevels)
        }
        for seg in delta.downSegments {
            guard !seg.isEmpty, seg != ".", seg != "..", !seg.contains("/") else { return nil }
            parts.append(seg)
        }
        var result = URL(fileURLWithPath: "/", isDirectory: true)
        for seg in parts {
            result.appendPathComponent(seg, isDirectory: true)
        }
        return result.standardizedFileURL
    }

    /// Applies `delta` to a `.remote` anchor, returning `(serverID, targetRemotePath)` if within root bounds.
    public func applyingRemote(_ delta: SyncRelativeDelta) -> (serverID: UUID, path: String)? {
        guard case .remote(let serverID, let basePath) = self else { return nil }
        var parts = Self.remoteSegments(basePath)
        guard delta.upLevels <= parts.count else { return nil }
        if delta.upLevels > 0 {
            parts.removeLast(delta.upLevels)
        }
        for seg in delta.downSegments {
            guard !seg.isEmpty, seg != ".", seg != "..", !seg.contains("/") else { return nil }
            parts.append(seg)
        }
        let targetPath = parts.isEmpty ? "/" : "/" + parts.joined(separator: "/")
        return (serverID, targetPath)
    }

    /// Applies `delta` to a `.cloud` anchor, returning the starting folder ID, base breadcrumbs, and remaining child segments to resolve.
    public func applyingCloud(_ delta: SyncRelativeDelta) -> (
        accountID: UUID, startFolderID: String, baseBreadcrumbs: [CloudBreadcrumb], downSegments: [String]
    )? {
        guard case .cloud(let accountID, let rootFolderID, let breadcrumbs) = self else { return nil }
        for seg in delta.downSegments {
            guard !seg.isEmpty, seg != ".", seg != "..", !seg.contains("/") else { return nil }
        }
        if delta.upLevels == 0 {
            return (accountID, rootFolderID, breadcrumbs, delta.downSegments)
        }
        guard delta.upLevels < breadcrumbs.count else { return nil }
        let trimmed = Array(breadcrumbs.dropLast(delta.upLevels))
        guard let last = trimmed.last else { return nil }
        return (accountID, last.id, trimmed, delta.downSegments)
    }
}

public struct WindowTab: Identifiable, Sendable {
    public static let maxFreeLayoutPaneCount = 6

    public let id: UUID
    public var customTitle: String?
    public var tintColor: TabTintColor?
    public var isPinned: Bool = false
    public var layout: PaneLayout
    public var panes: [PaneState]
    public var activePaneID: UUID
    public var syncBrowsing: Bool = false
    public var syncBrowseAnchors: [UUID: SyncBrowseAnchor] = [:]
    public var customSplitTree: PaneSplitNode? = nil

    public init(
        id: UUID = UUID(),
        customTitle: String? = nil,
        tintColor: TabTintColor? = nil,
        isPinned: Bool = false,
        layout: PaneLayout = .single,
        panes: [PaneState],
        activePaneID: UUID? = nil,
        syncBrowsing: Bool = false,
        syncBrowseAnchors: [UUID: SyncBrowseAnchor] = [:],
        customSplitTree: PaneSplitNode? = nil
    ) {
        self.id = id
        self.customTitle = customTitle
        self.tintColor = tintColor
        self.isPinned = isPinned
        self.layout = layout
        self.panes = panes
        self.activePaneID = activePaneID ?? panes.first?.id ?? UUID()
        self.syncBrowsing = syncBrowsing
        self.syncBrowseAnchors = syncBrowseAnchors
        self.customSplitTree = customSplitTree
    }

    public var effectiveSplitTree: PaneSplitNode {
        let existingIDs = Set(panes.map(\.id))
        if let customSplitTree {
            let leafIDs = customSplitTree.leafPaneIDs
            if !leafIDs.isEmpty, leafIDs.allSatisfy({ existingIDs.contains($0) }) {
                return customSplitTree
            }
        }
        let presetIDs = Array(panes.prefix(layout.paneCount).map(\.id))
        return PaneSplitNode.fromPreset(layout, paneIDs: presetIDs)
            ?? .leaf(panes.first?.id ?? activePaneID)
    }

    public var visiblePanes: [PaneState] {
        if customSplitTree != nil {
            let paneByID = Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0) })
            let ordered = effectiveSplitTree.leafPaneIDs.compactMap { paneByID[$0] }
            if !ordered.isEmpty {
                return ordered
            }
        }
        return Array(panes.prefix(layout.paneCount))
    }

    public var visiblePaneCount: Int {
        visiblePanes.count
    }

    public var isMultiPane: Bool {
        visiblePaneCount > 1
    }

    public var activePane: PaneState? {
        panes.first(where: { $0.id == activePaneID }) ?? panes.first
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        guard let active = activePane else { return "新标签页" }
        if let smartName = active.activeSmartFolderName, !smartName.isEmpty {
            return smartName
        }
        if ProjectHubLocationURL.isHubURL(active.currentURL) {
            if let title = active.activePaneTab.customTitle, !title.isEmpty {
                return title
            }
            return GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        }
        if active.isSearching && !active.searchQuery.isEmpty {
            return "搜索: \(active.searchQuery)"
        }
        if HomeLocationURL.isHomeURL(active.currentURL) {
            return HomeLocationURL.localizedTitle
        }
        if AboutMacLocationURL.isAboutMacURL(active.currentURL) {
            return AboutMacLocationURL.localizedTitle
        }
        if BookmarksLocationURL.isBookmarksURL(active.currentURL) {
            if let title = active.activePaneTab.customTitle, !title.isEmpty {
                return title
            }
            return BookmarksLocationURL.localizedTitle
        }
        if active.activeCloudAccountID != nil {
            return active.cloudBreadcrumbs.last?.name ?? active.currentURL.lastPathComponent
        }
        if let archiveURL = active.activeArchiveURL ?? ArchiveLocationURL.parse(active.currentURL)?.archiveURL {
            let internalPath =
                active.archiveInternalPath.isEmpty
                ? (ArchiveLocationURL.parse(active.currentURL)?.internalPath ?? "")
                : active.archiveInternalPath
            if !internalPath.isEmpty {
                return (internalPath as NSString).lastPathComponent
            }
            return archiveURL.lastPathComponent
        }
        let name = active.currentURL.lastPathComponent
        return name.isEmpty ? active.currentURL.path : name
    }
}

public extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - 新建文件格式预设 / 模板 / 快捷启动 / 文件规则着色

/// 行内新建文件快速格式预设（Text / Markdown / Rich Text / HTML / JSON / CSV）。
public enum NewFileFormatPreset: String, CaseIterable, Hashable, Sendable {
    case txt
    case md
    case rtf
    case html
    case json
    case csv

    public var fileExtension: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .txt:
            return GotooL10n.text("newFile.format.txt", defaultValue: "Text")
        case .md:
            return GotooL10n.text("newFile.format.md", defaultValue: "Markdown")
        case .rtf:
            return GotooL10n.text("newFile.format.rtf", defaultValue: "Rich Text")
        case .html:
            return GotooL10n.text("newFile.format.html", defaultValue: "HTML")
        case .json:
            return GotooL10n.text("newFile.format.json", defaultValue: "JSON")
        case .csv:
            return GotooL10n.text("newFile.format.csv", defaultValue: "CSV")
        }
    }

    public var toolTip: String {
        "\(localizedTitle) (.\(fileExtension))"
    }

    /// 空白新建文件在提交为该格式时需要写入的最小头部字节（仅 `.rtf` 需要最小 RTF 头）。
    public var emptyFileStarterData: Data? {
        switch self {
        case .rtf:
            return Data("{\\rtf1\\ansi\\deff0\n}".utf8)
        case .txt, .md, .html, .json, .csv:
            return nil
        }
    }

    public static func matching(fileExtension: String) -> NewFileFormatPreset? {
        let normalized =
            fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !normalized.isEmpty else { return nil }
        return NewFileFormatPreset(rawValue: normalized)
    }

    public static func matching(fileName: String) -> NewFileFormatPreset? {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ext = (trimmed as NSString).pathExtension
        return matching(fileExtension: ext)
    }

    /// 仅替换末尾扩展名并保留已输入的主文件名；若输入为空则回退为 `untitled.<ext>`。
    public static func replacingExtension(in fileName: String, with preset: NewFileFormatPreset) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "untitled.\(preset.fileExtension)"
        }
        let ns = trimmed as NSString
        let ext = ns.pathExtension
        var stem: String
        if !ext.isEmpty {
            stem = ns.deletingPathExtension
        } else {
            stem = trimmed
            while stem.count > 1 && stem.hasSuffix(".") {
                stem.removeLast()
            }
        }
        if stem.isEmpty || stem == "." {
            stem = "untitled"
        }
        return "\(stem).\(preset.fileExtension)"
    }

    /// 返回新文件名的 UTF-16 主文件名选区范围（不含扩展名）。
    public static func stemSelectionRange(for fileName: String) -> NSRange {
        InlineRenameOverlayField.stemSelectionRange(for: fileName, isDirectory: false)
    }

    /// 应用格式预设并同时返回更新后的文件名与 UTF-16 主文件名选区范围。
    public static func applying(_ preset: NewFileFormatPreset, to fileName: String) -> (fileName: String, stemRange: NSRange) {
        let updated = replacingExtension(in: fileName, with: preset)
        return (updated, stemSelectionRange(for: updated))
    }
}

public struct NewFileTemplate: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var fileNamePattern: String
    public var defaultContent: String
    public var makeExecutable: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        fileNamePattern: String,
        defaultContent: String = "",
        makeExecutable: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.fileNamePattern = fileNamePattern
        self.defaultContent = defaultContent
        self.makeExecutable = makeExecutable
        self.isEnabled = isEnabled
    }

    public static var builtInDefaults: [NewFileTemplate] {
        [
            NewFileTemplate(name: "Markdown 笔记", fileNamePattern: "笔记_$date(yyyy-MM-dd).md", defaultContent: "# 笔记\n\n"),
            NewFileTemplate(name: "纯文本", fileNamePattern: "untitled.txt", defaultContent: ""),
            NewFileTemplate(name: "JSON 配置", fileNamePattern: "config.json", defaultContent: "{\n  \n}\n"),
            NewFileTemplate(
                name: "Shell 脚本 (.sh)", fileNamePattern: "script.sh", defaultContent: "#!/usr/bin/env zsh\nset -euo pipefail\n\n", makeExecutable: true),
            NewFileTemplate(name: "Swift 源码", fileNamePattern: "Untitled.swift", defaultContent: "import Foundation\n\n"),
            NewFileTemplate(name: "Python 脚本", fileNamePattern: "script.py", defaultContent: "#!/usr/bin/env python3\n\n"),
        ]
    }
}

public enum QuickLaunchKind: String, CaseIterable, LegacyRawValueDecodable {
    case application
    case shellCommand

    public static let legacyRawValues: [String: Self] = [
        "应用": .application,
        "命令行": .shellCommand,
    ]

    public var localizedTitle: String {
        switch self {
        case .application: return GotooL10n.text("enum.quickLaunchKind.application", defaultValue: "Application")
        case .shellCommand: return GotooL10n.text("enum.quickLaunchKind.shellCommand", defaultValue: "Shell Command")
        }
    }
}

public enum QuickLaunchExecutionMode: String, CaseIterable, Codable, Hashable, Sendable {
    case background
    case embeddedTerminal
    case captureOutput

    public var localizedTitle: String {
        switch self {
        case .background:
            return GotooL10n.text("enum.quickLaunchExecutionMode.background", defaultValue: "Background")
        case .embeddedTerminal:
            return GotooL10n.text("enum.quickLaunchExecutionMode.embeddedTerminal", defaultValue: "Embedded Terminal")
        case .captureOutput:
            return GotooL10n.text("enum.quickLaunchExecutionMode.captureOutput", defaultValue: "Capture Output")
        }
    }
}

public struct QuickLaunchItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: QuickLaunchKind
    public var target: String
    public var arguments: String
    public var symbolName: String
    public var isEnabled: Bool
    public var executionMode: QuickLaunchExecutionMode
    public var shortcut: KeyBinding?
    public var refreshPanesOnExit: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        kind: QuickLaunchKind,
        target: String,
        arguments: String = "",
        symbolName: String = "bolt.fill",
        isEnabled: Bool = true,
        executionMode: QuickLaunchExecutionMode = .background,
        shortcut: KeyBinding? = nil,
        refreshPanesOnExit: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.target = target
        self.arguments = arguments
        self.symbolName = symbolName
        self.isEnabled = isEnabled
        self.executionMode = executionMode
        self.shortcut = shortcut
        self.refreshPanesOnExit = refreshPanesOnExit
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case target
        case arguments
        case symbolName
        case isEnabled
        case executionMode
        case shortcut
        case refreshPanesOnExit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(QuickLaunchKind.self, forKey: .kind)
        target = try c.decode(String.self, forKey: .target)
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "bolt.fill"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        executionMode = try c.decodeIfPresent(QuickLaunchExecutionMode.self, forKey: .executionMode) ?? .background
        shortcut = try c.decodeIfPresent(KeyBinding.self, forKey: .shortcut)
        refreshPanesOnExit = try c.decodeIfPresent(Bool.self, forKey: .refreshPanesOnExit) ?? true
    }
}

public enum FileColorRuleTarget: String, CaseIterable, LegacyRawValueDecodable {
    case any
    case filesOnly
    case foldersOnly

    public static let legacyRawValues: [String: Self] = [
        "全部": .any,
        "仅文件": .filesOnly,
        "仅文件夹": .foldersOnly,
    ]

    public var localizedTitle: String {
        switch self {
        case .any: return GotooL10n.text("enum.fileColorRuleTarget.any", defaultValue: "All")
        case .filesOnly: return GotooL10n.text("enum.fileColorRuleTarget.filesOnly", defaultValue: "Files Only")
        case .foldersOnly: return GotooL10n.text("enum.fileColorRuleTarget.foldersOnly", defaultValue: "Folders Only")
        }
    }
}

public enum FileNameMatchMode: String, CaseIterable, LegacyRawValueDecodable {
    case contains
    case prefix
    case suffix
    case regex

    public static let legacyRawValues: [String: Self] = [
        "包含": .contains,
        "开头": .prefix,
        "结尾": .suffix,
        "正则": .regex,
    ]

    public var localizedTitle: String {
        switch self {
        case .contains: return GotooL10n.text("enum.fileNameMatchMode.contains", defaultValue: "Contains")
        case .prefix: return GotooL10n.text("enum.fileNameMatchMode.prefix", defaultValue: "Starts With")
        case .suffix: return GotooL10n.text("enum.fileNameMatchMode.suffix", defaultValue: "Ends With")
        case .regex: return GotooL10n.text("enum.fileNameMatchMode.regex", defaultValue: "Regex")
        }
    }
}

public struct FileColorRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var target: FileColorRuleTarget
    public var extensions: [String]
    public var namePattern: String
    public var nameMatchMode: FileNameMatchMode
    public var minSizeBytes: Int64?
    public var maxModifiedAgeHours: Double?
    public var textColorHex: String?
    public var backgroundColorHex: String?

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        target: FileColorRuleTarget = .any,
        extensions: [String] = [],
        namePattern: String = "",
        nameMatchMode: FileNameMatchMode = .contains,
        minSizeBytes: Int64? = nil,
        maxModifiedAgeHours: Double? = nil,
        textColorHex: String? = nil,
        backgroundColorHex: String? = nil
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.target = target
        self.extensions = extensions
        self.namePattern = namePattern
        self.nameMatchMode = nameMatchMode
        self.minSizeBytes = minSizeBytes
        self.maxModifiedAgeHours = maxModifiedAgeHours
        self.textColorHex = textColorHex
        self.backgroundColorHex = backgroundColorHex
    }
}
