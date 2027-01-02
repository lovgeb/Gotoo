import AppKit
import Foundation
import GotooAI
import UniformTypeIdentifiers

// MARK: - 0. 辅助窗口统一缩放卡片与表单行布局辅助

/// 共享的辅助窗口卡片与表单行缩放布局计算器（WCAG 2.2 SC 1.4.4 / SC 2.5.8）。
///
/// 统一基于 `DesignTokens.scaledDimension(_:for:)` 与 `DesignTokens.minPointerTarget` 计算
/// 卡片高度、行间距、标签宽度、控件目标尺寸及受屏幕可见区约束的窗口尺寸。
public struct UtilityWindowScaledLayout: Sendable {
    public let textScale: CGFloat

    @MainActor
    public init() {
        self.textScale = DesignTokens.clampedTextScale(DesignTokens.activeTextScale)
    }

    public init(textScale: CGFloat) {
        self.textScale = DesignTokens.clampedTextScale(textScale)
    }

    public func dimension(_ base: CGFloat) -> CGFloat {
        DesignTokens.scaledDimension(base, for: textScale)
    }

    public func targetHeight(_ base: CGFloat = DesignTokens.minPointerTarget) -> CGFloat {
        max(DesignTokens.minPointerTarget, dimension(base))
    }

    public func targetWidth(_ base: CGFloat = DesignTokens.minPointerTarget) -> CGFloat {
        max(DesignTokens.minPointerTarget, dimension(base))
    }

    public func labelHeight(_ base: CGFloat) -> CGFloat {
        dimension(base)
    }

    public func labelWidth(_ base: CGFloat, maxWidth: CGFloat? = nil) -> CGFloat {
        let scaled = dimension(base)
        if let maxWidth {
            return min(scaled, maxWidth)
        }
        return scaled
    }

    public func rowSpacing(_ base: CGFloat) -> CGFloat {
        dimension(base)
    }

    public func cardHeight(
        headerHeight: CGFloat = 0,
        rows: [CGFloat],
        rowGap: CGFloat,
        topPadding: CGFloat,
        bottomPadding: CGFloat
    ) -> CGFloat {
        var total = topPadding + bottomPadding
        if headerHeight > 0 {
            total += headerHeight
            if !rows.isEmpty {
                total += rowGap
            }
        }
        if !rows.isEmpty {
            total += rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * rowGap
        }
        return ceil(total)
    }

    public func clampedWindowContentSize(
        desired: NSSize,
        visibleFrame: NSRect?,
        horizontalMargin: CGFloat = 32,
        verticalMargin: CGFloat = 72
    ) -> (contentSize: NSSize, requiresVerticalScroll: Bool) {
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return (NSSize(width: ceil(desired.width), height: ceil(desired.height)), false)
        }
        let maxW = max(320, floor(visibleFrame.width - horizontalMargin))
        let maxH = max(240, floor(visibleFrame.height - verticalMargin))
        let clampedW = min(ceil(desired.width), maxW)
        let clampedH = min(ceil(desired.height), maxH)
        return (
            contentSize: NSSize(width: clampedW, height: clampedH),
            requiresVerticalScroll: ceil(desired.height) > clampedH + 0.5
        )
    }
}

// MARK: - 1. 增强版文件简介窗口 (⌘I)

@MainActor
public final class FileInfoWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public struct RemotePermissionContext: Sendable {
        public typealias ApplyPermissionsHandler =
            @Sendable (
                _ mode: Int,
                _ recursive: Bool,
                _ scope: RemoteRecursiveScope,
                _ addDirectoryExecuteBit: Bool
            ) async -> OpResult
        public typealias ApplyOwnershipHandler =
            @Sendable (
                _ owner: String?,
                _ group: String?,
                _ recursive: Bool,
                _ scope: RemoteRecursiveScope
            ) async -> OpResult

        public let serverKind: ServerProtocolKind
        public let supportsRecursiveChmod: Bool
        public let supportsOwnershipChange: Bool
        public let onApplyPermissions: ApplyPermissionsHandler
        public let onApplyOwnership: ApplyOwnershipHandler?

        public init(
            serverKind: ServerProtocolKind,
            supportsRecursiveChmod: Bool,
            supportsOwnershipChange: Bool = false,
            onApplyPermissions: @escaping ApplyPermissionsHandler,
            onApplyOwnership: ApplyOwnershipHandler? = nil
        ) {
            self.serverKind = serverKind
            self.supportsRecursiveChmod = supportsRecursiveChmod
            self.supportsOwnershipChange = supportsOwnershipChange
            self.onApplyPermissions = onApplyPermissions
            self.onApplyOwnership = onApplyOwnership
        }

        public init(
            serverKind: ServerProtocolKind,
            supportsRecursiveChmod: Bool,
            onApplyPermissions: @escaping @Sendable (_ mode: Int, _ recursive: Bool) async -> OpResult
        ) {
            self.serverKind = serverKind
            self.supportsRecursiveChmod = supportsRecursiveChmod
            self.supportsOwnershipChange = false
            self.onApplyPermissions = { mode, recursive, _, _ in
                await onApplyPermissions(mode, recursive)
            }
            self.onApplyOwnership = nil
        }
    }

    public struct RemoteSizeContext: Sendable {
        public let serverKind: ServerProtocolKind
        public let onCalculateSize: @Sendable () async -> Result<NetworkService.RemoteDirectorySizeResult, FileOpError>

        public init(
            serverKind: ServerProtocolKind,
            onCalculateSize: @escaping @Sendable () async -> Result<NetworkService.RemoteDirectorySizeResult, FileOpError>
        ) {
            self.serverKind = serverKind
            self.onCalculateSize = onCalculateSize
        }
    }

    public enum QuarantineConfirmationChoice: Sendable, Equatable {
        case cancel
        case clearTopLevel
        case clearRecursive
    }

    private struct ExtendedAttributesSnapshot: Sendable {
        let isApplicable: Bool
        let singleAttributes: [ExtendedAttributesService.AttributeEntry]
        let totalAttributeCount: Int
        let quarantinedItemCount: Int
        let hasLocalDirectory: Bool

        static let unavailable = ExtendedAttributesSnapshot(
            isApplicable: false,
            singleAttributes: [],
            totalAttributeCount: 0,
            quarantinedItemCount: 0,
            hasLocalDirectory: false
        )
    }

    private struct LocalItemInput: Sendable {
        let url: URL
        let fileExtension: String
        let isDirectory: Bool
        let isPackage: Bool
        let isEffectiveFolder: Bool
        let isImage: Bool
        let hasHiddenExtensionFallback: Bool
    }

    private struct MetadataSnapshotInput: Sendable {
        let generation: UInt64
        let totalEntryCount: Int
        let includesFolder: Bool
        let isLocalPermissionEditable: Bool
        let localItems: [LocalItemInput]
        let singleLocalIsImage: Bool
        let singleLocalURL: URL?
    }

    private struct OpenWithSnapshot: Sendable {
        enum Mode: Sendable {
            case notApplicable
            case noApps
            case multipleTypesUnavailable
            case singleOrUniform(apps: [URL], displayNames: [String], titles: [String], canChangeAll: Bool)
            case mixed(apps: [URL], displayNames: [String], titles: [String])
        }

        let mode: Mode
        let commonContentTypeIdentifier: String?
    }

    private struct MetadataSnapshot: Sendable {
        let generation: UInt64
        let creationDateUniform: Date?
        let isMixedCreationDates: Bool
        let fallbackCreationDate: Date?
        let modificationDateUniform: Date?
        let isMixedModificationDates: Bool
        let fallbackModificationDate: Date?
        let commentUniform: String?
        let isMixedComments: Bool
        let permissionUniformMode: Int?
        let permissionMixedBitmask: Int
        let isMixedPermissions: Bool
        let allLocked: Bool
        let canHideExtension: Bool
        let allHiddenExtension: Bool
        let resolvedOriginalPath: String?
        let imageDimensionsSummary: String?
        let openWith: OpenWithSnapshot
        let extendedAttributes: ExtendedAttributesSnapshot
    }

    private struct WriteRefreshResult: Sendable {
        let opResult: OpResult
        let refreshedEntries: [URL: FileEntry]
    }

    private struct TagWriteRefreshResult: Sendable {
        let report: FileService.FinderTagOperationReport
        let refreshedEntries: [URL: FileEntry]
    }

    private struct TimestampWriteRefreshResult: Sendable {
        let result: FileService.TimestampUpdateResult
        let refreshedEntries: [URL: FileEntry]
    }

    private static let inspectorDebounceDuration: Duration = .milliseconds(75)

    private var entries: [FileEntry]
    private var remotePermissionContext: RemotePermissionContext?
    private var remoteSizeContext: RemoteSizeContext?
    public let isInspectorMode: Bool
    private var selectionGeneration: UInt64 = 0
    private var entry: FileEntry {
        get { entries[0] }
        set {
            if entries.isEmpty { entries = [newValue] } else { entries[0] = newValue }
        }
    }
    public var entryCount: Int { entries.count }
    public var isEmptySelectionState: Bool { entries.isEmpty }
    public var isMultiSelectionMode: Bool { entries.count > 1 }
    public var isLockedChecked: Bool { lockedCheck.isChecked }
    public var isHideExtensionChecked: Bool { hideExtensionCheck.isChecked }
    public var isHideExtensionEnabled: Bool { hideExtensionCheck.isEnabled }
    public var isOpenWithEnabled: Bool { openWithPopUp.isEnabled }
    public var isChangeAllEnabled: Bool { changeAllBtn.isEnabled }
    public var isApplyEnclosedEnabled: Bool { applyEnclosedBtn.isEnabled }
    public var isPermissionsEditable: Bool { applyPermBtn.isEnabled }
    public var isRemoteRecursiveOptionsVisibleForTesting: Bool { !remoteRecursiveScopeControl.isHidden }
    public var isRemoteOwnershipSectionVisibleForTesting: Bool { !remoteOwnerField.isHidden }
    public var isApplyOwnershipEnabledForTesting: Bool { applyOwnershipBtn.isEnabled }
    public var isApplyOwnershipEnclosedEnabledForTesting: Bool { applyOwnershipEnclosedBtn.isEnabled }
    public var selectedRemoteRecursiveScopeForTesting: RemoteRecursiveScope { selectedRemoteRecursiveScope }
    public var isAddDirectoryExecuteBitCheckedForTesting: Bool { addDirExecuteCheck.isChecked }
    public var displayedRemoteOwnerText: String { remoteOwnerField.stringValue }
    public var displayedRemoteGroupText: String { remoteGroupField.stringValue }
    public var isCommentEditable: Bool { commentField.isEnabled }
    public var isTimestampsEditable: Bool { applyTimestampsBtn.isEnabled }
    public var isCreatedDatePickerEnabled: Bool { createdDatePicker.isEnabled }
    public var isModifiedDatePickerEnabled: Bool { modifiedDatePicker.isEnabled }
    public var isMixedCreationDatesForTesting: Bool { hasMixedCreationDates }
    public var isMixedModificationDatesForTesting: Bool { hasMixedModificationDates }
    public var timestampsHintTextForTesting: String { timestampsHintLabel.stringValue }
    public var displayedCommentText: String { commentField.stringValue }
    public var commentPlaceholderText: String { commentField.placeholderString ?? "" }
    public var displayedPermissionsText: String { permCodeLabel.stringValue }
    public var displayedOctalText: String { permOctalField.stringValue }
    public var displayedOwnerGroupText: String { ownerGroupValLabel.stringValue }
    public var displayedOriginalTargetText: String { origValLabel.stringValue }
    public var displayedSizeText: String {
        isMultiSelectionMode ? multiSizeValLabel.stringValue : sizeValLabel.stringValue
    }
    public var isCalculateRemoteSizeButtonVisibleForTesting: Bool {
        isMultiSelectionMode ? !multiCalcRemoteSizeBtn.isHidden : !singleCalcRemoteSizeBtn.isHidden
    }
    public var isCalculatingRemoteSizeForTesting: Bool { isCalculatingRemoteSize }
    public var statusHintTextForTesting: String { statusHintLabel.stringValue }

    public var onRenamed: ((FileEntry, String) -> Void)?
    public var onMetadataChanged: (() -> Void)?
    public var onCalculateHash: ((FileEntry) -> Void)?
    public var quarantineConfirmationHandlerForTesting: ((_ itemCount: Int, _ includesDirectory: Bool) -> QuarantineConfirmationChoice)?
    public var announcementService: AccessibilityAnnouncementService

    // Scrollable body host & persistent mode containers (reused across all selection updates)
    private let bodyScrollView = GotooScrollView(frame: .zero)
    private let bodyDocView = NSView(frame: .zero)
    private let emptyModeContainer = NSView(frame: .zero)
    private let singleModeContainer = NSView(frame: .zero)
    private let multiModeContainer = NSView(frame: .zero)
    private let metadataContainer = NSView(frame: .zero)

    // Empty mode views
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(labelWithString: "")

    // Single-item mode views
    private let singleIconView = NSImageView()
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let singleSubtitleLabel = NSTextField(labelWithString: "")
    private let infoCard = GotooCardView(frame: .zero)
    private let singleSizeKeyLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.label.size", defaultValue: "Size"))
    private let sizeValLabel = NSTextField(labelWithString: "—")
    private let singleCalcRemoteSizeBtn = GotooPillButton(
        title: GotooL10n.text("remoteSize.action.calculate", defaultValue: "Calculate"),
        symbol: "arrow.clockwise",
        style: .neutral
    )
    private let singleDimsKeyLabel = NSTextField(labelWithString: "")
    private let dimsValLabel = NSTextField(labelWithString: "—")
    private let singleOwnerGroupKeyLabel = NSTextField(labelWithString: "")
    private let ownerGroupValLabel = NSTextField(labelWithString: "")
    private let singleOrigKeyLabel = NSTextField(labelWithString: "")
    private let origValLabel = NSTextField(labelWithString: "")
    private let singlePathKeyLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.label.location", defaultValue: "Where"))
    private let pathValLabel = NSTextField(labelWithString: "")
    private let copyPathBtn = GotooPillButton(title: GotooL10n.text("common.copy", defaultValue: "Copy"), symbol: "doc.on.doc", style: .ghost)

    // Multi-item mode views
    private let multiIconView = NSImageView()
    private let multiTitleLabel = NSTextField(labelWithString: "")
    private let multiSubtitleLabel = NSTextField(labelWithString: "")
    private let multiInfoCard = GotooCardView(frame: .zero)
    private let multiSizeKeyLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.label.total_size", defaultValue: "Total Size"))
    private let multiSizeValLabel = NSTextField(labelWithString: "—")
    private let multiCalcRemoteSizeBtn = GotooPillButton(
        title: GotooL10n.text("remoteSize.action.calculate", defaultValue: "Calculate"),
        symbol: "arrow.clockwise",
        style: .neutral
    )
    private let multiPathKeyLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.label.location", defaultValue: "Where"))
    private let multiPathValLabel = NSTextField(labelWithString: "")
    private let copyAllBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.action.copy_paths", defaultValue: "Copy Paths"),
        symbol: "doc.on.doc",
        style: .ghost
    )
    private let multiKindKeyLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.label.kind", defaultValue: "Kind"))
    private let multiKindValLabel = NSTextField(labelWithString: "")

    // Shared metadata card & controls
    private let metaCard = GotooCardView(frame: .zero)
    private let timestampsTitleLabel = NSTextField(
        labelWithString: GotooL10n.text("fileInfo.timestamps.title", defaultValue: "Timestamps")
    )
    private let timestampsHintLabel = NSTextField(labelWithString: "")
    private let applyTimestampsBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.timestamps.apply", defaultValue: "Apply Dates"),
        style: .neutral
    )
    private let createdDateLabel = NSTextField(
        labelWithString: GotooL10n.text("fileInfo.timestamps.created", defaultValue: "Created")
    )
    private let createdDatePicker = NSDatePicker(frame: .zero)
    private let modifiedDateLabel = NSTextField(
        labelWithString: GotooL10n.text("fileInfo.timestamps.modified", defaultValue: "Modified")
    )
    private let modifiedDatePicker = NSDatePicker(frame: .zero)
    private let divTimestamps = HairlineView(frame: .zero)

    private let tagTitleLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.section.tags", defaultValue: "Tags"))
    private let clearTagBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.clear_tags", defaultValue: "Clear Tags"), style: .neutral)
    private var tagDotButtons: [(button: GotooHoverButton, name: String, color: NSColor)] = []
    private let tagTokenField = FinderTagTokenField(frame: .zero)
    private var previousCommonTags: [String] = []
    private let div1 = HairlineView(frame: .zero)

    private let cmtTitleLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.section.finder_comments", defaultValue: "Comments"))
    private let commentField = GotooCapsuleTextField(frame: .zero)
    private let saveCommentBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.save_comment", defaultValue: "Save Comment"), style: .neutral)
    private let div2 = HairlineView(frame: .zero)

    private let openWithTitleLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.section.open_with", defaultValue: "Open With"))
    private let openWithPopUp = GotooPopUpButton(frame: .zero)
    private let changeAllBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.change_all", defaultValue: "Change All…"), style: .neutral)
    private var openWithAppURLs: [URL] = []
    private var openWithAppDisplayNames: [String] = []
    private var selectedOpenWithAppURL: URL?
    private var cachedCommonContentTypeIdentifier: String?
    private var hasMixedOpenWithOption = false
    private let divOpenWith = HairlineView(frame: .zero)

    private let permTitleLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.section.permissions", defaultValue: "Permissions"))
    private let permCodeLabel = NSTextField(labelWithString: "")
    private let applyEnclosedBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.apply_enclosed", defaultValue: "Apply to Enclosed…"), style: .neutral)
    private let applyPermBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.apply_permissions", defaultValue: "Apply Permissions"), style: .neutral)
    private var permRoleLabels: [NSTextField] = []
    private var permChecks: [[GotooPillButton]] = []
    private let octalLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.octalMode", defaultValue: "Octal"))
    private let permOctalField = GotooCapsuleTextField(frame: .zero)
    private let remoteRecursiveScopeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileInfo.permissions.recursiveScope", defaultValue: "Scope"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let remoteRecursiveScopeControl = GotooSegmentedPill(
        titles: [
            GotooL10n.text("fileInfo.permissions.scopeAll", defaultValue: "All"),
            GotooL10n.text("fileInfo.permissions.scopeFilesOnly", defaultValue: "Files Only"),
            GotooL10n.text("fileInfo.permissions.scopeDirectoriesOnly", defaultValue: "Directories Only"),
        ]
    )
    private let addDirExecuteCheck = GotooCheckBox(
        title: GotooL10n.text("fileInfo.permissions.addDirExecute", defaultValue: "Add X to directories"),
        isChecked: false
    )
    private let remoteOwnerLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileInfo.ownership.owner", defaultValue: "Owner"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let remoteOwnerField = GotooCapsuleTextField(frame: .zero)
    private let remoteGroupLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileInfo.ownership.group", defaultValue: "Group"),
        font: DesignTokens.fontSmall(11.5)
    )
    private let remoteGroupField = GotooCapsuleTextField(frame: .zero)
    private let applyOwnershipBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.ownership.apply", defaultValue: "Apply Owner"),
        style: .neutral
    )
    private let applyOwnershipEnclosedBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.ownership.applyEnclosed", defaultValue: "Apply Owner to Enclosed…"),
        style: .neutral
    )
    private var showRemoteRecursiveOptions = false
    private var showRemoteOwnershipSection = false
    private var canApplyRemoteOwnershipEnclosed = false
    private var isWritingOwnership = false
    private var currentSpecialBits: Int = 0
    private var isUpdatingOctalField = false
    private var isMixedPermissionsDisplay = false
    private let div3 = HairlineView(frame: .zero)

    private let lockedCheck = GotooCheckBox(
        title: GotooL10n.text("fileInfo.checkbox.locked", defaultValue: "Locked (prevent editing and deletion)"),
        isChecked: false
    )
    private let hideExtensionCheck = GotooCheckBox(
        title: GotooL10n.text("fileInfo.checkbox.hide_extension", defaultValue: "Hide extension"),
        isChecked: false
    )

    // Collapsible Extended Attributes section (local items only)
    private let divXattr = HairlineView(frame: .zero)
    private let xattrToggleBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.xattr.title", defaultValue: "Extended Attributes"),
        symbol: "chevron.right",
        style: .ghost
    )
    private let clearQuarantineBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.xattr.clearQuarantine", defaultValue: "Clear Quarantine"),
        symbol: "shield.slash",
        style: .destructive
    )
    private let xattrEmptyLabel = NSTextField(
        labelWithString: GotooL10n.text("fileInfo.xattr.empty", defaultValue: "No extended attributes")
    )
    private let xattrMultiSummaryLabel = NSTextField(labelWithString: "")
    private let xattrListCard = BackgroundView(frame: .zero)
    private let xattrListScrollView = GotooScrollView(frame: .zero)
    private let xattrTableView = GotooAccessibleTableView(frame: .zero)
    internal var xattrTableViewForTesting: GotooAccessibleTableView { xattrTableView }
    private let xattrTableAdapter = FileInfoXattrTableAdapter()
    private let xattrPreviewCard = BackgroundView(frame: .zero)
    private let xattrPreviewScrollView = GotooScrollView(frame: .zero)
    private let xattrPreviewTextView = NSTextView(frame: .zero)
    private let xattrCopyValueBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.xattr.copyValue", defaultValue: "Copy Value"),
        symbol: "doc.on.doc",
        style: .neutral
    )
    private let xattrRemoveBtn = GotooPillButton(
        title: GotooL10n.text("fileInfo.xattr.removeAttribute", defaultValue: "Remove Attribute"),
        symbol: "trash",
        style: .destructive
    )

    // Shared footer views
    private let footerDivider = HairlineView(frame: .zero)
    private let statusHintLabel = NSTextField(labelWithString: "")
    private let hashBtn = GotooPillButton(title: GotooL10n.text("fileInfo.action.calculate_hash", defaultValue: "Calculate Hash…"), style: .neutral)
    private let closeBtn = GotooPillButton(title: GotooL10n.text("common.close", defaultValue: "Close"), style: .neutral)

    public var tagSelectionStatesForTesting: [String: FileService.FinderTagSelectionState] {
        var result: [String: FileService.FinderTagSelectionState] = [:]
        for pair in tagDotButtons {
            result[pair.name] = pair.button.tagSelectionState
        }
        return result
    }

    private var resolvedOriginalText: String?
    private var ownerGroupDisplayText: String?
    private var secondaryLabels: [NSTextField] = []
    private var tertiaryLabels: [NSTextField] = []
    private var sectionDividers: [HairlineView] = []
    private var statusHintSeverity: StatusSeverity = .info
    private var isWritingPermissions = false
    private var isWritingComment = false
    private var isWritingLock = false
    private var isWritingHideExtension = false
    private var isWritingTags = false
    private var isWritingTimestamps = false
    private var isWritingXattr = false
    private var isXattrExpanded = false
    private var xattrAttributes: [ExtendedAttributesService.AttributeEntry] = []
    private var selectedXattrName: String?
    private var xattrTotalCount = 0
    private var xattrQuarantinedItemCount = 0
    private var xattrHasLocalDirectory = false
    private var hasMixedCreationDates = false
    private var hasMixedModificationDates = false
    private var didEditCreationDate = false
    private var didEditModificationDate = false
    private var loadedCreationDate: Date?
    private var loadedModificationDate: Date?
    private var isCalculatingRemoteSize = false

    nonisolated(unsafe) private var dirSizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var remoteSizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var metadataTask: Task<Void, Never>?
    private var pendingWriteTasks: [UUID: Task<Void, Never>] = [:]

    private var localEditableEntries: [FileEntry] {
        entries.filter { !$0.isRemote && !$0.isArchiveMember && $0.url.isFileURL }
    }

    private var isXattrSectionApplicable: Bool {
        !entries.isEmpty && localEditableEntries.count == entries.count
    }

    private var remoteEditableCandidateEntries: [FileEntry] {
        entries.filter { $0.isRemote && !$0.isArchiveMember }
    }

    private var canCalculateSingleRemoteSize: Bool {
        entries.count == 1
            && entries[0].isDirectory
            && entries[0].isRemote
            && !entries[0].isArchiveMember
            && remoteSizeContext != nil
    }

    private var canCalculateMultiRemoteSize: Bool {
        entries.count > 1
            && entries.contains { $0.isDirectory && $0.isRemote && !$0.isArchiveMember }
            && remoteSizeContext != nil
    }

    deinit {
        dirSizeTask?.cancel()
        remoteSizeTask?.cancel()
        metadataTask?.cancel()
    }

    public convenience init(
        entry: FileEntry,
        remotePermissionContext: RemotePermissionContext? = nil,
        remoteSizeContext: RemoteSizeContext? = nil,
        isInspectorMode: Bool = false,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.init(
            entries: [entry],
            remotePermissionContext: remotePermissionContext,
            remoteSizeContext: remoteSizeContext,
            isInspectorMode: isInspectorMode,
            announcementService: announcementService
        )
    }

    public init(
        entries: [FileEntry],
        remotePermissionContext: RemotePermissionContext? = nil,
        remoteSizeContext: RemoteSizeContext? = nil,
        isInspectorMode: Bool = false,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        let safeEntries: [FileEntry]
        if isInspectorMode {
            safeEntries = entries
        } else {
            safeEntries = entries.isEmpty ? [Self.fallbackHomeEntry()] : entries
        }
        self.entries = safeEntries
        self.remotePermissionContext = remotePermissionContext
        self.remoteSizeContext = remoteSizeContext
        self.isInspectorMode = isInspectorMode
        self.announcementService = announcementService

        let layout = UtilityWindowScaledLayout()
        let metrics = Self.computeWindowMetrics(
            for: safeEntries,
            isInspectorMode: isInspectorMode,
            resolvedOriginalText: nil,
            layout: layout
        )
        self.resolvedOriginalText = metrics.originalText
        self.ownerGroupDisplayText = metrics.ownerGroupText

        let initialSize = layout.clampedWindowContentSize(
            desired: NSSize(width: metrics.width, height: metrics.height),
            visibleFrame: NSScreen.main?.visibleFrame
        ).contentSize

        let win: NSWindow
        if isInspectorMode {
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: initialSize),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = true
            panel.becomesKeyOnlyIfNeeded = true
            win = panel
        } else {
            win = NSWindow(
                contentRect: NSRect(origin: .zero, size: initialSize),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
        }
        win.title = metrics.title
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        setupPersistentViewHierarchy()
        registerForThemeUpdates()
        updateUIForCurrentEntries()
    }

    public func windowWillClose(_ notification: Notification) {
        dirSizeTask?.cancel()
        dirSizeTask = nil
        remoteSizeTask?.cancel()
        remoteSizeTask = nil
        metadataTask?.cancel()
        metadataTask = nil
        isCalculatingRemoteSize = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        closeBtn
    }

    private static func fallbackHomeEntry() -> FileEntry {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        return FileEntry(url: homeURL, name: homeURL.lastPathComponent, isDirectory: true)
    }

    private struct WindowMetrics {
        let originalText: String?
        let ownerGroupText: String?
        let width: CGFloat
        let height: CGFloat
        let title: String
    }

    private static func computeWindowMetrics(
        for entries: [FileEntry],
        isInspectorMode: Bool,
        resolvedOriginalText: String?,
        layout: UtilityWindowScaledLayout
    ) -> WindowMetrics {
        let width = layout.dimension(472)
        if entries.isEmpty {
            return WindowMetrics(
                originalText: nil,
                ownerGroupText: nil,
                width: width,
                height: layout.dimension(260),
                title: GotooL10n.text("fileInfo.inspector.titleEmpty", defaultValue: "Inspector")
            )
        }
        let isMulti = entries.count > 1
        let primary = entries[0]
        let origText: String?
        if !isMulti {
            if primary.isRemote {
                if let target = primary.symlinkTarget, !target.isEmpty {
                    origText = target
                } else {
                    origText = nil
                }
            } else {
                origText = resolvedOriginalText
            }
        } else {
            origText = nil
        }

        let ownerGroupText: String?
        if !isMulti && primary.isRemote && (primary.ownerName != nil || primary.groupName != nil) {
            let owner = primary.ownerName ?? "—"
            let group = primary.groupName ?? "—"
            ownerGroupText = "\(owner) : \(group)"
        } else {
            ownerGroupText = nil
        }

        let baseHeight: CGFloat
        if isMulti {
            baseHeight = 746
        } else {
            let extraImage: CGFloat = primary.isImage ? 28 : 0
            let extraOrig: CGFloat = origText != nil ? 28 : 0
            let extraOwnerGroup: CGFloat = ownerGroupText != nil ? 28 : 0
            baseHeight = 722 + extraImage + extraOrig + extraOwnerGroup
        }
        let height = layout.dimension(baseHeight)

        let title: String
        if isInspectorMode {
            title =
                isMulti
                ? String(format: GotooL10n.text("fileInfo.inspector.titleMultiple", defaultValue: "Inspector (%d Items)"), entries.count)
                : String(format: GotooL10n.text("fileInfo.inspector.titleSingle", defaultValue: "%@ Inspector"), primary.name)
        } else {
            title =
                isMulti
                ? GotooL10n.format("fileInfo.title.multi", defaultValue: "Multiple Item Info (%lld items)", Int64(entries.count))
                : GotooL10n.format("fileInfo.title.single", defaultValue: "%@ Info", primary.name)
        }

        return WindowMetrics(
            originalText: origText,
            ownerGroupText: ownerGroupText,
            width: width,
            height: height,
            title: title
        )
    }

    public func updateSelection(
        entries newEntries: [FileEntry],
        remotePermissionContext newRemoteContext: RemotePermissionContext? = nil,
        remoteSizeContext newRemoteSizeContext: RemoteSizeContext? = nil
    ) {
        dirSizeTask?.cancel()
        dirSizeTask = nil
        remoteSizeTask?.cancel()
        remoteSizeTask = nil
        metadataTask?.cancel()
        metadataTask = nil
        selectionGeneration &+= 1
        isWritingPermissions = false
        isWritingOwnership = false
        isWritingComment = false
        isWritingLock = false
        isWritingHideExtension = false
        isWritingTags = false
        isWritingTimestamps = false
        isWritingXattr = false
        xattrAttributes = []
        selectedXattrName = nil
        xattrTotalCount = 0
        xattrQuarantinedItemCount = 0
        xattrHasLocalDirectory = false
        didEditCreationDate = false
        didEditModificationDate = false
        isCalculatingRemoteSize = false

        if isInspectorMode {
            self.entries = newEntries
        } else {
            self.entries = newEntries.isEmpty ? [Self.fallbackHomeEntry()] : newEntries
        }
        self.remotePermissionContext = newRemoteContext
        self.remoteSizeContext = newRemoteSizeContext

        let layout = UtilityWindowScaledLayout()
        let metrics = Self.computeWindowMetrics(
            for: self.entries,
            isInspectorMode: isInspectorMode,
            resolvedOriginalText: nil,
            layout: layout
        )
        self.resolvedOriginalText = metrics.originalText
        self.ownerGroupDisplayText = metrics.ownerGroupText

        applyWindowMetrics(metrics, layout: layout)
        updateUIForCurrentEntries()
    }

    private func applyWindowMetrics(_ metrics: WindowMetrics, layout: UtilityWindowScaledLayout) {
        guard let win = window else { return }
        let visibleFrame = win.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let clamped = layout.clampedWindowContentSize(
            desired: NSSize(width: metrics.width, height: metrics.height),
            visibleFrame: visibleFrame
        ).contentSize
        let oldFrame = win.frame
        let targetSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: clamped)).size
        if abs(oldFrame.size.width - targetSize.width) > 0.5 || abs(oldFrame.size.height - targetSize.height) > 0.5 {
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - targetSize.height)
            win.setFrame(NSRect(origin: newOrigin, size: targetSize), display: false)
        }
        win.title = metrics.title
    }

    private func setupPersistentViewHierarchy() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        secondaryLabels.removeAll()
        tertiaryLabels.removeAll()
        sectionDividers.removeAll()
        tagDotButtons.removeAll()
        permRoleLabels.removeAll()
        permChecks.removeAll()

        // Scrollable body host above fixed footer
        bodyScrollView.hasVerticalScroller = true
        bodyScrollView.hasHorizontalScroller = false
        bodyScrollView.autohidesScrollers = true
        bodyScrollView.drawsBackground = false
        bodyScrollView.borderType = .noBorder
        bodyScrollView.documentView = bodyDocView
        content.addSubview(bodyScrollView)

        // 1. Empty mode container
        emptyIconView.imageScaling = .scaleProportionallyUpOrDown
        let emptyImg = NSImage(
            systemSymbolName: "info.circle",
            accessibilityDescription: GotooL10n.text("fileInfo.inspector.emptyTitle", defaultValue: "No Selection")
        )
        emptyImg?.isTemplate = true
        emptyIconView.image = emptyImg
        emptyModeContainer.addSubview(emptyIconView)

        emptyTitleLabel.stringValue = GotooL10n.text("fileInfo.inspector.emptyTitle", defaultValue: "No Selection")
        emptyTitleLabel.font = DesignTokens.fontTitle(14.5)
        emptyTitleLabel.alignment = .center
        emptyModeContainer.addSubview(emptyTitleLabel)

        emptySubtitleLabel.stringValue = GotooL10n.text(
            "fileInfo.inspector.emptySubtitle",
            defaultValue: "Select one or more items to inspect and edit metadata."
        )
        emptySubtitleLabel.font = DesignTokens.fontSmall(12)
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.lineBreakMode = .byWordWrapping
        emptySubtitleLabel.maximumNumberOfLines = 2
        emptyModeContainer.addSubview(emptySubtitleLabel)
        bodyDocView.addSubview(emptyModeContainer)

        // 2. Single-item mode container
        singleIconView.imageScaling = .scaleProportionallyUpOrDown
        singleIconView.contentTintColor = nil
        singleModeContainer.addSubview(singleIconView)

        nameField.font = DesignTokens.fontTitle(14.5)
        nameField.showsBorderOnlyWhenFocused = true
        nameField.setAccessibilityLabel(GotooL10n.text("fileInfo.accessibility.file_name", defaultValue: "File Name"))
        nameField.onSubmit = { [weak self] _ in self?.commitRename() }
        singleModeContainer.addSubview(nameField)

        singleSubtitleLabel.font = DesignTokens.fontSmall(11.5)
        singleModeContainer.addSubview(singleSubtitleLabel)

        infoCard.showsShadow = false
        singleModeContainer.addSubview(infoCard)

        func configureInfoRow(keyLabel: NSTextField, valLabel: NSTextField, in container: NSView) {
            keyLabel.font = DesignTokens.fontSmall(11.5)
            keyLabel.alignment = .left
            tertiaryLabels.append(keyLabel)
            container.addSubview(keyLabel)

            valLabel.font = DesignTokens.fontMonoDigits(11.5)
            valLabel.lineBreakMode = .byTruncatingMiddle
            valLabel.isSelectable = true
            container.addSubview(valLabel)
        }

        configureInfoRow(keyLabel: singleSizeKeyLabel, valLabel: sizeValLabel, in: infoCard.contentContainer)
        configureInfoRow(keyLabel: singleDimsKeyLabel, valLabel: dimsValLabel, in: infoCard.contentContainer)
        configureInfoRow(keyLabel: singleOwnerGroupKeyLabel, valLabel: ownerGroupValLabel, in: infoCard.contentContainer)
        configureInfoRow(keyLabel: singleOrigKeyLabel, valLabel: origValLabel, in: infoCard.contentContainer)
        configureInfoRow(keyLabel: singlePathKeyLabel, valLabel: pathValLabel, in: infoCard.contentContainer)

        copyPathBtn.controlSize = .mini
        copyPathBtn.font = DesignTokens.fontMicro(10)
        copyPathBtn.horizontalPadding = 7
        copyPathBtn.verticalPadding = 2
        copyPathBtn.target = self
        copyPathBtn.action = #selector(copyPath)
        infoCard.contentContainer.addSubview(copyPathBtn)

        singleCalcRemoteSizeBtn.controlSize = .mini
        singleCalcRemoteSizeBtn.font = DesignTokens.fontMicro(10)
        singleCalcRemoteSizeBtn.symbolPointSize = 10
        singleCalcRemoteSizeBtn.horizontalPadding = 7
        singleCalcRemoteSizeBtn.verticalPadding = 2
        singleCalcRemoteSizeBtn.target = self
        singleCalcRemoteSizeBtn.action = #selector(toggleRemoteSizeCalculation)
        singleCalcRemoteSizeBtn.isHidden = true
        infoCard.contentContainer.addSubview(singleCalcRemoteSizeBtn)
        bodyDocView.addSubview(singleModeContainer)

        // 3. Multi-item mode container
        multiIconView.imageScaling = .scaleProportionallyUpOrDown
        let stackImg =
            NSImage(
                systemSymbolName: "square.stack.3d.up.fill",
                accessibilityDescription: GotooL10n.text("fileInfo.accessibility.multi_info", defaultValue: "Multiple Item Info")
            )
            ?? NSWorkspace.shared.icon(for: .folder)
        stackImg.isTemplate = true
        multiIconView.image = stackImg
        multiModeContainer.addSubview(multiIconView)

        multiTitleLabel.font = DesignTokens.fontTitle(15)
        multiModeContainer.addSubview(multiTitleLabel)

        multiSubtitleLabel.font = DesignTokens.fontSmall(11.5)
        multiModeContainer.addSubview(multiSubtitleLabel)

        multiInfoCard.showsShadow = false
        multiModeContainer.addSubview(multiInfoCard)

        configureInfoRow(keyLabel: multiSizeKeyLabel, valLabel: multiSizeValLabel, in: multiInfoCard.contentContainer)
        configureInfoRow(keyLabel: multiPathKeyLabel, valLabel: multiPathValLabel, in: multiInfoCard.contentContainer)
        configureInfoRow(keyLabel: multiKindKeyLabel, valLabel: multiKindValLabel, in: multiInfoCard.contentContainer)

        copyAllBtn.controlSize = .mini
        copyAllBtn.font = DesignTokens.fontMicro(10)
        copyAllBtn.horizontalPadding = 7
        copyAllBtn.verticalPadding = 2
        copyAllBtn.target = self
        copyAllBtn.action = #selector(copyAllPaths)
        multiInfoCard.contentContainer.addSubview(copyAllBtn)

        multiCalcRemoteSizeBtn.controlSize = .mini
        multiCalcRemoteSizeBtn.font = DesignTokens.fontMicro(10)
        multiCalcRemoteSizeBtn.symbolPointSize = 10
        multiCalcRemoteSizeBtn.horizontalPadding = 7
        multiCalcRemoteSizeBtn.verticalPadding = 2
        multiCalcRemoteSizeBtn.target = self
        multiCalcRemoteSizeBtn.action = #selector(toggleRemoteSizeCalculation)
        multiCalcRemoteSizeBtn.isHidden = true
        multiInfoCard.contentContainer.addSubview(multiCalcRemoteSizeBtn)
        bodyDocView.addSubview(multiModeContainer)

        // 4. Shared metadata container
        metaCard.showsShadow = false
        metadataContainer.addSubview(metaCard)

        func configureDatePicker(_ picker: NSDatePicker, action: Selector) {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerMode = .single
            picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
            picker.font = DesignTokens.fontMonoDigits(11.5)
            picker.calendar = Calendar(identifier: .gregorian)
            picker.timeZone = .current
            picker.isBordered = true
            picker.isBezeled = true
            picker.drawsBackground = true
            picker.target = self
            picker.action = action
        }

        timestampsTitleLabel.font = DesignTokens.fontSmall(12)
        secondaryLabels.append(timestampsTitleLabel)
        metadataContainer.addSubview(timestampsTitleLabel)

        timestampsHintLabel.font = DesignTokens.fontSmall(11)
        timestampsHintLabel.lineBreakMode = .byWordWrapping
        timestampsHintLabel.maximumNumberOfLines = 0
        timestampsHintLabel.usesSingleLineMode = false
        timestampsHintLabel.isHidden = true
        tertiaryLabels.append(timestampsHintLabel)
        metadataContainer.addSubview(timestampsHintLabel)

        applyTimestampsBtn.controlSize = .small
        applyTimestampsBtn.target = self
        applyTimestampsBtn.action = #selector(applyTimestamps)
        metadataContainer.addSubview(applyTimestampsBtn)

        createdDateLabel.font = DesignTokens.fontSmall(11.5)
        secondaryLabels.append(createdDateLabel)
        metadataContainer.addSubview(createdDateLabel)

        configureDatePicker(createdDatePicker, action: #selector(createdDatePickerChanged(_:)))
        GotooAccessibilityHelpers.associateLabel(createdDateLabel, with: createdDatePicker)
        metadataContainer.addSubview(createdDatePicker)

        modifiedDateLabel.font = DesignTokens.fontSmall(11.5)
        secondaryLabels.append(modifiedDateLabel)
        metadataContainer.addSubview(modifiedDateLabel)

        configureDatePicker(modifiedDatePicker, action: #selector(modifiedDatePickerChanged(_:)))
        GotooAccessibilityHelpers.associateLabel(modifiedDateLabel, with: modifiedDatePicker)
        metadataContainer.addSubview(modifiedDatePicker)

        sectionDividers.append(divTimestamps)
        metadataContainer.addSubview(divTimestamps)

        tagTitleLabel.font = DesignTokens.fontSmall(12)
        secondaryLabels.append(tagTitleLabel)
        metadataContainer.addSubview(tagTitleLabel)

        for pair in FileService.standardTagPalette {
            let dot = GotooHoverButton(title: "", target: self, action: #selector(applyTag(_:)))
            dot.isBordered = false
            let tip = GotooL10n.format("fileInfo.tag.tooltip", defaultValue: "Tag as “%@”", pair.name)
            dot.toolTip = tip
            dot.setAccessibilityLabel(tip)
            dot.identifier = NSUserInterfaceItemIdentifier(pair.name)
            dot.image = circleImage(color: pair.color, size: 15)
            dot.tagRingColor = pair.color
            metadataContainer.addSubview(dot)
            tagDotButtons.append((dot, pair.name, pair.color))
        }

        clearTagBtn.controlSize = .small
        clearTagBtn.target = self
        clearTagBtn.action = #selector(clearTag)
        metadataContainer.addSubview(clearTagBtn)

        tagTokenField.onCommitTags = { [weak self] newTags in
            self?.commitTokenFieldTags(newTags)
        }
        GotooAccessibilityHelpers.associateLabel(tagTitleLabel, with: tagTokenField)
        metadataContainer.addSubview(tagTokenField)

        sectionDividers.append(div1)
        metadataContainer.addSubview(div1)

        cmtTitleLabel.font = DesignTokens.fontSmall(11.5)
        secondaryLabels.append(cmtTitleLabel)
        metadataContainer.addSubview(cmtTitleLabel)

        commentField.font = DesignTokens.fontSmall(12)
        commentField.onSubmit = { [weak self] _ in
            self?.saveComment()
            self?.window?.makeFirstResponder(nil)
        }
        GotooAccessibilityHelpers.associateLabel(cmtTitleLabel, with: commentField)
        metadataContainer.addSubview(commentField)

        saveCommentBtn.controlSize = .small
        saveCommentBtn.target = self
        saveCommentBtn.action = #selector(saveComment)
        metadataContainer.addSubview(saveCommentBtn)

        sectionDividers.append(div2)
        metadataContainer.addSubview(div2)

        openWithTitleLabel.font = DesignTokens.fontSmall(11.5)
        secondaryLabels.append(openWithTitleLabel)
        metadataContainer.addSubview(openWithTitleLabel)

        openWithPopUp.onSelect = { [weak self] idx, _ in
            self?.handleOpenWithSelection(index: idx)
        }
        GotooAccessibilityHelpers.associateLabel(openWithTitleLabel, with: openWithPopUp)
        metadataContainer.addSubview(openWithPopUp)

        changeAllBtn.controlSize = .small
        changeAllBtn.target = self
        changeAllBtn.action = #selector(changeAllOpenWith)
        metadataContainer.addSubview(changeAllBtn)

        sectionDividers.append(divOpenWith)
        metadataContainer.addSubview(divOpenWith)

        permTitleLabel.font = DesignTokens.fontSmall(11.5)
        secondaryLabels.append(permTitleLabel)
        metadataContainer.addSubview(permTitleLabel)

        permCodeLabel.font = DesignTokens.fontMonoDigits(11.5)
        metadataContainer.addSubview(permCodeLabel)

        applyEnclosedBtn.controlSize = .small
        applyEnclosedBtn.target = self
        applyEnclosedBtn.action = #selector(applyPermissionsToEnclosedItems)
        metadataContainer.addSubview(applyEnclosedBtn)

        applyPermBtn.controlSize = .small
        applyPermBtn.target = self
        applyPermBtn.action = #selector(applyPermissions)
        metadataContainer.addSubview(applyPermBtn)

        let roles = [
            GotooL10n.text("fileInfo.permission.role.owner", defaultValue: "Owner"),
            GotooL10n.text("fileInfo.permission.role.group", defaultValue: "Group"),
            GotooL10n.text("fileInfo.permission.role.others", defaultValue: "Everyone"),
        ]
        let bits = [
            GotooL10n.text("fileInfo.permission.bit.read", defaultValue: "Read (r)"),
            GotooL10n.text("fileInfo.permission.bit.write", defaultValue: "Write (w)"),
            GotooL10n.text("fileInfo.permission.bit.execute", defaultValue: "Execute (x)"),
        ]
        for roleTitle in roles {
            let rl = NSTextField(labelWithString: roleTitle)
            rl.font = DesignTokens.fontSmall(11.5)
            secondaryLabels.append(rl)
            permRoleLabels.append(rl)
            metadataContainer.addSubview(rl)

            var rowChecks: [GotooPillButton] = []
            for bitTitle in bits {
                let chip = GotooPillButton(title: bitTitle, style: .neutral, isToggleable: true)
                chip.controlSize = .small
                chip.font = DesignTokens.fontSmall(11)
                chip.setAccessibilityLabel("\(roleTitle) \(bitTitle)")
                chip.target = self
                chip.action = #selector(permCheckToggled(_:))
                metadataContainer.addSubview(chip)
                rowChecks.append(chip)
            }
            permChecks.append(rowChecks)
        }

        octalLabel.font = DesignTokens.fontSmall(11)
        secondaryLabels.append(octalLabel)
        metadataContainer.addSubview(octalLabel)

        permOctalField.font = DesignTokens.fontMonoDigits(12)
        permOctalField.setAccessibilityLabel(GotooL10n.text("fileInfo.octalMode", defaultValue: "Octal"))
        permOctalField.onTextChanged = { [weak self] text in
            self?.handleOctalFieldChanged(text)
        }
        permOctalField.onEndEditing = { [weak self] text in
            self?.handleOctalFieldEndEditing(text)
        }
        permOctalField.onSubmit = { [weak self] _ in
            self?.applyPermissions()
        }
        GotooAccessibilityHelpers.associateLabel(octalLabel, with: permOctalField)
        metadataContainer.addSubview(permOctalField)

        secondaryLabels.append(remoteRecursiveScopeLabel)
        remoteRecursiveScopeLabel.isHidden = true
        metadataContainer.addSubview(remoteRecursiveScopeLabel)

        remoteRecursiveScopeControl.selectedIndex = 0
        remoteRecursiveScopeControl.isHidden = true
        remoteRecursiveScopeControl.onSelect = { [weak self] _ in
            self?.syncAddDirExecuteEnabledState()
        }
        GotooAccessibilityHelpers.associateLabel(remoteRecursiveScopeLabel, with: remoteRecursiveScopeControl)
        metadataContainer.addSubview(remoteRecursiveScopeControl)

        addDirExecuteCheck.isHidden = true
        metadataContainer.addSubview(addDirExecuteCheck)

        secondaryLabels.append(remoteOwnerLabel)
        remoteOwnerLabel.isHidden = true
        metadataContainer.addSubview(remoteOwnerLabel)

        remoteOwnerField.font = DesignTokens.fontSmall(12)
        remoteOwnerField.placeholderString = GotooL10n.text("fileInfo.ownership.ownerPlaceholder", defaultValue: "Name or UID")
        remoteOwnerField.setAccessibilityLabel(GotooL10n.text("fileInfo.ownership.owner", defaultValue: "Owner"))
        remoteOwnerField.onSubmit = { [weak self] _ in
            self?.applyRemoteOwnership()
        }
        remoteOwnerField.isHidden = true
        GotooAccessibilityHelpers.associateLabel(remoteOwnerLabel, with: remoteOwnerField)
        metadataContainer.addSubview(remoteOwnerField)

        secondaryLabels.append(remoteGroupLabel)
        remoteGroupLabel.isHidden = true
        metadataContainer.addSubview(remoteGroupLabel)

        remoteGroupField.font = DesignTokens.fontSmall(12)
        remoteGroupField.placeholderString = GotooL10n.text("fileInfo.ownership.groupPlaceholder", defaultValue: "Name or GID")
        remoteGroupField.setAccessibilityLabel(GotooL10n.text("fileInfo.ownership.group", defaultValue: "Group"))
        remoteGroupField.onSubmit = { [weak self] _ in
            self?.applyRemoteOwnership()
        }
        remoteGroupField.isHidden = true
        GotooAccessibilityHelpers.associateLabel(remoteGroupLabel, with: remoteGroupField)
        metadataContainer.addSubview(remoteGroupField)

        applyOwnershipEnclosedBtn.controlSize = .small
        applyOwnershipEnclosedBtn.target = self
        applyOwnershipEnclosedBtn.action = #selector(applyRemoteOwnershipToEnclosedItems)
        applyOwnershipEnclosedBtn.isHidden = true
        metadataContainer.addSubview(applyOwnershipEnclosedBtn)

        applyOwnershipBtn.controlSize = .small
        applyOwnershipBtn.target = self
        applyOwnershipBtn.action = #selector(applyRemoteOwnership)
        applyOwnershipBtn.isHidden = true
        metadataContainer.addSubview(applyOwnershipBtn)

        sectionDividers.append(div3)
        metadataContainer.addSubview(div3)

        lockedCheck.onToggle = { [weak self] checked in
            self?.applyLockState(checked)
        }
        metadataContainer.addSubview(lockedCheck)

        hideExtensionCheck.onToggle = { [weak self] checked in
            self?.applyHiddenExtension(checked)
        }
        metadataContainer.addSubview(hideExtensionCheck)

        // Extended Attributes collapsible section
        sectionDividers.append(divXattr)
        metadataContainer.addSubview(divXattr)

        xattrToggleBtn.controlSize = .small
        xattrToggleBtn.font = DesignTokens.fontSmall(11.5)
        xattrToggleBtn.symbolPointSize = 10
        xattrToggleBtn.horizontalPadding = 6
        xattrToggleBtn.verticalPadding = 2
        xattrToggleBtn.target = self
        xattrToggleBtn.action = #selector(toggleExtendedAttributesSection)
        xattrToggleBtn.setAccessibilityLabel(
            GotooL10n.text("fileInfo.xattr.title", defaultValue: "Extended Attributes")
        )
        metadataContainer.addSubview(xattrToggleBtn)

        clearQuarantineBtn.controlSize = .small
        clearQuarantineBtn.font = DesignTokens.fontSmall(11)
        clearQuarantineBtn.symbolPointSize = 10.5
        clearQuarantineBtn.horizontalPadding = 8
        clearQuarantineBtn.verticalPadding = 2
        clearQuarantineBtn.target = self
        clearQuarantineBtn.action = #selector(clearQuarantineClicked)
        clearQuarantineBtn.isHidden = true
        metadataContainer.addSubview(clearQuarantineBtn)

        xattrEmptyLabel.font = DesignTokens.fontSmall(11)
        xattrEmptyLabel.isHidden = true
        tertiaryLabels.append(xattrEmptyLabel)
        metadataContainer.addSubview(xattrEmptyLabel)

        xattrMultiSummaryLabel.font = DesignTokens.fontSmall(11)
        xattrMultiSummaryLabel.lineBreakMode = .byWordWrapping
        xattrMultiSummaryLabel.maximumNumberOfLines = 2
        xattrMultiSummaryLabel.isHidden = true
        secondaryLabels.append(xattrMultiSummaryLabel)
        metadataContainer.addSubview(xattrMultiSummaryLabel)

        xattrListCard.cornerRadius = DesignTokens.radiusControl
        xattrListCard.isHidden = true
        let nameCol = NSTableColumn(identifier: FileInfoXattrTableAdapter.nameColumnID)
        nameCol.resizingMask = .autoresizingMask
        xattrTableView.addTableColumn(nameCol)
        xattrTableView.headerView = nil
        xattrTableView.backgroundColor = .clear
        xattrTableView.intercellSpacing = NSSize(width: 0, height: 1)
        xattrTableView.allowsMultipleSelection = false
        xattrTableView.allowsEmptySelection = true
        xattrTableView.rowHeight = DesignTokens.minPointerTarget
        xattrTableView.dataSource = xattrTableAdapter
        xattrTableView.delegate = xattrTableAdapter
        GotooAccessibilityHelpers.labelTable(
            xattrTableView,
            label: GotooL10n.text("fileInfo.xattr.title", defaultValue: "Extended Attributes")
        )
        xattrTableAdapter.onSelectIndex = { [weak self] idx in
            self?.handleExtendedAttributeSelectionChanged(index: idx)
        }
        xattrListScrollView.documentView = xattrTableView
        xattrListScrollView.hasVerticalScroller = true
        xattrListScrollView.hasHorizontalScroller = false
        xattrListScrollView.autohidesScrollers = true
        xattrListScrollView.drawsBackground = false
        xattrListScrollView.borderType = .noBorder
        xattrListCard.addSubview(xattrListScrollView)
        metadataContainer.addSubview(xattrListCard)

        xattrPreviewCard.cornerRadius = DesignTokens.radiusControl
        xattrPreviewCard.isHidden = true
        xattrPreviewTextView.isEditable = false
        xattrPreviewTextView.isSelectable = true
        xattrPreviewTextView.isRichText = false
        xattrPreviewTextView.drawsBackground = false
        xattrPreviewTextView.font = DesignTokens.fontMonospace(11)
        xattrPreviewTextView.textContainerInset = NSSize(width: 6, height: 5)
        xattrPreviewTextView.isVerticallyResizable = true
        xattrPreviewTextView.isHorizontallyResizable = false
        xattrPreviewTextView.autoresizingMask = [.width]
        xattrPreviewTextView.textContainer?.widthTracksTextView = true
        xattrPreviewScrollView.documentView = xattrPreviewTextView
        xattrPreviewScrollView.hasVerticalScroller = true
        xattrPreviewScrollView.hasHorizontalScroller = false
        xattrPreviewScrollView.autohidesScrollers = true
        xattrPreviewScrollView.drawsBackground = false
        xattrPreviewScrollView.borderType = .noBorder
        xattrPreviewCard.addSubview(xattrPreviewScrollView)
        metadataContainer.addSubview(xattrPreviewCard)

        xattrCopyValueBtn.controlSize = .small
        xattrCopyValueBtn.font = DesignTokens.fontSmall(11)
        xattrCopyValueBtn.symbolPointSize = 10.5
        xattrCopyValueBtn.target = self
        xattrCopyValueBtn.action = #selector(copySelectedExtendedAttributeValue)
        xattrCopyValueBtn.isHidden = true
        metadataContainer.addSubview(xattrCopyValueBtn)

        xattrRemoveBtn.controlSize = .small
        xattrRemoveBtn.font = DesignTokens.fontSmall(11)
        xattrRemoveBtn.symbolPointSize = 10.5
        xattrRemoveBtn.target = self
        xattrRemoveBtn.action = #selector(removeSelectedExtendedAttribute)
        xattrRemoveBtn.isHidden = true
        metadataContainer.addSubview(xattrRemoveBtn)

        bodyDocView.addSubview(metadataContainer)

        // 5. Shared footer
        content.addSubview(footerDivider)

        statusHintLabel.font = DesignTokens.fontSmall(11)
        content.addSubview(statusHintLabel)

        hashBtn.target = self
        hashBtn.action = #selector(openHash)
        content.addSubview(hashBtn)

        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        closeBtn.keyEquivalent = "\r"
        content.addSubview(closeBtn)
        win.initialFirstResponder = closeBtn
    }

    private func layoutPersistentViews() {
        guard let win = window, let content = win.contentView else { return }
        let layout = UtilityWindowScaledLayout()
        let outerPad = layout.dimension(16)
        let innerPad = layout.dimension(12)
        let leftX = outerPad + innerPad
        let dividerH = DesignTokens.strokeHairline

        let footerPadBottom = layout.dimension(12)
        let footerPadTop = layout.dimension(10)
        let footerBtnH = layout.targetHeight(28)
        let footerH = footerPadBottom + footerBtnH + footerPadTop

        // Compute required width so permission chips + octal field + labels never clip or overlap.
        let roleW = layout.labelWidth(64)
        let chipGap = layout.dimension(10)
        var chipW = layout.dimension(76)
        for row in permChecks {
            for chip in row {
                chipW = max(chipW, ceil(chip.intrinsicContentSize.width))
            }
        }
        let octalW = max(layout.dimension(80), layout.targetWidth(80))
        let permRowMinW = leftX + roleW + layout.dimension(8) + chipW * 3 + chipGap * 2 + layout.dimension(12) + octalW + leftX
        let dateLabelW = max(
            layout.labelWidth(64),
            ceil(createdDateLabel.intrinsicContentSize.width),
            ceil(modifiedDateLabel.intrinsicContentSize.width)
        )
        let datePickerMinW = max(
            layout.dimension(190),
            ceil(createdDatePicker.intrinsicContentSize.width),
            ceil(modifiedDatePicker.intrinsicContentSize.width)
        )
        let dateRowMinW = leftX + dateLabelW + layout.dimension(8) + datePickerMinW + leftX
        let timestampsTitleW = max(layout.labelWidth(56), ceil(timestampsTitleLabel.intrinsicContentSize.width))
        let applyTimestampsW = max(layout.dimension(84), ceil(applyTimestampsBtn.intrinsicContentSize.width))
        let timestampsHeaderMinW = leftX + timestampsTitleW + layout.dimension(12) + applyTimestampsW + leftX
        let xattrToggleMinW = max(layout.dimension(160), ceil(xattrToggleBtn.intrinsicContentSize.width))
        let clearQuarantineMinW = max(layout.dimension(124), ceil(clearQuarantineBtn.intrinsicContentSize.width))
        let xattrHeaderMinW = leftX + xattrToggleMinW + layout.dimension(8) + clearQuarantineMinW + leftX
        let xattrActionMinW =
            leftX
            + max(layout.dimension(96), ceil(xattrCopyValueBtn.intrinsicContentSize.width))
            + layout.dimension(8)
            + max(layout.dimension(124), ceil(xattrRemoveBtn.intrinsicContentSize.width))
            + leftX
        let desiredBaseW = max(layout.dimension(472), permRowMinW, dateRowMinW, timestampsHeaderMinW, xattrHeaderMinW, xattrActionMinW)

        // Compute content height for empty / single / multi modes.
        let visibleFrame = win.screen?.visibleFrame ?? NSScreen.main?.visibleFrame

        if entries.isEmpty {
            let iconSize = layout.dimension(42)
            let titleH = layout.labelHeight(22)
            let subH = layout.labelHeight(36)
            let gap1 = layout.rowSpacing(10)
            let gap2 = layout.rowSpacing(6)
            let bodyDesiredH = max(layout.dimension(210), layout.dimension(44) + iconSize + gap1 + titleH + gap2 + subH + layout.dimension(28))
            let desiredTotal = NSSize(width: desiredBaseW, height: footerH + dividerH + bodyDesiredH)
            let clamped = layout.clampedWindowContentSize(desired: desiredTotal, visibleFrame: visibleFrame).contentSize
            resizeWindowContentIfNeeded(to: clamped)

            let W = content.bounds.width
            let H = content.bounds.height

            footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: dividerH)
            let closeW = max(layout.dimension(80), ceil(closeBtn.intrinsicContentSize.width))
            closeBtn.frame = NSRect(x: W - outerPad - closeW, y: footerPadBottom, width: closeW, height: footerBtnH)
            hashBtn.isHidden = true
            let hintH = layout.labelHeight(16)
            statusHintLabel.frame = NSRect(
                x: outerPad + 2,
                y: footerPadBottom + floor((footerBtnH - hintH) / 2),
                width: max(60, closeBtn.frame.minX - layout.dimension(12) - (outerPad + 2)),
                height: hintH
            )

            let scrollY = footerH + dividerH
            let scrollH = max(0, H - scrollY)
            bodyScrollView.frame = NSRect(x: 0, y: scrollY, width: W, height: scrollH)
            let docH = max(scrollH, bodyDesiredH)
            bodyDocView.frame = NSRect(x: 0, y: 0, width: W, height: docH)
            emptyModeContainer.frame = NSRect(x: 0, y: 0, width: W, height: docH)

            let stackH = iconSize + gap1 + titleH + gap2 + subH
            let topY = floor((docH + stackH) / 2)
            emptyIconView.frame = NSRect(x: floor((W - iconSize) / 2), y: topY - iconSize, width: iconSize, height: iconSize)
            emptyTitleLabel.frame = NSRect(x: outerPad + 8, y: emptyIconView.frame.minY - gap1 - titleH, width: W - (outerPad + 8) * 2, height: titleH)
            emptySubtitleLabel.frame = NSRect(x: outerPad + 16, y: emptyTitleLabel.frame.minY - gap2 - subH, width: W - (outerPad + 16) * 2, height: subH)
            return
        }

        let isMulti = entries.count > 1
        let sectionGap = layout.rowSpacing(12)
        let cardPadTop = layout.dimension(10)
        let cardPadBottom = layout.dimension(10)
        let infoRowGap = layout.rowSpacing(6)
        let infoTextH = layout.labelHeight(16)
        let infoBtnRowH = layout.targetHeight(24)

        // 1. Compute top header + info card height
        let iconSize = layout.dimension(48)
        let titleH = isMulti ? layout.labelHeight(22) : max(layout.targetHeight(27), ceil(nameField.intrinsicContentSize.height))
        let subH = layout.labelHeight(16)
        let headerH = max(iconSize, titleH + layout.dimension(4) + subH)
        let headerCardGap = layout.rowSpacing(12)

        let infoCardH: CGFloat
        if isMulti {
            let multiSizeRowH = canCalculateMultiRemoteSize ? infoBtnRowH : infoTextH
            infoCardH = layout.cardHeight(
                rows: [multiSizeRowH, infoBtnRowH, infoTextH],
                rowGap: infoRowGap,
                topPadding: cardPadTop,
                bottomPadding: cardPadBottom
            )
        } else {
            let current = entries[0]
            let showDims = current.isImage
            let showOwner = ownerGroupDisplayText != nil
            let showOrig = resolvedOriginalText != nil
            let singleSizeRowH = canCalculateSingleRemoteSize ? infoBtnRowH : infoTextH
            var rows: [CGFloat] = [singleSizeRowH]
            if showDims { rows.append(infoTextH) }
            if showOwner { rows.append(infoTextH) }
            if showOrig { rows.append(infoTextH) }
            rows.append(infoBtnRowH)
            infoCardH = layout.cardHeight(
                rows: rows,
                rowGap: infoRowGap,
                topPadding: cardPadTop,
                bottomPadding: cardPadBottom
            )
        }

        // 2. Compute metadata card height
        let dotSize = layout.targetHeight(24)
        let clearBtnH = layout.targetHeight(24)
        let tagRow1H = max(dotSize, clearBtnH, layout.labelHeight(16))
        let tagTokenH = layout.targetHeight(24)
        let labelH = layout.labelHeight(16)
        let timestampsHeaderH = max(layout.targetHeight(24), labelH)
        let dateRowH = max(
            layout.targetHeight(24),
            ceil(createdDatePicker.intrinsicContentSize.height),
            ceil(modifiedDatePicker.intrinsicContentSize.height)
        )
        let dateRowGap = layout.rowSpacing(6)
        let fieldRowH = max(layout.targetHeight(26), ceil(commentField.intrinsicContentSize.height))
        let popUpRowH = max(layout.targetHeight(26), ceil(openWithPopUp.intrinsicContentSize.height))
        let permHeaderH = max(layout.targetHeight(24), labelH)
        let permChipH = layout.targetHeight(24)
        let permRowGap = layout.rowSpacing(6)
        let permGridH = permChipH * 3 + permRowGap * 2
        let checkRowH = max(
            layout.targetHeight(24),
            ceil(lockedCheck.intrinsicContentSize.height),
            ceil(hideExtensionCheck.intrinsicContentSize.height)
        )
        let innerGap = layout.rowSpacing(8)
        let dividerPad = layout.rowSpacing(10)

        let resolvedW = layout.clampedWindowContentSize(
            desired: NSSize(width: desiredBaseW, height: 240),
            visibleFrame: visibleFrame
        ).contentSize.width
        let resolvedContentW = max(layout.dimension(160), resolvedW - leftX * 2)
        let hasTimestampsHint = !timestampsHintLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let timestampsHintGap = layout.rowSpacing(4)
        let timestampsHintH =
            hasTimestampsHint
            ? measuredWrappingHeight(timestampsHintLabel, width: resolvedContentW, minimumHeight: labelH)
            : 0
        let timestampsHintBlockH = hasTimestampsHint ? (timestampsHintGap + timestampsHintH) : 0
        let timestampsBlockH = timestampsHeaderH + timestampsHintBlockH + dateRowGap + dateRowH + dateRowGap + dateRowH
        let tagsBlockH = tagRow1H + innerGap + tagTokenH
        let commentBlockH = labelH + layout.rowSpacing(6) + fieldRowH
        let openWithBlockH = labelH + layout.rowSpacing(6) + popUpRowH
        let recursiveScopeRowH = layout.targetHeight(24)
        let addDirExecRowH = max(layout.targetHeight(24), ceil(addDirExecuteCheck.intrinsicContentSize.height))
        let remoteRecursiveOptionsBlockH: CGFloat =
            showRemoteRecursiveOptions
            ? (innerGap + recursiveScopeRowH + permRowGap + addDirExecRowH)
            : 0
        let ownershipInputRowH = max(layout.targetHeight(26), ceil(remoteOwnerField.intrinsicContentSize.height))
        let ownershipBtnRowH = layout.targetHeight(24)
        let remoteOwnershipBlockH: CGFloat =
            showRemoteOwnershipSection
            ? (innerGap + ownershipInputRowH + permRowGap + ownershipBtnRowH)
            : 0
        let permBlockH = permHeaderH + innerGap + permGridH + remoteRecursiveOptionsBlockH + remoteOwnershipBlockH

        let showXattrSection = isXattrSectionApplicable
        let xattrHeaderH = max(layout.targetHeight(24), labelH)
        let xattrRowH = layout.targetHeight(24)
        let xattrListH = CGFloat(min(max(xattrAttributes.count, 1), 4)) * xattrRowH + layout.dimension(6)
        let xattrPreviewH = layout.dimension(88)
        let xattrActionRowH = layout.targetHeight(24)
        let xattrSectionH: CGFloat
        if !showXattrSection {
            xattrSectionH = 0
        } else if !isXattrExpanded {
            xattrSectionH = dividerPad + dividerH + dividerPad + xattrHeaderH
        } else if isMulti {
            let multiSummaryH = measuredWrappingHeight(xattrMultiSummaryLabel, width: resolvedContentW, minimumHeight: labelH)
            xattrSectionH = dividerPad + dividerH + dividerPad + xattrHeaderH + innerGap + multiSummaryH
        } else if xattrAttributes.isEmpty {
            xattrSectionH = dividerPad + dividerH + dividerPad + xattrHeaderH + innerGap + labelH
        } else {
            xattrSectionH =
                dividerPad + dividerH + dividerPad
                + xattrHeaderH + innerGap
                + xattrListH + innerGap
                + xattrPreviewH + innerGap
                + xattrActionRowH
        }

        let metaCardH = ceil(
            cardPadTop
                + timestampsBlockH + dividerPad + dividerH + dividerPad
                + tagsBlockH + dividerPad + dividerH + dividerPad
                + commentBlockH + dividerPad + dividerH + dividerPad
                + openWithBlockH + dividerPad + dividerH + dividerPad
                + permBlockH + dividerPad + dividerH + dividerPad
                + checkRowH + xattrSectionH + cardPadBottom
        )

        let topPad = layout.dimension(14)
        let bottomPad = layout.dimension(12)
        let docDesiredH = ceil(topPad + headerH + headerCardGap + infoCardH + sectionGap + metaCardH + bottomPad)
        let desiredTotal = NSSize(width: desiredBaseW, height: footerH + dividerH + docDesiredH)
        let clamped = layout.clampedWindowContentSize(desired: desiredTotal, visibleFrame: visibleFrame).contentSize
        resizeWindowContentIfNeeded(to: clamped)

        let W = content.bounds.width
        let H = content.bounds.height

        // Shared footer
        footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: dividerH)
        let closeW = max(layout.dimension(80), ceil(closeBtn.intrinsicContentSize.width))
        closeBtn.frame = NSRect(x: W - outerPad - closeW, y: footerPadBottom, width: closeW, height: footerBtnH)

        if isMulti {
            hashBtn.isHidden = true
            let hintH = layout.labelHeight(16)
            statusHintLabel.frame = NSRect(
                x: outerPad + 2,
                y: footerPadBottom + floor((footerBtnH - hintH) / 2),
                width: max(60, closeBtn.frame.minX - layout.dimension(12) - (outerPad + 2)),
                height: hintH
            )
        } else {
            hashBtn.isHidden = false
            let hashW = max(layout.dimension(96), ceil(hashBtn.intrinsicContentSize.width))
            hashBtn.frame = NSRect(x: closeBtn.frame.minX - layout.dimension(10) - hashW, y: footerPadBottom, width: hashW, height: footerBtnH)
            let hintH = layout.labelHeight(16)
            statusHintLabel.frame = NSRect(
                x: outerPad + 2,
                y: footerPadBottom + floor((footerBtnH - hintH) / 2),
                width: max(60, hashBtn.frame.minX - layout.dimension(12) - (outerPad + 2)),
                height: hintH
            )
        }

        // Scrollable document container
        let scrollY = footerH + dividerH
        let scrollH = max(0, H - scrollY)
        bodyScrollView.frame = NSRect(x: 0, y: scrollY, width: W, height: scrollH)
        let docH = max(scrollH, docDesiredH)
        bodyDocView.frame = NSRect(x: 0, y: 0, width: W, height: docH)

        let topSectionH = topPad + headerH + headerCardGap + infoCardH
        let cardBottomY = docH - topSectionH

        if isMulti {
            multiModeContainer.frame = NSRect(x: 0, y: cardBottomY, width: W, height: topSectionH)
            let headerY = infoCardH + headerCardGap
            let iconX = outerPad + 4
            let textX = iconX + iconSize + layout.dimension(10)
            multiIconView.frame = NSRect(x: iconX, y: headerY + floor((headerH - iconSize) / 2), width: iconSize, height: iconSize)
            multiTitleLabel.frame = NSRect(x: textX, y: headerY + subH + layout.dimension(4), width: W - textX - outerPad, height: titleH)
            multiSubtitleLabel.frame = NSRect(x: textX, y: headerY, width: W - textX - outerPad, height: subH)

            multiInfoCard.frame = NSRect(x: outerPad, y: 0, width: W - outerPad * 2, height: infoCardH)
            let cardW = multiInfoCard.bounds.width
            let keyW = layout.labelWidth(48)
            let valX = innerPad + keyW + layout.dimension(6)
            var rowTop = infoCardH - cardPadTop

            if canCalculateMultiRemoteSize {
                let calcW = max(layout.targetWidth(64), ceil(multiCalcRemoteSizeBtn.intrinsicContentSize.width))
                let sizeRowBottom = rowTop - infoBtnRowH
                let sizeLabelY = sizeRowBottom + floor((infoBtnRowH - infoTextH) / 2)
                multiSizeKeyLabel.frame = NSRect(x: innerPad, y: sizeLabelY, width: keyW, height: infoTextH)
                multiCalcRemoteSizeBtn.frame = NSRect(x: cardW - innerPad - calcW, y: sizeRowBottom, width: calcW, height: infoBtnRowH)
                multiSizeValLabel.frame = NSRect(
                    x: valX,
                    y: sizeLabelY,
                    width: max(60, multiCalcRemoteSizeBtn.frame.minX - layout.dimension(8) - valX),
                    height: infoTextH
                )
                rowTop = sizeRowBottom - infoRowGap
            } else {
                multiSizeKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
                multiSizeValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
                rowTop -= infoTextH + infoRowGap
            }

            let copyAllW = max(layout.targetWidth(70), ceil(copyAllBtn.intrinsicContentSize.width))
            let pathRowBottom = rowTop - infoBtnRowH
            let pathLabelY = pathRowBottom + floor((infoBtnRowH - infoTextH) / 2)
            multiPathKeyLabel.frame = NSRect(x: innerPad, y: pathLabelY, width: keyW, height: infoTextH)
            copyAllBtn.frame = NSRect(x: cardW - innerPad - copyAllW, y: pathRowBottom, width: copyAllW, height: infoBtnRowH)
            multiPathValLabel.frame = NSRect(x: valX, y: pathLabelY, width: max(60, copyAllBtn.frame.minX - layout.dimension(8) - valX), height: infoTextH)
            rowTop = pathRowBottom - infoRowGap

            multiKindKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
            multiKindValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
        } else {
            let current = entries[0]
            let showDims = current.isImage
            let showOwner = ownerGroupDisplayText != nil
            let showOrig = resolvedOriginalText != nil

            singleModeContainer.frame = NSRect(x: 0, y: cardBottomY, width: W, height: topSectionH)
            let headerY = infoCardH + headerCardGap
            let iconX = outerPad + 4
            let textX = iconX + iconSize + layout.dimension(10)
            singleIconView.frame = NSRect(x: iconX, y: headerY + floor((headerH - iconSize) / 2), width: iconSize, height: iconSize)
            nameField.frame = NSRect(x: textX, y: headerY + subH + layout.dimension(4), width: W - textX - outerPad, height: titleH)
            singleSubtitleLabel.frame = NSRect(x: textX, y: headerY, width: W - textX - outerPad, height: subH)

            infoCard.frame = NSRect(x: outerPad, y: 0, width: W - outerPad * 2, height: infoCardH)
            let cardW = infoCard.bounds.width
            let keyW = layout.labelWidth(46)
            let valX = innerPad + keyW + layout.dimension(6)
            var rowTop = infoCardH - cardPadTop

            if canCalculateSingleRemoteSize {
                let calcW = max(layout.targetWidth(64), ceil(singleCalcRemoteSizeBtn.intrinsicContentSize.width))
                let sizeRowBottom = rowTop - infoBtnRowH
                let sizeLabelY = sizeRowBottom + floor((infoBtnRowH - infoTextH) / 2)
                singleSizeKeyLabel.frame = NSRect(x: innerPad, y: sizeLabelY, width: keyW, height: infoTextH)
                singleCalcRemoteSizeBtn.frame = NSRect(x: cardW - innerPad - calcW, y: sizeRowBottom, width: calcW, height: infoBtnRowH)
                sizeValLabel.frame = NSRect(
                    x: valX,
                    y: sizeLabelY,
                    width: max(60, singleCalcRemoteSizeBtn.frame.minX - layout.dimension(8) - valX),
                    height: infoTextH
                )
                rowTop = sizeRowBottom - infoRowGap
            } else {
                singleSizeKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
                sizeValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
                rowTop -= infoTextH + infoRowGap
            }

            singleDimsKeyLabel.isHidden = !showDims
            dimsValLabel.isHidden = !showDims
            singleDimsKeyLabel.stringValue = showDims ? GotooL10n.text("fileInfo.label.dimensions", defaultValue: "Dimensions") : ""
            if showDims {
                singleDimsKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
                dimsValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
                rowTop -= infoTextH + infoRowGap
            }

            singleOwnerGroupKeyLabel.isHidden = !showOwner
            ownerGroupValLabel.isHidden = !showOwner
            singleOwnerGroupKeyLabel.stringValue = showOwner ? GotooL10n.text("fileInfo.ownerGroup", defaultValue: "Owner") : ""
            if showOwner {
                singleOwnerGroupKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
                ownerGroupValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
                rowTop -= infoTextH + infoRowGap
            }

            singleOrigKeyLabel.isHidden = !showOrig
            origValLabel.isHidden = !showOrig
            singleOrigKeyLabel.stringValue = showOrig ? GotooL10n.text("fileInfo.label.original", defaultValue: "Original") : ""
            if showOrig {
                singleOrigKeyLabel.frame = NSRect(x: innerPad, y: rowTop - infoTextH, width: keyW, height: infoTextH)
                origValLabel.frame = NSRect(x: valX, y: rowTop - infoTextH, width: max(60, cardW - valX - innerPad), height: infoTextH)
                rowTop -= infoTextH + infoRowGap
            }

            let copyPathW = max(layout.targetWidth(54), ceil(copyPathBtn.intrinsicContentSize.width))
            let pathRowBottom = rowTop - infoBtnRowH
            let pathLabelY = pathRowBottom + floor((infoBtnRowH - infoTextH) / 2)
            singlePathKeyLabel.frame = NSRect(x: innerPad, y: pathLabelY, width: keyW, height: infoTextH)
            copyPathBtn.frame = NSRect(x: cardW - innerPad - copyPathW, y: pathRowBottom, width: copyPathW, height: infoBtnRowH)
            pathValLabel.frame = NSRect(x: valX, y: pathLabelY, width: max(60, copyPathBtn.frame.minX - layout.dimension(8) - valX), height: infoTextH)
        }

        // Metadata container layout
        let metaContainerH = cardBottomY
        metadataContainer.frame = NSRect(x: 0, y: 0, width: W, height: max(0, metaContainerH))

        let metaCardTop = max(metaCardH + bottomPad, metaContainerH - sectionGap)
        let metaCardBottom = max(bottomPad, metaCardTop - metaCardH)
        metaCard.frame = NSRect(x: outerPad, y: metaCardBottom, width: W - outerPad * 2, height: metaCardH)

        var y = metaCardTop - cardPadTop
        let contentW = W - leftX * 2

        // Timestamps section
        y -= timestampsHeaderH
        let applyTimestampsH = layout.targetHeight(24)
        applyTimestampsBtn.frame = NSRect(
            x: W - leftX - applyTimestampsW,
            y: y + floor((timestampsHeaderH - applyTimestampsH) / 2),
            width: applyTimestampsW,
            height: applyTimestampsH
        )
        let maxTimestampsTitleW = max(0, applyTimestampsBtn.frame.minX - layout.dimension(8) - leftX)
        timestampsTitleLabel.frame = NSRect(
            x: leftX,
            y: y + floor((timestampsHeaderH - labelH) / 2),
            width: min(timestampsTitleW, maxTimestampsTitleW),
            height: labelH
        )
        if hasTimestampsHint {
            timestampsHintLabel.isHidden = false
            timestampsHintLabel.preferredMaxLayoutWidth = contentW
            y -= timestampsHintGap + timestampsHintH
            timestampsHintLabel.frame = NSRect(
                x: leftX,
                y: y,
                width: contentW,
                height: timestampsHintH
            )
        } else {
            timestampsHintLabel.isHidden = true
            timestampsHintLabel.frame = .zero
        }

        let pickerX = leftX + dateLabelW + layout.dimension(8)
        let pickerW = max(layout.dimension(160), W - leftX - pickerX)

        y -= dateRowGap + dateRowH
        createdDateLabel.frame = NSRect(
            x: leftX,
            y: y + floor((dateRowH - labelH) / 2),
            width: dateLabelW,
            height: labelH
        )
        createdDatePicker.frame = NSRect(x: pickerX, y: y, width: pickerW, height: dateRowH)

        y -= dateRowGap + dateRowH
        modifiedDateLabel.frame = NSRect(
            x: leftX,
            y: y + floor((dateRowH - labelH) / 2),
            width: dateLabelW,
            height: labelH
        )
        modifiedDatePicker.frame = NSRect(x: pickerX, y: y, width: pickerW, height: dateRowH)

        y -= dividerPad + dividerH
        divTimestamps.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
        y -= dividerPad

        // Finder tags section
        y -= tagRow1H
        let tagTitleW = layout.labelWidth(isMulti ? 58 : 44)
        let tagStartX = leftX + tagTitleW + layout.dimension(4)
        tagTitleLabel.stringValue =
            isMulti
            ? GotooL10n.text("fileInfo.section.batch_tags", defaultValue: "Batch Tags")
            : GotooL10n.text("fileInfo.section.tags", defaultValue: "Tags")
        GotooAccessibilityHelpers.associateLabel(tagTitleLabel, with: tagTokenField)
        tagTitleLabel.frame = NSRect(x: leftX, y: y + floor((tagRow1H - labelH) / 2), width: tagTitleW, height: labelH)

        var tx = tagStartX
        let dotGap = layout.dimension(2)
        for pair in tagDotButtons {
            let tip =
                isMulti
                ? GotooL10n.format("fileInfo.tag.batch_tooltip", defaultValue: "Batch tag as “%@”", pair.name)
                : GotooL10n.format("fileInfo.tag.tooltip", defaultValue: "Tag as “%@”", pair.name)
            pair.button.toolTip = tip
            pair.button.setAccessibilityLabel(tip)
            pair.button.frame = NSRect(x: tx, y: y + floor((tagRow1H - dotSize) / 2), width: dotSize, height: dotSize)
            tx += dotSize + dotGap
        }
        let clearW = max(layout.dimension(76), ceil(clearTagBtn.intrinsicContentSize.width))
        clearTagBtn.frame = NSRect(x: W - leftX - clearW, y: y + floor((tagRow1H - clearBtnH) / 2), width: clearW, height: clearBtnH)

        y -= innerGap + tagTokenH
        tagTokenField.frame = NSRect(x: tagStartX, y: y, width: max(80, W - tagStartX - leftX), height: tagTokenH)

        y -= dividerPad + dividerH
        div1.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
        y -= dividerPad

        // Finder comment section
        y -= labelH
        cmtTitleLabel.frame = NSRect(x: leftX, y: y, width: contentW, height: labelH)
        y -= layout.rowSpacing(6) + fieldRowH
        let saveCommentW = max(layout.dimension(76), ceil(saveCommentBtn.intrinsicContentSize.width))
        let saveBtnH = layout.targetHeight(24)
        saveCommentBtn.frame = NSRect(x: W - leftX - saveCommentW, y: y + floor((fieldRowH - saveBtnH) / 2), width: saveCommentW, height: saveBtnH)
        commentField.frame = NSRect(x: leftX, y: y, width: max(80, saveCommentBtn.frame.minX - layout.dimension(8) - leftX), height: fieldRowH)

        y -= dividerPad + dividerH
        div2.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
        y -= dividerPad

        // Open With section
        y -= labelH
        openWithTitleLabel.frame = NSRect(x: leftX, y: y, width: contentW, height: labelH)
        y -= layout.rowSpacing(6) + popUpRowH
        let changeAllW = max(layout.dimension(76), ceil(changeAllBtn.intrinsicContentSize.width))
        let changeBtnH = layout.targetHeight(24)
        changeAllBtn.frame = NSRect(x: W - leftX - changeAllW, y: y + floor((popUpRowH - changeBtnH) / 2), width: changeAllW, height: changeBtnH)
        openWithPopUp.frame = NSRect(x: leftX, y: y, width: max(80, changeAllBtn.frame.minX - layout.dimension(8) - leftX), height: popUpRowH)

        y -= dividerPad + dividerH
        divOpenWith.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
        y -= dividerPad

        // POSIX permissions section
        y -= permHeaderH
        let permTitleW = layout.labelWidth(56)
        let applyPermW = max(layout.dimension(76), ceil(applyPermBtn.intrinsicContentSize.width))
        let applyEnclosedW = max(layout.dimension(136), ceil(applyEnclosedBtn.intrinsicContentSize.width))
        let permBtnH = layout.targetHeight(24)
        applyPermBtn.frame = NSRect(x: W - leftX - applyPermW, y: y + floor((permHeaderH - permBtnH) / 2), width: applyPermW, height: permBtnH)
        applyEnclosedBtn.frame = NSRect(
            x: applyPermBtn.frame.minX - layout.dimension(6) - applyEnclosedW,
            y: y + floor((permHeaderH - permBtnH) / 2),
            width: applyEnclosedW,
            height: permBtnH
        )
        permTitleLabel.frame = NSRect(x: leftX, y: y + floor((permHeaderH - labelH) / 2), width: permTitleW, height: labelH)
        let permCodeX = permTitleLabel.frame.maxX + layout.dimension(4)
        permCodeLabel.frame = NSRect(
            x: permCodeX,
            y: y + floor((permHeaderH - labelH) / 2),
            width: max(40, applyEnclosedBtn.frame.minX - layout.dimension(6) - permCodeX),
            height: labelH
        )

        y -= innerGap + permGridH
        let chipsStartX = leftX + roleW + layout.dimension(8)
        for rIdx in 0..<permRoleLabels.count {
            let rowY = y + CGFloat(2 - rIdx) * (permChipH + permRowGap)
            permRoleLabels[rIdx].frame = NSRect(
                x: leftX,
                y: rowY + floor((permChipH - labelH) / 2),
                width: roleW,
                height: labelH
            )
            if permChecks.indices.contains(rIdx) {
                for bIdx in 0..<permChecks[rIdx].count {
                    let cx = chipsStartX + CGFloat(bIdx) * (chipW + chipGap)
                    permChecks[rIdx][bIdx].frame = NSRect(x: cx, y: rowY, width: chipW, height: permChipH)
                }
            }
        }

        let octalX = W - leftX - octalW
        let octalFieldH = layout.targetHeight(24)
        let octalFieldY = y + floor((permGridH - (labelH + layout.rowSpacing(4) + octalFieldH)) / 2)
        permOctalField.frame = NSRect(x: octalX, y: octalFieldY, width: octalW, height: octalFieldH)
        octalLabel.frame = NSRect(x: octalX, y: permOctalField.frame.maxY + layout.rowSpacing(4), width: octalW, height: labelH)

        remoteRecursiveScopeLabel.isHidden = !showRemoteRecursiveOptions
        remoteRecursiveScopeControl.isHidden = !showRemoteRecursiveOptions
        addDirExecuteCheck.isHidden = !showRemoteRecursiveOptions
        if showRemoteRecursiveOptions {
            y -= innerGap + recursiveScopeRowH
            let scopeLabelW = layout.labelWidth(56)
            remoteRecursiveScopeLabel.frame = NSRect(x: leftX, y: y, width: scopeLabelW, height: recursiveScopeRowH)
            let scopeControlX = remoteRecursiveScopeLabel.frame.maxX + layout.dimension(8)
            let scopeControlW = max(layout.dimension(180), W - leftX - scopeControlX)
            remoteRecursiveScopeControl.frame = NSRect(x: scopeControlX, y: y, width: scopeControlW, height: recursiveScopeRowH)

            y -= permRowGap + addDirExecRowH
            let addDirExecW = min(contentW, max(layout.dimension(180), ceil(addDirExecuteCheck.intrinsicContentSize.width)))
            addDirExecuteCheck.frame = NSRect(x: leftX, y: y, width: addDirExecW, height: addDirExecRowH)
        } else {
            remoteRecursiveScopeLabel.frame = .zero
            remoteRecursiveScopeControl.frame = .zero
            addDirExecuteCheck.frame = .zero
        }

        remoteOwnerLabel.isHidden = !showRemoteOwnershipSection
        remoteOwnerField.isHidden = !showRemoteOwnershipSection
        remoteGroupLabel.isHidden = !showRemoteOwnershipSection
        remoteGroupField.isHidden = !showRemoteOwnershipSection
        applyOwnershipBtn.isHidden = !showRemoteOwnershipSection
        applyOwnershipEnclosedBtn.isHidden = !(showRemoteOwnershipSection && canApplyRemoteOwnershipEnclosed)
        if showRemoteOwnershipSection {
            y -= innerGap + ownershipInputRowH
            let ownerLabelW = layout.labelWidth(48)
            let groupLabelW = layout.labelWidth(48)
            let colGap = layout.dimension(10)
            let fieldLabelGap = layout.dimension(6)
            let totalFieldsW = max(layout.dimension(120), contentW - ownerLabelW - groupLabelW - colGap - fieldLabelGap * 2)
            let eachFieldW = floor(totalFieldsW / 2)

            remoteOwnerLabel.frame = NSRect(x: leftX, y: y, width: ownerLabelW, height: ownershipInputRowH)
            let ownerFieldX = remoteOwnerLabel.frame.maxX + fieldLabelGap
            remoteOwnerField.frame = NSRect(x: ownerFieldX, y: y, width: eachFieldW, height: ownershipInputRowH)

            let groupLabelX = remoteOwnerField.frame.maxX + colGap
            remoteGroupLabel.frame = NSRect(x: groupLabelX, y: y, width: groupLabelW, height: ownershipInputRowH)
            let groupFieldX = remoteGroupLabel.frame.maxX + fieldLabelGap
            let groupFieldW = max(layout.dimension(60), W - leftX - groupFieldX)
            remoteGroupField.frame = NSRect(x: groupFieldX, y: y, width: groupFieldW, height: ownershipInputRowH)

            y -= permRowGap + ownershipBtnRowH
            let applyOwnW = max(layout.dimension(96), ceil(applyOwnershipBtn.intrinsicContentSize.width))
            applyOwnershipBtn.frame = NSRect(x: W - leftX - applyOwnW, y: y, width: applyOwnW, height: ownershipBtnRowH)
            if !applyOwnershipEnclosedBtn.isHidden {
                let applyOwnEncW = max(layout.dimension(148), ceil(applyOwnershipEnclosedBtn.intrinsicContentSize.width))
                applyOwnershipEnclosedBtn.frame = NSRect(
                    x: applyOwnershipBtn.frame.minX - layout.dimension(6) - applyOwnEncW,
                    y: y,
                    width: applyOwnEncW,
                    height: ownershipBtnRowH
                )
            } else {
                applyOwnershipEnclosedBtn.frame = .zero
            }
        } else {
            remoteOwnerLabel.frame = .zero
            remoteOwnerField.frame = .zero
            remoteGroupLabel.frame = .zero
            remoteGroupField.frame = .zero
            applyOwnershipBtn.frame = .zero
            applyOwnershipEnclosedBtn.frame = .zero
        }

        y -= dividerPad + dividerH
        div3.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
        y -= dividerPad + checkRowH

        let lockedW = max(layout.dimension(224), ceil(lockedCheck.intrinsicContentSize.width))
        let maxLockedW = max(layout.dimension(140), contentW - layout.dimension(120))
        let resolvedLockedW = min(lockedW, maxLockedW)
        lockedCheck.frame = NSRect(x: leftX, y: y, width: resolvedLockedW, height: checkRowH)
        let hideX = lockedCheck.frame.maxX + layout.dimension(8)
        hideExtensionCheck.frame = NSRect(x: hideX, y: y, width: max(layout.dimension(100), W - leftX - hideX), height: checkRowH)

        // Extended Attributes collapsible section
        if showXattrSection {
            divXattr.isHidden = false
            xattrToggleBtn.isHidden = false
            y -= dividerPad + dividerH
            divXattr.frame = NSRect(x: leftX, y: y, width: contentW, height: dividerH)
            y -= dividerPad + xattrHeaderH

            let showClearQuarantine = xattrQuarantinedItemCount > 0
            clearQuarantineBtn.isHidden = !showClearQuarantine
            let clearQW = showClearQuarantine ? max(layout.dimension(124), ceil(clearQuarantineBtn.intrinsicContentSize.width)) : 0
            if showClearQuarantine {
                clearQuarantineBtn.frame = NSRect(
                    x: W - leftX - clearQW,
                    y: y,
                    width: clearQW,
                    height: xattrHeaderH
                )
            } else {
                clearQuarantineBtn.frame = .zero
            }

            let toggleMaxW =
                showClearQuarantine
                ? max(layout.dimension(120), clearQuarantineBtn.frame.minX - layout.dimension(8) - leftX)
                : contentW
            let toggleW = min(max(layout.dimension(150), ceil(xattrToggleBtn.intrinsicContentSize.width)), toggleMaxW)
            xattrToggleBtn.frame = NSRect(x: leftX, y: y, width: toggleW, height: xattrHeaderH)

            if isXattrExpanded {
                if isMulti {
                    xattrEmptyLabel.isHidden = true
                    xattrListCard.isHidden = true
                    xattrPreviewCard.isHidden = true
                    xattrCopyValueBtn.isHidden = true
                    xattrRemoveBtn.isHidden = true
                    xattrMultiSummaryLabel.isHidden = false
                    let multiSummaryH = measuredWrappingHeight(xattrMultiSummaryLabel, width: contentW, minimumHeight: labelH)
                    y -= innerGap + multiSummaryH
                    xattrMultiSummaryLabel.frame = NSRect(x: leftX, y: y, width: contentW, height: multiSummaryH)
                } else if xattrAttributes.isEmpty {
                    xattrMultiSummaryLabel.isHidden = true
                    xattrListCard.isHidden = true
                    xattrPreviewCard.isHidden = true
                    xattrCopyValueBtn.isHidden = true
                    xattrRemoveBtn.isHidden = true
                    xattrEmptyLabel.isHidden = false
                    y -= innerGap + labelH
                    xattrEmptyLabel.frame = NSRect(x: leftX, y: y, width: contentW, height: labelH)
                } else {
                    xattrMultiSummaryLabel.isHidden = true
                    xattrEmptyLabel.isHidden = true
                    xattrListCard.isHidden = false
                    xattrPreviewCard.isHidden = false
                    xattrCopyValueBtn.isHidden = false
                    xattrRemoveBtn.isHidden = false

                    y -= innerGap + xattrListH
                    xattrListCard.frame = NSRect(x: leftX, y: y, width: contentW, height: xattrListH)
                    xattrListScrollView.frame = xattrListCard.bounds.insetBy(dx: 2, dy: 2)
                    xattrTableView.rowHeight = xattrRowH
                    if let col = xattrTableView.tableColumns.first {
                        col.width = max(120, xattrListScrollView.contentSize.width)
                    }

                    y -= innerGap + xattrPreviewH
                    xattrPreviewCard.frame = NSRect(x: leftX, y: y, width: contentW, height: xattrPreviewH)
                    xattrPreviewScrollView.frame = xattrPreviewCard.bounds.insetBy(dx: 2, dy: 2)
                    xattrPreviewTextView.frame.size.width = max(120, xattrPreviewScrollView.contentSize.width)

                    y -= innerGap + xattrActionRowH
                    let removeW = max(layout.dimension(124), ceil(xattrRemoveBtn.intrinsicContentSize.width))
                    let copyW = max(layout.dimension(96), ceil(xattrCopyValueBtn.intrinsicContentSize.width))
                    xattrRemoveBtn.frame = NSRect(x: W - leftX - removeW, y: y, width: removeW, height: xattrActionRowH)
                    xattrCopyValueBtn.frame = NSRect(
                        x: max(leftX, xattrRemoveBtn.frame.minX - layout.dimension(8) - copyW),
                        y: y,
                        width: copyW,
                        height: xattrActionRowH
                    )
                }
            } else {
                xattrEmptyLabel.isHidden = true
                xattrMultiSummaryLabel.isHidden = true
                xattrListCard.isHidden = true
                xattrPreviewCard.isHidden = true
                xattrCopyValueBtn.isHidden = true
                xattrRemoveBtn.isHidden = true
            }
        } else {
            divXattr.isHidden = true
            xattrToggleBtn.isHidden = true
            clearQuarantineBtn.isHidden = true
            xattrEmptyLabel.isHidden = true
            xattrMultiSummaryLabel.isHidden = true
            xattrListCard.isHidden = true
            xattrPreviewCard.isHidden = true
            xattrCopyValueBtn.isHidden = true
            xattrRemoveBtn.isHidden = true
        }
    }

    private func resizeWindowContentIfNeeded(to size: NSSize) {
        guard let win = window else { return }
        let oldFrame = win.frame
        let targetSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        if abs(oldFrame.size.width - targetSize.width) > 0.5 || abs(oldFrame.size.height - targetSize.height) > 0.5 {
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - targetSize.height)
            win.setFrame(NSRect(origin: newOrigin, size: targetSize), display: false)
        }
    }

    private func measuredWrappingHeight(_ label: NSTextField, width: CGFloat, minimumHeight: CGFloat) -> CGFloat {
        let clampedW = max(1, width)
        label.preferredMaxLayoutWidth = clampedW
        let measured = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: clampedW, height: .greatestFiniteMagnitude)).height ?? 0
        return max(minimumHeight, ceil(measured))
    }

    private func updateUIForCurrentEntries() {
        setStatusHint("", severity: .info, announce: false)
        openWithAppURLs = []
        openWithAppDisplayNames = []
        selectedOpenWithAppURL = nil
        cachedCommonContentTypeIdentifier = nil
        hasMixedOpenWithOption = false

        if entries.isEmpty {
            emptyModeContainer.isHidden = false
            singleModeContainer.isHidden = true
            multiModeContainer.isHidden = true
            metadataContainer.isHidden = true

            sizeValLabel.stringValue = "—"
            multiSizeValLabel.stringValue = "—"
            singleCalcRemoteSizeBtn.isHidden = true
            multiCalcRemoteSizeBtn.isHidden = true
            dimsValLabel.stringValue = "—"
            origValLabel.stringValue = ""
            ownerGroupValLabel.stringValue = ""
            pathValLabel.stringValue = ""
            multiPathValLabel.stringValue = ""
            multiKindValLabel.stringValue = ""

            hasMixedCreationDates = false
            hasMixedModificationDates = false
            didEditCreationDate = false
            didEditModificationDate = false
            loadedCreationDate = nil
            loadedModificationDate = nil
            timestampsHintLabel.stringValue = ""
            timestampsHintLabel.isHidden = true
            syncTimestampsPickerAccessibility(showMixedCreated: false, showMixedModified: false)
            createdDatePicker.isEnabled = false
            modifiedDatePicker.isEnabled = false
            applyTimestampsBtn.isEnabled = false

            commentField.stringValue = ""
            commentField.isEnabled = false
            saveCommentBtn.isEnabled = false
            openWithPopUp.setItems([GotooL10n.text("fileInfo.openWith.not_applicable", defaultValue: "Not Applicable")], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
            permOctalField.stringValue = ""
            permOctalField.isEnabled = false
            permOctalField.isEditable = false
            permCodeLabel.stringValue = "—"
            applyPermBtn.isEnabled = false
            applyEnclosedBtn.isEnabled = false
            showRemoteRecursiveOptions = false
            showRemoteOwnershipSection = false
            canApplyRemoteOwnershipEnclosed = false
            remoteRecursiveScopeControl.isEnabled = false
            addDirExecuteCheck.isEnabled = false
            remoteOwnerField.stringValue = ""
            remoteOwnerField.isEnabled = false
            remoteOwnerField.isEditable = false
            remoteGroupField.stringValue = ""
            remoteGroupField.isEnabled = false
            remoteGroupField.isEditable = false
            applyOwnershipBtn.isEnabled = false
            applyOwnershipEnclosedBtn.isEnabled = false
            setPermissionChipsEnabled(false)
            lockedCheck.isChecked = false
            lockedCheck.isEnabled = false
            hideExtensionCheck.isChecked = false
            hideExtensionCheck.isEnabled = false
            tagTokenField.setTags([])
            tagTokenField.isEnabled = false
            clearTagBtn.isEnabled = false
            for pair in tagDotButtons {
                pair.button.isEnabled = false
                pair.button.tagSelectionState = .off
            }

            layoutPersistentViews()
            applyTheme()
            rebuildKeyViewLoop()
            return
        }

        emptyModeContainer.isHidden = true
        metadataContainer.isHidden = false

        if entries.count > 1 {
            singleModeContainer.isHidden = true
            multiModeContainer.isHidden = false
            updateImmediateMultiHeaderAndInfo()
        } else {
            singleModeContainer.isHidden = false
            multiModeContainer.isHidden = true
            updateImmediateSingleHeaderAndInfo()
        }

        syncRemoteSizeButtonsState()
        updateImmediateMetadataControls()
        layoutPersistentViews()
        applyTheme()
        rebuildKeyViewLoop()
        scheduleBackgroundLoads(debounced: isInspectorMode)
    }

    private func updateImmediateSingleHeaderAndInfo() {
        guard let current = entries.first else { return }
        let isLocalEditable = !current.isRemote && !current.isArchiveMember && current.url.isFileURL

        singleIconView.image = ThumbnailService.shared.immediateIcon(for: current, size: 48)
        nameField.stringValue = current.name
        nameField.isEditable = isLocalEditable
        singleSubtitleLabel.stringValue = "\(current.localizedKind) · \(current.formattedSize)"

        let sizeText: String
        if current.isDirectory {
            sizeText =
                current.isRemote
                ? "—"
                : GotooL10n.text("fileInfo.size.calculating_folder", defaultValue: "Calculating folder size…")
        } else if (current.fileSize ?? 0) < 1000 {
            sizeText = current.formattedSize
        } else {
            sizeText = GotooL10n.format(
                "fileInfo.size.with_bytes",
                defaultValue: "%@ (%lld bytes)",
                current.formattedSize,
                current.fileSize ?? 0
            )
        }
        sizeValLabel.stringValue = sizeText
        dimsValLabel.stringValue = "—"
        ownerGroupValLabel.stringValue = ownerGroupDisplayText ?? ""
        origValLabel.stringValue = resolvedOriginalText ?? ""
        pathValLabel.stringValue = current.url.path
        hashBtn.isEnabled = !current.isDirectory && isLocalEditable
    }

    private func updateImmediateMultiHeaderAndInfo() {
        multiTitleLabel.stringValue = GotooL10n.format(
            "fileInfo.multi.selected_count",
            defaultValue: "%lld items selected",
            Int64(entries.count)
        )
        let dirCount = entries.filter { $0.isDirectory && !$0.isPackage }.count
        let fileCount = entries.count - dirCount
        multiSubtitleLabel.stringValue = GotooL10n.format(
            "fileInfo.multi.folder_file_summary",
            defaultValue: "%lld folders · %lld files",
            Int64(dirCount),
            Int64(fileCount)
        )

        let hasDir = entries.contains { $0.isDirectory && !$0.isRemote }
        let immediateFileBytes = entries.compactMap { (!$0.isDirectory) ? $0.fileSize : nil }.reduce(0, +)
        let initialSizeText =
            hasDir
            ? GotooL10n.text("fileInfo.size.calculating_total", defaultValue: "Calculating total size…")
            : GotooL10n.format(
                "fileInfo.size.with_bytes",
                defaultValue: "%@ (%lld bytes)",
                FileSizeFormatter.formatSystem(immediateFileBytes),
                immediateFileBytes
            )
        multiSizeValLabel.stringValue = initialSizeText

        let parents = Set(entries.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        multiPathValLabel.stringValue =
            parents.count == 1
            ? (parents.first ?? "—")
            : GotooL10n.format("fileInfo.multi.multiple_locations", defaultValue: "Multiple locations (%lld folders)", Int64(parents.count))

        let kindSet = Set(entries.map(\.localizedKind))
        multiKindValLabel.stringValue =
            kindSet.count == 1
            ? (kindSet.first ?? GotooL10n.text("fileInfo.kind.item", defaultValue: "Item"))
            : GotooL10n.format("fileInfo.multi.kind_count", defaultValue: "%lld kinds", Int64(kindSet.count))
    }

    private func permissionCapabilities(
        localTargets: [FileEntry],
        remoteTargets: [FileEntry]
    ) -> (isLocalEditable: Bool, isRemoteEditable: Bool, canEdit: Bool, canApplyEnclosed: Bool, canEditOwnership: Bool) {
        let isLocalPermissionEditable = !localTargets.isEmpty && remoteTargets.isEmpty
        let isRemotePermissionEditable: Bool
        let supportsRemoteRecursive: Bool
        let supportsOwnership: Bool
        if entries.count == 1, let single = entries.first {
            let remoteScheme = single.url.scheme?.lowercased() ?? ""
            isRemotePermissionEditable =
                single.isRemote
                && !single.isArchiveMember
                && (remotePermissionContext != nil || remoteScheme == "sftp" || remoteScheme == "ssh" || remoteScheme == "ftp" || remoteScheme == "ftps")
            supportsRemoteRecursive =
                remotePermissionContext?.supportsRecursiveChmod
                ?? (remoteScheme == "sftp" || remoteScheme == "ssh" || remoteScheme == "ftp" || remoteScheme == "ftps")
            supportsOwnership =
                remotePermissionContext?.supportsOwnershipChange == true
                && remotePermissionContext?.onApplyOwnership != nil
                && remotePermissionContext?.serverKind != .ftp
        } else {
            isRemotePermissionEditable = !remoteTargets.isEmpty && remoteTargets.count == entries.count && remotePermissionContext != nil
            supportsRemoteRecursive = remotePermissionContext?.supportsRecursiveChmod == true
            supportsOwnership =
                isRemotePermissionEditable
                && remotePermissionContext?.supportsOwnershipChange == true
                && remotePermissionContext?.onApplyOwnership != nil
                && remotePermissionContext?.serverKind != .ftp
        }
        let canEditPermissions = isLocalPermissionEditable || isRemotePermissionEditable
        let canApplyEnclosed =
            (isLocalPermissionEditable && localTargets.contains(where: { $0.isEffectiveFolder }))
            || (isRemotePermissionEditable && supportsRemoteRecursive && remoteTargets.contains(where: { $0.isEffectiveFolder && !$0.isSymlink }))
        return (isLocalPermissionEditable, isRemotePermissionEditable, canEditPermissions, canApplyEnclosed, supportsOwnership)
    }

    private func updateImmediateMetadataControls() {
        let localTargets = localEditableEntries
        let remoteTargets = remoteEditableCandidateEntries
        let isLocalEditable = !localTargets.isEmpty

        // Timestamps (initialized from in-memory FileEntry, verified by background snapshot)
        let timestampSourceEntries = isLocalEditable ? localTargets : entries
        let summary = Self.summarizeTimestamps(
            creationDates: timestampSourceEntries.map(\.creationDate),
            modificationDates: timestampSourceEntries.map(\.modificationDate)
        )
        applyTimestampSummaryToUI(summary, isEditable: isLocalEditable)

        // Tags (in-memory on FileEntry)
        refreshTagUI()

        // Comments (populated from background snapshot for local targets)
        commentField.stringValue = ""
        commentField.placeholderString = GotooL10n.text(
            "fileInfo.comment.placeholder",
            defaultValue: "Enter file comments (saved to Finder Info, searchable)"
        )
        commentField.isEnabled = isLocalEditable
        saveCommentBtn.isEnabled = isLocalEditable

        // Open With (populated from background snapshot for local files)
        let eligibleFiles = localTargets.filter { !$0.isEffectiveFolder }
        if isLocalEditable && !eligibleFiles.isEmpty {
            openWithPopUp.setItems(
                [GotooL10n.text("fileInfo.openWith.loading", defaultValue: "Loading…")],
                selectedIndex: 0
            )
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        } else {
            openWithPopUp.setItems([GotooL10n.text("fileInfo.openWith.not_applicable", defaultValue: "Not Applicable")], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        }

        // Permissions (remote modes are in-memory; local modes arrive in background snapshot)
        let permCaps = permissionCapabilities(localTargets: localTargets, remoteTargets: remoteTargets)
        applyEnclosedBtn.isEnabled = permCaps.canApplyEnclosed
        applyPermBtn.isEnabled = permCaps.canEdit
        permOctalField.isEnabled = permCaps.canEdit
        permOctalField.isEditable = permCaps.canEdit
        setPermissionChipsEnabled(permCaps.canEdit)

        showRemoteRecursiveOptions = permCaps.isRemoteEditable && permCaps.canApplyEnclosed
        remoteRecursiveScopeControl.isEnabled = showRemoteRecursiveOptions
        syncAddDirExecuteEnabledState()

        showRemoteOwnershipSection = permCaps.canEditOwnership
        canApplyRemoteOwnershipEnclosed = permCaps.canEditOwnership && permCaps.canApplyEnclosed
        remoteOwnerField.isEnabled = showRemoteOwnershipSection
        remoteOwnerField.isEditable = showRemoteOwnershipSection
        remoteGroupField.isEnabled = showRemoteOwnershipSection
        remoteGroupField.isEditable = showRemoteOwnershipSection
        applyOwnershipBtn.isEnabled = showRemoteOwnershipSection
        applyOwnershipEnclosedBtn.isEnabled = canApplyRemoteOwnershipEnclosed

        if showRemoteOwnershipSection {
            let owners = remoteTargets.compactMap { entry -> String? in
                let trimmed = entry.ownerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            let uniqueOwners = Set(owners)
            if uniqueOwners.count == 1 && owners.count == remoteTargets.count, let uniformOwner = uniqueOwners.first {
                remoteOwnerField.stringValue = uniformOwner
                remoteOwnerField.placeholderString = GotooL10n.text("fileInfo.ownership.ownerPlaceholder", defaultValue: "Name or UID")
            } else {
                remoteOwnerField.stringValue = ""
                remoteOwnerField.placeholderString =
                    uniqueOwners.count > 1
                    ? GotooL10n.text("fileInfo.ownership.mixedPlaceholder", defaultValue: "Mixed")
                    : GotooL10n.text("fileInfo.ownership.ownerPlaceholder", defaultValue: "Name or UID")
            }

            let groups = remoteTargets.compactMap { entry -> String? in
                let trimmed = entry.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            let uniqueGroups = Set(groups)
            if uniqueGroups.count == 1 && groups.count == remoteTargets.count, let uniformGroup = uniqueGroups.first {
                remoteGroupField.stringValue = uniformGroup
                remoteGroupField.placeholderString = GotooL10n.text("fileInfo.ownership.groupPlaceholder", defaultValue: "Name or GID")
            } else {
                remoteGroupField.stringValue = ""
                remoteGroupField.placeholderString =
                    uniqueGroups.count > 1
                    ? GotooL10n.text("fileInfo.ownership.mixedPlaceholder", defaultValue: "Mixed")
                    : GotooL10n.text("fileInfo.ownership.groupPlaceholder", defaultValue: "Name or GID")
            }
        } else {
            remoteOwnerField.stringValue = ""
            remoteGroupField.stringValue = ""
        }

        if permCaps.isRemoteEditable {
            let rawModes = remoteTargets.compactMap(\.posixPermissions)
            applyPermissionModesToUI(rawModes: rawModes)
        } else if permCaps.isLocalEditable {
            isMixedPermissionsDisplay = false
            currentSpecialBits = 0
            permCodeLabel.stringValue = "—"
            isUpdatingOctalField = true
            permOctalField.stringValue = ""
            permOctalField.placeholderString = "0755"
            isUpdatingOctalField = false
            syncChips(to: 0)
        } else {
            applyPermissionModesToUI(rawModes: [])
        }

        // Lock flag (populated from background snapshot for local targets)
        lockedCheck.isChecked = false
        lockedCheck.isEnabled = isLocalEditable

        // Hidden extension (initialized from in-memory FileEntry, verified by background snapshot)
        let hideExtTargets = localTargets.filter { (!$0.isDirectory || $0.isPackage) && !$0.fileExtension.isEmpty }
        let canHideExtension = !hideExtTargets.isEmpty
        hideExtensionCheck.isChecked = canHideExtension && hideExtTargets.allSatisfy(\.hasHiddenExtension)
        hideExtensionCheck.isEnabled = canHideExtension

        // Extended Attributes (populated asynchronously in background snapshot for local entries only)
        syncExtendedAttributesUI()
    }

    private func applyPermissionModesToUI(rawModes: [Int]) {
        let distinctModes = Set(rawModes.map { $0 & 0o7777 })
        if distinctModes.count == 1, let uniformMode = distinctModes.first {
            isMixedPermissionsDisplay = false
            currentSpecialBits = uniformMode & 0o7000
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(uniformMode)
            isUpdatingOctalField = true
            permOctalField.stringValue = String(format: "%04o", uniformMode & 0o7777)
            permOctalField.placeholderString = "0755"
            isUpdatingOctalField = false
            syncChips(to: uniformMode)
        } else if distinctModes.count > 1 {
            isMixedPermissionsDisplay = true
            currentSpecialBits = 0
            permCodeLabel.stringValue = GotooL10n.text("fileInfo.permissions.mixed", defaultValue: "Mixed Permissions")
            isUpdatingOctalField = true
            permOctalField.stringValue = ""
            permOctalField.placeholderString = GotooL10n.text("fileInfo.permissions.mixedOctalPlaceholder", defaultValue: "Mixed")
            isUpdatingOctalField = false
            let commonBits = distinctModes.reduce(0o777) { $0 & ($1 & 0o777) }
            syncChips(to: commonBits)
        } else {
            isMixedPermissionsDisplay = false
            let fallbackMode = 0o644
            currentSpecialBits = fallbackMode & 0o7000
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(fallbackMode)
            isUpdatingOctalField = true
            permOctalField.stringValue = String(format: "%04o", fallbackMode & 0o7777)
            permOctalField.placeholderString = "0755"
            isUpdatingOctalField = false
            syncChips(to: fallbackMode)
        }
    }

    private func setPermissionChipsEnabled(_ enabled: Bool) {
        for row in permChecks {
            for chip in row {
                chip.isEnabled = enabled
            }
        }
    }

    private func scheduleBackgroundLoads(debounced: Bool) {
        metadataTask?.cancel()
        metadataTask = nil
        dirSizeTask?.cancel()
        dirSizeTask = nil

        let generation = selectionGeneration
        let localTargets = localEditableEntries
        let remoteTargets = remoteEditableCandidateEntries
        let permCaps = permissionCapabilities(localTargets: localTargets, remoteTargets: remoteTargets)
        let singleEntry = entries.count == 1 ? entries.first : nil
        let isMulti = entries.count > 1
        let totalCount = entries.count
        let localURLs = localTargets.map(\.url)

        let snapshotInput = MetadataSnapshotInput(
            generation: generation,
            totalEntryCount: totalCount,
            includesFolder: entries.contains { $0.isEffectiveFolder },
            isLocalPermissionEditable: permCaps.isLocalEditable,
            localItems: localTargets.map {
                LocalItemInput(
                    url: $0.url,
                    fileExtension: $0.fileExtension,
                    isDirectory: $0.isDirectory,
                    isPackage: $0.isPackage,
                    isEffectiveFolder: $0.isEffectiveFolder,
                    isImage: $0.isImage,
                    hasHiddenExtensionFallback: $0.hasHiddenExtension
                )
            },
            singleLocalIsImage: (singleEntry?.isImage == true) && (singleEntry?.isRemote == false),
            singleLocalURL: (singleEntry?.isRemote == false && singleEntry?.isArchiveMember == false && singleEntry?.url.isFileURL == true)
                ? singleEntry?.url
                : nil
        )

        metadataTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.selectionGeneration == generation {
                    self.metadataTask = nil
                }
            }
            if debounced {
                try? await Task.sleep(for: Self.inspectorDebounceDuration)
            }
            guard let self, !Task.isCancelled, self.selectionGeneration == generation else { return }

            // Start directory size / thumbnail async work after debounce check
            if isMulti {
                if !localURLs.isEmpty {
                    self.startMultiDirectorySizeTask(localURLs: localURLs, count: totalCount, generation: generation)
                }
            } else if let currentEntry = singleEntry {
                self.startSingleMediaAndSizeTasks(for: currentEntry, generation: generation)
            }

            guard !snapshotInput.localItems.isEmpty || snapshotInput.singleLocalURL != nil else { return }

            let detachedSnapshotTask = Task.detached(priority: .utility) {
                Self.computeMetadataSnapshot(input: snapshotInput)
            }
            let snapshot = await withTaskCancellationHandler {
                await detachedSnapshotTask.value
            } onCancel: {
                detachedSnapshotTask.cancel()
            }

            guard !Task.isCancelled, self.selectionGeneration == generation, let snapshot else { return }
            self.applyMetadataSnapshot(snapshot)
        }
    }

    private func syncRemoteSizeButtonsState() {
        singleCalcRemoteSizeBtn.isHidden = !canCalculateSingleRemoteSize
        multiCalcRemoteSizeBtn.isHidden = !canCalculateMultiRemoteSize

        let buttonTitle =
            isCalculatingRemoteSize
            ? GotooL10n.text("remoteSize.action.cancel", defaultValue: "Cancel")
            : GotooL10n.text("remoteSize.action.calculate", defaultValue: "Calculate")
        let buttonSymbol = isCalculatingRemoteSize ? "xmark" : "arrow.clockwise"
        let buttonTooltip =
            isCalculatingRemoteSize
            ? GotooL10n.text("remoteSize.tooltip.cancel", defaultValue: "Cancel remote folder size calculation")
            : GotooL10n.text("remoteSize.tooltip.calculate", defaultValue: "Calculate remote folder size")

        for btn in [singleCalcRemoteSizeBtn, multiCalcRemoteSizeBtn] {
            btn.title = buttonTitle
            btn.symbolName = buttonSymbol
            btn.toolTip = buttonTooltip
            btn.setAccessibilityLabel(buttonTooltip)
            btn.invalidateIntrinsicContentSize()
            btn.needsDisplay = true
        }
    }

    private func defaultSizePlaceholderText() -> String {
        if entries.count > 1 {
            let immediateFileBytes = entries.compactMap { (!$0.isDirectory) ? $0.fileSize : nil }.reduce(0, +)
            return GotooL10n.format(
                "fileInfo.size.with_bytes",
                defaultValue: "%@ (%lld bytes)",
                FileSizeFormatter.formatSystem(immediateFileBytes),
                immediateFileBytes
            )
        }
        return "—"
    }

    private func formattedRemoteSizeText(for result: NetworkService.RemoteDirectorySizeResult) -> String {
        let formatted = FileSizeFormatter.formatSystem(result.bytes)
        if let itemCount = result.itemCount {
            return String(
                format: GotooL10n.text("remoteSize.format.bytesAndItems", defaultValue: "%@ (%lld bytes · %d items)"),
                formatted,
                result.bytes,
                itemCount
            )
        }
        return String(
            format: GotooL10n.text("remoteSize.format.bytesOnly", defaultValue: "%@ (%lld bytes)"),
            formatted,
            result.bytes
        )
    }

    @objc private func toggleRemoteSizeCalculation() {
        if isCalculatingRemoteSize {
            remoteSizeTask?.cancel()
            remoteSizeTask = nil
            isCalculatingRemoteSize = false
            if isMultiSelectionMode {
                multiSizeValLabel.stringValue = defaultSizePlaceholderText()
            } else {
                sizeValLabel.stringValue = defaultSizePlaceholderText()
            }
            syncRemoteSizeButtonsState()
            layoutPersistentViews()
            setStatusHint(
                GotooL10n.text("remoteSize.error.cancelled", defaultValue: "Remote folder size calculation was cancelled"),
                severity: .info,
                announce: false
            )
            announcementService.announceRemoteFolderSize(
                .cancelled,
                element: window ?? statusHintLabel
            )
            return
        }

        guard let sizeContext = remoteSizeContext else { return }
        remoteSizeTask?.cancel()
        isCalculatingRemoteSize = true
        let generation = selectionGeneration
        let calculatingText = GotooL10n.text("remoteSize.status.calculating", defaultValue: "Calculating…")
        if isMultiSelectionMode {
            multiSizeValLabel.stringValue = calculatingText
        } else {
            sizeValLabel.stringValue = calculatingText
        }
        setStatusHint("", severity: .info, announce: false)
        syncRemoteSizeButtonsState()
        layoutPersistentViews()
        announcementService.announceRemoteFolderSize(
            .started,
            element: window ?? statusHintLabel
        )

        remoteSizeTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.selectionGeneration == generation {
                    self.remoteSizeTask = nil
                    self.isCalculatingRemoteSize = false
                    self.syncRemoteSizeButtonsState()
                    self.layoutPersistentViews()
                }
            }
            let result = await sizeContext.onCalculateSize()
            guard let self, !Task.isCancelled, self.selectionGeneration == generation else { return }

            switch result {
            case .success(let stats):
                let formatted = FileSizeFormatter.formatSystem(stats.bytes)
                let displayText = self.formattedRemoteSizeText(for: stats)
                if self.isMultiSelectionMode {
                    self.multiSizeValLabel.stringValue = displayText
                } else {
                    self.sizeValLabel.stringValue = displayText
                    if let activeEntry = self.entries.first {
                        self.singleSubtitleLabel.stringValue = "\(activeEntry.localizedKind) · \(formatted)"
                    }
                }
                self.setStatusHint("", severity: .success, announce: false)
                self.announcementService.announceRemoteFolderSize(
                    .completed(formattedSize: formatted, itemCount: stats.itemCount),
                    element: self.window ?? self.statusHintLabel
                )
            case .failure(let err):
                if self.isMultiSelectionMode {
                    self.multiSizeValLabel.stringValue = self.defaultSizePlaceholderText()
                } else {
                    self.sizeValLabel.stringValue = self.defaultSizePlaceholderText()
                }
                self.setStatusHint(err.message, severity: .error, announce: false)
                self.announcementService.announceRemoteFolderSize(
                    .failed(message: err.message),
                    element: self.window ?? self.statusHintLabel
                )
            }
        }
    }

    private func startMultiDirectorySizeTask(localURLs: [URL], count: Int, generation: UInt64) {
        dirSizeTask?.cancel()
        dirSizeTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.selectionGeneration == generation {
                    self.dirSizeTask = nil
                }
            }
            let detachedSizeTask = Task.detached(priority: .utility) {
                FileService.totalByteSize(of: localURLs)
            }
            let total = await withTaskCancellationHandler {
                await detachedSizeTask.value
            } onCancel: {
                detachedSizeTask.cancel()
            }
            guard let self, !Task.isCancelled, self.selectionGeneration == generation else { return }
            let str = FileSizeFormatter.formatSystem(total)
            self.multiSizeValLabel.stringValue = GotooL10n.format(
                "fileInfo.size.multi_total",
                defaultValue: "%@ (%lld bytes · %lld items)",
                str,
                total,
                Int64(count)
            )
        }
    }

    private func startSingleMediaAndSizeTasks(for currentEntry: FileEntry, generation: UInt64) {
        let targetURL = currentEntry.url
        ThumbnailService.shared.thumbnail(for: currentEntry, size: 96) { [weak self] img in
            guard let self, self.selectionGeneration == generation else { return }
            self.singleIconView.image = img
        }
        if currentEntry.isDirectory && !currentEntry.isRemote {
            dirSizeTask?.cancel()
            dirSizeTask = Task { @MainActor [weak self] in
                defer {
                    if let self, self.selectionGeneration == generation {
                        self.dirSizeTask = nil
                    }
                }
                let stats = await DirectorySizeCache.shared.size(for: targetURL)
                guard let self, !Task.isCancelled, self.selectionGeneration == generation, let activeEntry = self.entries.first else { return }
                if let stats {
                    let str = FileSizeFormatter.formatSystem(stats.bytes)
                    self.sizeValLabel.stringValue = GotooL10n.format(
                        "fileInfo.size.folder_items",
                        defaultValue: "%@ · %lld items",
                        str,
                        Int64(stats.itemCount)
                    )
                    self.singleSubtitleLabel.stringValue = "\(activeEntry.localizedKind) · \(str)"
                } else {
                    self.sizeValLabel.stringValue = "—"
                }
            }
        }
    }

    nonisolated private static func computeMetadataSnapshot(input: MetadataSnapshotInput) -> MetadataSnapshot? {
        if Task.isCancelled { return nil }

        let localItems = input.localItems

        // 0. File creation and modification timestamps
        var diskCreationDates: [Date?] = []
        var diskModificationDates: [Date?] = []
        diskCreationDates.reserveCapacity(localItems.count)
        diskModificationDates.reserveCapacity(localItems.count)
        let fm = FileManager.default
        for item in localItems {
            if Task.isCancelled { return nil }
            let attrs = try? fm.attributesOfItem(atPath: item.url.path)
            diskCreationDates.append(attrs?[.creationDate] as? Date)
            diskModificationDates.append(attrs?[.modificationDate] as? Date)
        }
        let timestampSummary = summarizeTimestamps(
            creationDates: diskCreationDates,
            modificationDates: diskModificationDates
        )

        // 1. Finder comments (short-circuit once mixed)
        var firstComment: String?
        var isMixedComments = false
        for item in localItems {
            if Task.isCancelled { return nil }
            let comment = FileService.readFinderComment(for: item.url)
            if let existing = firstComment {
                if existing != comment {
                    isMixedComments = true
                    break
                }
            } else {
                firstComment = comment
            }
        }
        let commentUniform: String? = isMixedComments ? nil : firstComment

        // 2. POSIX permissions
        var permissionUniformMode: Int?
        var permissionMixedBitmask = 0o777
        var isMixedPermissions = false
        if input.isLocalPermissionEditable {
            var firstMode: Int?
            for item in localItems {
                if Task.isCancelled { return nil }
                guard let rawMode = FileService.readPOSIXPermissions(for: item.url) else { continue }
                let masked = rawMode & 0o7777
                if let existing = firstMode {
                    if existing != masked {
                        isMixedPermissions = true
                    }
                    permissionMixedBitmask &= (masked & 0o777)
                    if isMixedPermissions && permissionMixedBitmask == 0 {
                        break
                    }
                } else {
                    firstMode = masked
                    permissionMixedBitmask = masked & 0o777
                }
            }
            if !isMixedPermissions {
                permissionUniformMode = firstMode
            }
        }

        // 3. Lock flags (short-circuits on first unlocked file)
        var allLocked = !localItems.isEmpty
        if allLocked {
            for item in localItems {
                if Task.isCancelled { return nil }
                if !FileService.isLocked(at: item.url) {
                    allLocked = false
                    break
                }
            }
        }

        // 4. Hidden extension flags (short-circuits on first non-hidden file)
        let hideExtItems = localItems.filter { (!$0.isDirectory || $0.isPackage) && !$0.fileExtension.isEmpty }
        let canHideExtension = !hideExtItems.isEmpty
        var allHiddenExtension = canHideExtension
        if allHiddenExtension {
            for item in hideExtItems {
                if Task.isCancelled { return nil }
                let isHiddenExt =
                    (try? item.url.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension)
                    ?? item.hasHiddenExtensionFallback
                if !isHiddenExt {
                    allHiddenExtension = false
                    break
                }
            }
        }

        // 5. Single-item symlink target and image dimensions
        var resolvedOriginalPath: String?
        var imageDimensionsSummary: String?
        if let singleURL = input.singleLocalURL {
            if Task.isCancelled { return nil }
            resolvedOriginalPath = FileService.resolveOriginalURL(for: singleURL)?.path
            if input.singleLocalIsImage {
                if Task.isCancelled { return nil }
                imageDimensionsSummary = ImageToolsService.metadata(for: singleURL)?.formattedSummary
            }
        }

        // 6. Open With resolution (deduplicated UTType + cached NSWorkspace queries + empty-intersection short-circuit)
        if Task.isCancelled { return nil }
        let openWith = computeOpenWithSnapshot(input: input)
        if Task.isCancelled { return nil }

        // 7. Extended Attributes enumeration (local non-archive items only; XATTR_NOFOLLOW + 64 KiB cap)
        let extendedAttributes = computeExtendedAttributesSnapshot(input: input)
        if Task.isCancelled { return nil }

        return MetadataSnapshot(
            generation: input.generation,
            creationDateUniform: timestampSummary.creationUniform,
            isMixedCreationDates: timestampSummary.isMixedCreation,
            fallbackCreationDate: timestampSummary.fallbackCreation,
            modificationDateUniform: timestampSummary.modificationUniform,
            isMixedModificationDates: timestampSummary.isMixedModification,
            fallbackModificationDate: timestampSummary.fallbackModification,
            commentUniform: commentUniform,
            isMixedComments: isMixedComments,
            permissionUniformMode: permissionUniformMode,
            permissionMixedBitmask: permissionMixedBitmask,
            isMixedPermissions: isMixedPermissions,
            allLocked: allLocked,
            canHideExtension: canHideExtension,
            allHiddenExtension: allHiddenExtension,
            resolvedOriginalPath: resolvedOriginalPath,
            imageDimensionsSummary: imageDimensionsSummary,
            openWith: openWith,
            extendedAttributes: extendedAttributes
        )
    }

    nonisolated private static func computeExtendedAttributesSnapshot(
        input: MetadataSnapshotInput
    ) -> ExtendedAttributesSnapshot {
        guard !input.localItems.isEmpty, input.localItems.count == input.totalEntryCount else {
            return .unavailable
        }

        if input.localItems.count == 1, let single = input.localItems.first {
            if Task.isCancelled { return .unavailable }
            let attrs = ExtendedAttributesService.listAttributes(at: single.url, includeValues: true)
            let isQuarantined = attrs.contains(where: \.isQuarantine)
            return ExtendedAttributesSnapshot(
                isApplicable: true,
                singleAttributes: attrs,
                totalAttributeCount: attrs.count,
                quarantinedItemCount: isQuarantined ? 1 : 0,
                hasLocalDirectory: single.isDirectory
            )
        }

        var totalCount = 0
        var quarantinedCount = 0
        var hasLocalDirectory = false
        for item in input.localItems {
            if Task.isCancelled { return .unavailable }
            let summary = ExtendedAttributesService.inspectSummary(at: item.url)
            totalCount += summary.attributeCount
            if summary.isQuarantined {
                quarantinedCount += 1
            }
            if item.isDirectory {
                hasLocalDirectory = true
            }
        }
        return ExtendedAttributesSnapshot(
            isApplicable: true,
            singleAttributes: [],
            totalAttributeCount: totalCount,
            quarantinedItemCount: quarantinedCount,
            hasLocalDirectory: hasLocalDirectory
        )
    }

    nonisolated private static func resolveContentType(
        for item: LocalItemInput,
        extensionCache: inout [String: UTType]
    ) -> UTType? {
        if !item.fileExtension.isEmpty {
            let extKey = item.fileExtension.lowercased()
            if let cached = extensionCache[extKey] {
                return cached
            }
            if let byExt = UTType(filenameExtension: extKey), !byExt.isDynamic {
                extensionCache[extKey] = byExt
                return byExt
            }
        }
        if let contentType = try? item.url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return contentType
        }
        if !item.fileExtension.isEmpty {
            return UTType(filenameExtension: item.fileExtension)
        }
        return nil
    }

    nonisolated private static func displayAppName(for appURL: URL) -> String {
        let raw = FileManager.default.displayName(atPath: appURL.path)
        if raw.lowercased().hasSuffix(".app") {
            return String(raw.dropLast(4))
        }
        return raw
    }

    nonisolated private static func computeOpenWithSnapshot(input: MetadataSnapshotInput) -> OpenWithSnapshot {
        let eligibleFiles = input.localItems.filter { !$0.isEffectiveFolder }
        guard !input.localItems.isEmpty && !eligibleFiles.isEmpty else {
            return OpenWithSnapshot(mode: .notApplicable, commonContentTypeIdentifier: nil)
        }

        var extensionTypeCache: [String: UTType] = [:]

        // Compute common UTType across eligible files (nil if any folder is included or types differ)
        var commonContentType: UTType?
        if !input.includesFolder {
            var uniformType: UTType?
            var allResolved = true
            var isUniform = true
            for item in eligibleFiles {
                if Task.isCancelled {
                    return OpenWithSnapshot(mode: .notApplicable, commonContentTypeIdentifier: nil)
                }
                guard let itemType = resolveContentType(for: item, extensionCache: &extensionTypeCache) else {
                    allResolved = false
                    break
                }
                if let existing = uniformType {
                    if existing != itemType {
                        isUniform = false
                        break
                    }
                } else {
                    uniformType = itemType
                }
            }
            if allResolved && isUniform {
                commonContentType = uniformType
            }
        }

        if input.totalEntryCount == 1, let single = eligibleFiles.first {
            let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: single.url)?.standardizedFileURL
            let candidates = NSWorkspace.shared.urlsForApplications(toOpen: single.url)
            var seenPaths: Set<String> = []
            var uniqueApps: [URL] = []

            if let defaultAppURL {
                seenPaths.insert(defaultAppURL.path)
                uniqueApps.append(defaultAppURL)
            }
            var appNameCache: [String: String] = [:]
            func cachedName(_ url: URL) -> String {
                if let cached = appNameCache[url.path] { return cached }
                let resolved = displayAppName(for: url)
                appNameCache[url.path] = resolved
                return resolved
            }

            let sortedOthers =
                candidates
                .map(\.standardizedFileURL)
                .filter { seenPaths.insert($0.path).inserted }
                .sorted { cachedName($0).localizedStandardCompare(cachedName($1)) == .orderedAscending }
            uniqueApps.append(contentsOf: sortedOthers)

            guard !uniqueApps.isEmpty else {
                return OpenWithSnapshot(mode: .noApps, commonContentTypeIdentifier: commonContentType?.identifier)
            }

            let displayNames = uniqueApps.map { cachedName($0) }
            let titles = displayNames.enumerated().map { idx, name -> String in
                if idx == 0, defaultAppURL != nil {
                    return GotooL10n.format("fileInfo.openWith.default_app", defaultValue: "%@ (Default)", name)
                }
                return name
            }
            return OpenWithSnapshot(
                mode: .singleOrUniform(
                    apps: uniqueApps,
                    displayNames: displayNames,
                    titles: titles,
                    canChangeAll: commonContentType != nil
                ),
                commonContentTypeIdentifier: commonContentType?.identifier
            )
        }

        // Multi-selection: deduplicate UTType lookups and cache NSWorkspace queries per distinct content type
        var processedTypeIDs: Set<String> = []
        var distinctDefaultPaths: Set<String> = []
        var sharedDefaultCandidate: URL?
        var hasNilDefault = false
        var commonPathSet: Set<String>?
        var pathToURL: [String: URL] = [:]

        for item in eligibleFiles {
            if Task.isCancelled {
                return OpenWithSnapshot(mode: .notApplicable, commonContentTypeIdentifier: nil)
            }

            let itemDefault: URL?
            let itemCandidatePaths: Set<String>

            if let utType = resolveContentType(for: item, extensionCache: &extensionTypeCache) {
                let typeID = utType.identifier
                if !processedTypeIDs.insert(typeID).inserted {
                    continue
                }
                let queriedDefault = NSWorkspace.shared.urlForApplication(toOpen: utType)?.standardizedFileURL
                let queriedApps = NSWorkspace.shared.urlsForApplications(toOpen: utType).map(\.standardizedFileURL)
                var candidateSet: Set<String> = []
                for appURL in queriedApps {
                    candidateSet.insert(appURL.path)
                    pathToURL[appURL.path] = appURL
                }
                itemDefault = queriedDefault
                itemCandidatePaths = candidateSet
            } else {
                let queriedDefault = NSWorkspace.shared.urlForApplication(toOpen: item.url)?.standardizedFileURL
                let queriedApps = NSWorkspace.shared.urlsForApplications(toOpen: item.url).map(\.standardizedFileURL)
                var candidateSet: Set<String> = []
                for appURL in queriedApps {
                    candidateSet.insert(appURL.path)
                    pathToURL[appURL.path] = appURL
                }
                itemDefault = queriedDefault
                itemCandidatePaths = candidateSet
            }

            if let itemDefault {
                distinctDefaultPaths.insert(itemDefault.path)
                if sharedDefaultCandidate == nil {
                    sharedDefaultCandidate = itemDefault
                }
            } else {
                hasNilDefault = true
            }

            if let existing = commonPathSet {
                commonPathSet = existing.intersection(itemCandidatePaths)
            } else {
                commonPathSet = itemCandidatePaths
            }

            // Short-circuit as soon as no common candidate apps remain and no uniform default app exists
            if commonPathSet?.isEmpty == true && (hasNilDefault || distinctDefaultPaths.count > 1) {
                break
            }
        }

        let sharedDefaultAppURL: URL? =
            (!hasNilDefault && distinctDefaultPaths.count == 1) ? sharedDefaultCandidate : nil

        var seenPaths: Set<String> = []
        var uniqueApps: [URL] = []
        if let sharedDefaultAppURL {
            seenPaths.insert(sharedDefaultAppURL.path)
            uniqueApps.append(sharedDefaultAppURL)
        }

        var appNameCache: [String: String] = [:]
        func cachedName(_ url: URL) -> String {
            if let cached = appNameCache[url.path] { return cached }
            let resolved = displayAppName(for: url)
            appNameCache[url.path] = resolved
            return resolved
        }

        let sortedCommon =
            (commonPathSet ?? [])
            .compactMap { pathToURL[$0] }
            .filter { seenPaths.insert($0.path).inserted }
            .sorted { cachedName($0).localizedStandardCompare(cachedName($1)) == .orderedAscending }
        uniqueApps.append(contentsOf: sortedCommon)

        guard !uniqueApps.isEmpty else {
            return OpenWithSnapshot(mode: .multipleTypesUnavailable, commonContentTypeIdentifier: commonContentType?.identifier)
        }

        let displayNames = uniqueApps.map { cachedName($0) }
        if commonContentType != nil && !input.includesFolder && sharedDefaultAppURL != nil {
            let titles = displayNames.enumerated().map { idx, name -> String in
                idx == 0 ? GotooL10n.format("fileInfo.openWith.default_app", defaultValue: "%@ (Default)", name) : name
            }
            return OpenWithSnapshot(
                mode: .singleOrUniform(
                    apps: uniqueApps,
                    displayNames: displayNames,
                    titles: titles,
                    canChangeAll: true
                ),
                commonContentTypeIdentifier: commonContentType?.identifier
            )
        } else {
            let mixedTitle = GotooL10n.text("fileInfo.openWith.mixedPlaceholder", defaultValue: "Multiple Values")
            let titles = [mixedTitle] + displayNames
            return OpenWithSnapshot(
                mode: .mixed(apps: uniqueApps, displayNames: displayNames, titles: titles),
                commonContentTypeIdentifier: commonContentType?.identifier
            )
        }
    }

    private func applyMetadataSnapshot(_ snapshot: MetadataSnapshot) {
        guard snapshot.generation == selectionGeneration, !entries.isEmpty else { return }

        // Single-item image dimensions & resolved symlink/alias target
        if entries.count == 1 {
            if let summary = snapshot.imageDimensionsSummary {
                dimsValLabel.stringValue = summary
            }
            if !entries[0].isRemote, snapshot.resolvedOriginalPath != resolvedOriginalText {
                resolvedOriginalText = snapshot.resolvedOriginalPath
                origValLabel.stringValue = resolvedOriginalText ?? ""
                let layout = UtilityWindowScaledLayout()
                let metrics = Self.computeWindowMetrics(
                    for: entries,
                    isInspectorMode: isInspectorMode,
                    resolvedOriginalText: resolvedOriginalText,
                    layout: layout
                )
                applyWindowMetrics(metrics, layout: layout)
                layoutPersistentViews()
                rebuildKeyViewLoop()
            }
        }

        // Timestamps
        if !isWritingTimestamps && !didEditCreationDate && !didEditModificationDate {
            let hasLocal = !localEditableEntries.isEmpty
            if hasLocal {
                applyTimestampSummaryToUI(
                    TimestampSummary(
                        creationUniform: snapshot.creationDateUniform,
                        isMixedCreation: snapshot.isMixedCreationDates,
                        fallbackCreation: snapshot.fallbackCreationDate,
                        modificationUniform: snapshot.modificationDateUniform,
                        isMixedModification: snapshot.isMixedModificationDates,
                        fallbackModification: snapshot.fallbackModificationDate
                    ),
                    isEditable: true
                )
            }
        }

        // Finder comments
        if !isWritingComment {
            let hasLocal = !localEditableEntries.isEmpty
            if hasLocal {
                if snapshot.isMixedComments {
                    commentField.stringValue = ""
                    commentField.placeholderString = GotooL10n.text(
                        "fileInfo.comment.mixedPlaceholder",
                        defaultValue: "Multiple Values — enter comment to apply to all"
                    )
                } else {
                    commentField.stringValue = snapshot.commentUniform ?? ""
                    commentField.placeholderString = GotooL10n.text(
                        "fileInfo.comment.placeholder",
                        defaultValue: "Enter file comments (saved to Finder Info, searchable)"
                    )
                }
            }
        }

        // Open With controls
        applyOpenWithSnapshot(snapshot.openWith)

        // Local POSIX permissions
        if !isWritingPermissions {
            let permCaps = permissionCapabilities(localTargets: localEditableEntries, remoteTargets: remoteEditableCandidateEntries)
            if permCaps.isLocalEditable {
                if snapshot.isMixedPermissions {
                    isMixedPermissionsDisplay = true
                    currentSpecialBits = 0
                    permCodeLabel.stringValue = GotooL10n.text("fileInfo.permissions.mixed", defaultValue: "Mixed Permissions")
                    isUpdatingOctalField = true
                    permOctalField.stringValue = ""
                    permOctalField.placeholderString = GotooL10n.text("fileInfo.permissions.mixedOctalPlaceholder", defaultValue: "Mixed")
                    isUpdatingOctalField = false
                    syncChips(to: snapshot.permissionMixedBitmask)
                } else if let uniformMode = snapshot.permissionUniformMode {
                    applyPermissionModesToUI(rawModes: [uniformMode])
                } else {
                    applyPermissionModesToUI(rawModes: [])
                }
            }
        }

        // Lock state
        if !isWritingLock {
            lockedCheck.isChecked = snapshot.allLocked
            lockedCheck.isEnabled = !localEditableEntries.isEmpty
        }

        // Hidden extension state
        if !isWritingHideExtension {
            hideExtensionCheck.isChecked = snapshot.allHiddenExtension
            hideExtensionCheck.isEnabled = snapshot.canHideExtension
        }

        // Extended Attributes state
        if !isWritingXattr {
            applyExtendedAttributesSnapshot(snapshot.extendedAttributes)
        }
    }

    private func applyOpenWithSnapshot(_ openWith: OpenWithSnapshot) {
        cachedCommonContentTypeIdentifier = openWith.commonContentTypeIdentifier
        openWithAppURLs = []
        openWithAppDisplayNames = []
        selectedOpenWithAppURL = nil
        hasMixedOpenWithOption = false

        switch openWith.mode {
        case .notApplicable:
            openWithPopUp.setItems([GotooL10n.text("fileInfo.openWith.not_applicable", defaultValue: "Not Applicable")], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        case .noApps:
            openWithPopUp.setItems([GotooL10n.text("fileInfo.openWith.no_apps", defaultValue: "No Apps Available")], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        case .multipleTypesUnavailable:
            openWithPopUp.setItems(
                [GotooL10n.text("fileInfo.openWith.mixedUnavailable", defaultValue: "Multiple Types")],
                selectedIndex: 0
            )
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        case .singleOrUniform(let apps, let displayNames, let titles, let canChangeAll):
            openWithAppURLs = apps
            openWithAppDisplayNames = displayNames
            selectedOpenWithAppURL = apps.first
            openWithPopUp.setItems(titles, selectedIndex: 0)
            openWithPopUp.isEnabled = true
            changeAllBtn.isEnabled = canChangeAll
        case .mixed(let apps, let displayNames, let titles):
            hasMixedOpenWithOption = true
            openWithAppURLs = apps
            openWithAppDisplayNames = displayNames
            selectedOpenWithAppURL = nil
            openWithPopUp.setItems(titles, selectedIndex: 0)
            openWithPopUp.isEnabled = true
            changeAllBtn.isEnabled = false
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        emptyIconView.contentTintColor = theme.inkTertiary
        emptyTitleLabel.textColor = theme.inkPrimary
        emptySubtitleLabel.textColor = theme.inkSecondary

        singleIconView.contentTintColor = nil
        singleSubtitleLabel.textColor = theme.inkTertiary

        multiIconView.contentTintColor = theme.accent
        multiTitleLabel.textColor = theme.inkPrimary
        multiSubtitleLabel.textColor = theme.inkSecondary

        for label in [
            sizeValLabel,
            dimsValLabel,
            origValLabel,
            ownerGroupValLabel,
            pathValLabel,
            multiSizeValLabel,
            multiPathValLabel,
            multiKindValLabel,
        ] {
            label.textColor = theme.inkPrimary
        }
        for label in secondaryLabels {
            label.textColor = theme.inkSecondary
        }
        for label in tertiaryLabels {
            label.textColor = theme.inkTertiary
        }
        permCodeLabel.textColor = theme.inkSecondary
        switch statusHintSeverity {
        case .error:
            statusHintLabel.textColor = theme.danger
        case .success:
            statusHintLabel.textColor = theme.success
        case .info:
            statusHintLabel.textColor = theme.inkTertiary
        }
        for divider in sectionDividers {
            divider.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        }
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        nameField.applyTheme()
        commentField.applyTheme()
        permOctalField.applyTheme()
        remoteOwnerField.applyTheme()
        remoteGroupField.applyTheme()
        openWithPopUp.applyTheme()
        createdDatePicker.textColor = theme.inkPrimary
        createdDatePicker.backgroundColor = theme.controlBg
        modifiedDatePicker.textColor = theme.inkPrimary
        modifiedDatePicker.backgroundColor = theme.controlBg
        infoCard.needsDisplay = true
        multiInfoCard.needsDisplay = true
        metaCard.needsDisplay = true
        lockedCheck.needsDisplay = true
        hideExtensionCheck.needsDisplay = true
        addDirExecuteCheck.needsDisplay = true
        remoteRecursiveScopeControl.needsDisplay = true
        applyTimestampsBtn.needsDisplay = true
        saveCommentBtn.needsDisplay = true
        changeAllBtn.needsDisplay = true
        applyEnclosedBtn.needsDisplay = true
        applyPermBtn.needsDisplay = true
        applyOwnershipBtn.needsDisplay = true
        applyOwnershipEnclosedBtn.needsDisplay = true
        clearTagBtn.needsDisplay = true
        copyPathBtn.needsDisplay = true
        copyAllBtn.needsDisplay = true
        singleCalcRemoteSizeBtn.needsDisplay = true
        multiCalcRemoteSizeBtn.needsDisplay = true
        hashBtn.needsDisplay = true
        closeBtn.needsDisplay = true
        let xattrBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let xattrBorderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        for card in [xattrListCard, xattrPreviewCard] {
            card.backgroundColor = theme.surfaceBackground
            card.borderWidth = xattrBorderWidth
            card.borderColor = xattrBorderColor
            card.needsDisplay = true
        }
        xattrListScrollView.applyThemeToScrollers()
        xattrPreviewScrollView.applyThemeToScrollers()
        xattrPreviewTextView.textColor = theme.inkPrimary
        xattrTableView.reloadData()
        for btn in [xattrToggleBtn, clearQuarantineBtn, xattrCopyValueBtn, xattrRemoveBtn] {
            btn.needsDisplay = true
        }
        for row in permChecks {
            for chip in row {
                chip.applyTheme()
            }
        }
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
        bodyDocView.subviews.forEach { $0.needsDisplay = true }
        infoCard.contentContainer.subviews.forEach { $0.needsDisplay = true }
        multiInfoCard.contentContainer.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        emptyTitleLabel.font = DesignTokens.fontTitle(14.5)
        emptySubtitleLabel.font = DesignTokens.fontSmall(12)
        nameField.font = DesignTokens.fontTitle(14.5)
        nameField.applyTextScale()
        singleSubtitleLabel.font = DesignTokens.fontSmall(11.5)
        multiTitleLabel.font = DesignTokens.fontTitle(15)
        multiSubtitleLabel.font = DesignTokens.fontSmall(11.5)

        for label in [
            singleSizeKeyLabel,
            singleDimsKeyLabel,
            singleOwnerGroupKeyLabel,
            singleOrigKeyLabel,
            singlePathKeyLabel,
            multiSizeKeyLabel,
            multiPathKeyLabel,
            multiKindKeyLabel,
        ] {
            label.font = DesignTokens.fontSmall(11.5)
        }
        for label in [
            sizeValLabel,
            dimsValLabel,
            ownerGroupValLabel,
            origValLabel,
            pathValLabel,
            multiSizeValLabel,
            multiPathValLabel,
            multiKindValLabel,
            permCodeLabel,
        ] {
            label.font = DesignTokens.fontMonoDigits(11.5)
        }
        timestampsTitleLabel.font = DesignTokens.fontSmall(12)
        timestampsHintLabel.font = DesignTokens.fontSmall(11)
        createdDateLabel.font = DesignTokens.fontSmall(11.5)
        modifiedDateLabel.font = DesignTokens.fontSmall(11.5)
        createdDatePicker.font = DesignTokens.fontMonoDigits(11.5)
        modifiedDatePicker.font = DesignTokens.fontMonoDigits(11.5)
        tagTitleLabel.font = DesignTokens.fontSmall(12)
        tagTokenField.font = DesignTokens.fontSmall(11.5)
        cmtTitleLabel.font = DesignTokens.fontSmall(11.5)
        commentField.font = DesignTokens.fontSmall(12)
        commentField.applyTextScale()
        openWithTitleLabel.font = DesignTokens.fontSmall(11.5)
        openWithPopUp.applyTextScale()
        permTitleLabel.font = DesignTokens.fontSmall(11.5)
        for label in permRoleLabels {
            label.font = DesignTokens.fontSmall(11.5)
        }
        for row in permChecks {
            for chip in row {
                chip.font = DesignTokens.fontSmall(11)
                chip.invalidateIntrinsicContentSize()
            }
        }
        octalLabel.font = DesignTokens.fontSmall(11)
        permOctalField.font = DesignTokens.fontMonoDigits(12)
        permOctalField.applyTextScale()
        remoteRecursiveScopeLabel.font = DesignTokens.fontSmall(11.5)
        remoteRecursiveScopeControl.applyTextScale()
        addDirExecuteCheck.applyTextScale()
        remoteOwnerLabel.font = DesignTokens.fontSmall(11.5)
        remoteOwnerField.font = DesignTokens.fontSmall(12)
        remoteOwnerField.applyTextScale()
        remoteGroupLabel.font = DesignTokens.fontSmall(11.5)
        remoteGroupField.font = DesignTokens.fontSmall(12)
        remoteGroupField.applyTextScale()
        lockedCheck.applyTextScale()
        hideExtensionCheck.applyTextScale()
        xattrToggleBtn.font = DesignTokens.fontSmall(11.5)
        clearQuarantineBtn.font = DesignTokens.fontSmall(11)
        xattrEmptyLabel.font = DesignTokens.fontSmall(11)
        xattrMultiSummaryLabel.font = DesignTokens.fontSmall(11)
        xattrPreviewTextView.font = DesignTokens.fontMonospace(11)
        xattrCopyValueBtn.font = DesignTokens.fontSmall(11)
        xattrRemoveBtn.font = DesignTokens.fontSmall(11)
        xattrTableView.rowHeight = UtilityWindowScaledLayout().targetHeight(24)
        xattrTableView.reloadData()
        statusHintLabel.font = DesignTokens.fontSmall(11)

        copyPathBtn.font = DesignTokens.fontMicro(10)
        copyAllBtn.font = DesignTokens.fontMicro(10)
        singleCalcRemoteSizeBtn.font = DesignTokens.fontMicro(10)
        multiCalcRemoteSizeBtn.font = DesignTokens.fontMicro(10)
        for btn in [
            copyPathBtn,
            copyAllBtn,
            applyTimestampsBtn,
            singleCalcRemoteSizeBtn,
            multiCalcRemoteSizeBtn,
            clearTagBtn,
            saveCommentBtn,
            changeAllBtn,
            applyEnclosedBtn,
            applyPermBtn,
            applyOwnershipBtn,
            applyOwnershipEnclosedBtn,
            xattrToggleBtn,
            clearQuarantineBtn,
            xattrCopyValueBtn,
            xattrRemoveBtn,
            hashBtn,
            closeBtn,
        ] {
            btn.invalidateIntrinsicContentSize()
        }

        layoutPersistentViews()
    }

    private func setStatusHint(_ message: String, severity: StatusSeverity, announce: Bool = true) {
        statusHintSeverity = severity
        let theme = AppState.shared.resolvedTheme
        switch severity {
        case .error:
            statusHintLabel.textColor = theme.danger
        case .success:
            statusHintLabel.textColor = theme.success
        case .info:
            statusHintLabel.textColor = theme.inkTertiary
        }
        statusHintLabel.setAccessibleStatus(
            message,
            priority: AccessibilityAnnouncementService.priority(for: severity),
            channel: .fileTools,
            service: announcementService,
            element: window ?? statusHintLabel,
            announce: announce
        )
    }

    private func currentCheckMode() -> Int {
        let shifts = [6, 3, 0]
        let masks = [4, 2, 1]
        var mode = currentSpecialBits
        for r in 0..<min(3, permChecks.count) {
            for b in 0..<min(3, permChecks[r].count) {
                if permChecks[r][b].isToggledOn {
                    mode |= (masks[b] << shifts[r])
                }
            }
        }
        return mode
    }

    private func syncChips(to mode: Int) {
        let shifts = [6, 3, 0]
        let masks = [4, 2, 1]
        for r in 0..<min(3, permChecks.count) {
            let triad = (mode >> shifts[r]) & 0b111
            for b in 0..<min(3, permChecks[r].count) {
                permChecks[r][b].isToggledOn = (triad & masks[b]) != 0
                permChecks[r][b].applyTheme()
            }
        }
    }

    private func handleOctalFieldChanged(_ text: String) {
        guard !isUpdatingOctalField else { return }
        guard let parsed = FileService.parseOctalPermissionString(text) else { return }
        isMixedPermissionsDisplay = false
        currentSpecialBits = parsed & 0o7000
        syncChips(to: parsed)
        permCodeLabel.stringValue = FileService.formatPOSIXPermissions(parsed)
    }

    private func handleOctalFieldEndEditing(_ text: String) {
        guard !isUpdatingOctalField else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isMixedPermissionsDisplay {
            return
        }
        if let parsed = FileService.parseOctalPermissionString(text) {
            isMixedPermissionsDisplay = false
            currentSpecialBits = parsed & 0o7000
            syncChips(to: parsed)
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(parsed)
            isUpdatingOctalField = true
            permOctalField.stringValue = String(format: "%04o", parsed & 0o7777)
            isUpdatingOctalField = false
        } else {
            let mode = currentCheckMode()
            isUpdatingOctalField = true
            permOctalField.stringValue = String(format: "%04o", mode & 0o7777)
            isUpdatingOctalField = false
        }
    }

    public func focusPermissionsSection() {
        guard permOctalField.isEnabled else { return }
        window?.makeFirstResponder(permOctalField.textField)
    }

    public var isExtendedAttributesSectionVisibleForTesting: Bool {
        isXattrSectionApplicable && !xattrToggleBtn.isHidden
    }

    public var isExtendedAttributesExpandedForTesting: Bool { isXattrExpanded }
    public var extendedAttributesForTesting: [ExtendedAttributesService.AttributeEntry] { xattrAttributes }
    public var extendedAttributeCountForTesting: Int { xattrTotalCount }
    public var quarantinedItemCountForTesting: Int { xattrQuarantinedItemCount }
    public var isClearQuarantineVisibleForTesting: Bool { !clearQuarantineBtn.isHidden }
    public var selectedExtendedAttributeValueForTesting: String { xattrPreviewTextView.string }

    public func setExtendedAttributesExpandedForTesting(_ expanded: Bool) {
        guard isXattrSectionApplicable else { return }
        isXattrExpanded = expanded
        syncExtendedAttributesUI()
        layoutPersistentViews()
    }

    public func selectExtendedAttributeForTesting(named name: String) {
        guard let idx = xattrAttributes.firstIndex(where: { $0.name == name }) else { return }
        selectedXattrName = name
        xattrTableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        updateExtendedAttributePreview()
    }

    public func triggerCopyExtendedAttributeValueForTesting() {
        copySelectedExtendedAttributeValue()
    }

    public func triggerRemoveSelectedExtendedAttributeForTesting() {
        removeSelectedExtendedAttribute()
    }

    public func triggerClearQuarantineForTesting() {
        clearQuarantineClicked()
    }

    public func setOctalPermissionsForTesting(_ text: String) {
        permOctalField.stringValue = text
        handleOctalFieldChanged(text)
    }

    public func togglePermissionChipForTesting(roleIndex: Int, bitIndex: Int) {
        guard permChecks.indices.contains(roleIndex), permChecks[roleIndex].indices.contains(bitIndex) else { return }
        permCheckToggled(permChecks[roleIndex][bitIndex])
    }

    public func triggerApplyPermissionsForTesting() {
        applyPermissions()
    }

    public func setRemoteRecursiveScopeForTesting(_ scope: RemoteRecursiveScope) {
        switch scope {
        case .all:
            remoteRecursiveScopeControl.selectedIndex = 0
        case .filesOnly:
            remoteRecursiveScopeControl.selectedIndex = 1
        case .directoriesOnly:
            remoteRecursiveScopeControl.selectedIndex = 2
        }
        syncAddDirExecuteEnabledState()
    }

    public func setAddDirectoryExecuteBitForTesting(_ enabled: Bool) {
        addDirExecuteCheck.isChecked = enabled
    }

    public func setRemoteOwnershipForTesting(owner: String, group: String) {
        remoteOwnerField.stringValue = owner
        remoteGroupField.stringValue = group
    }

    public func triggerApplyRemoteOwnershipForTesting() {
        applyRemoteOwnership()
    }

    public func applyRemotePermissionsEnclosedForTesting() async -> OpResult? {
        guard let remoteCtx = remotePermissionContext,
            remoteCtx.supportsRecursiveChmod,
            let mode = resolveModeToApply()
        else {
            return nil
        }
        return await remoteCtx.onApplyPermissions(
            mode,
            true,
            selectedRemoteRecursiveScope,
            effectiveAddDirectoryExecuteBit
        )
    }

    public func applyRemoteOwnershipEnclosedForTesting() async -> OpResult? {
        guard let remoteCtx = remotePermissionContext,
            remoteCtx.supportsOwnershipChange,
            let onApplyOwnership = remoteCtx.onApplyOwnership,
            let spec = resolveRemoteOwnershipSpec()
        else {
            return nil
        }
        return await onApplyOwnership(spec.owner, spec.group, true, selectedRemoteRecursiveScope)
    }

    public func setCommentForTesting(_ text: String) {
        commentField.stringValue = text
    }

    public func triggerSaveCommentForTesting() {
        saveComment()
    }

    public func setCreatedDateForTesting(_ date: Date) {
        createdDatePicker.dateValue = date
        createdDatePickerChanged(createdDatePicker)
    }

    public func setModifiedDateForTesting(_ date: Date) {
        modifiedDatePicker.dateValue = date
        modifiedDatePickerChanged(modifiedDatePicker)
    }

    public func triggerApplyTimestampsForTesting() {
        applyTimestamps()
    }

    public func triggerHideExtensionForTesting(_ hidden: Bool) {
        hideExtensionCheck.isChecked = hidden
        applyHiddenExtension(hidden)
    }

    public func triggerApplyTagForTesting(_ tagName: String) {
        guard let pair = tagDotButtons.first(where: { $0.name == tagName }) else { return }
        applyTag(pair.button)
    }

    internal var copyPathButtonForTesting: GotooPillButton { copyPathBtn }
    internal var copyAllButtonForTesting: GotooPillButton { copyAllBtn }
    internal var timestampsTitleLabelForTesting: NSTextField { timestampsTitleLabel }
    internal var timestampsHintLabelForTesting: NSTextField { timestampsHintLabel }
    internal var createdDateLabelForTesting: NSTextField { createdDateLabel }
    internal var createdDatePickerForTesting: NSDatePicker { createdDatePicker }
    internal var modifiedDateLabelForTesting: NSTextField { modifiedDateLabel }
    internal var modifiedDatePickerForTesting: NSDatePicker { modifiedDatePicker }
    internal var applyTimestampsButtonForTesting: GotooPillButton { applyTimestampsBtn }
    internal var tagTitleLabelForTesting: NSTextField { tagTitleLabel }
    internal var tagTokenFieldForTesting: FinderTagTokenField { tagTokenField }
    internal var tagDotButtonsForTesting: [GotooHoverButton] { tagDotButtons.map(\.button) }
    internal var permissionChipsForTesting: [[GotooPillButton]] { permChecks }
    internal var lockedCheckForTesting: GotooCheckBox { lockedCheck }
    internal var hideExtensionCheckForTesting: GotooCheckBox { hideExtensionCheck }
    internal var infoCardForTesting: GotooCardView { infoCard }
    internal var multiInfoCardForTesting: GotooCardView { multiInfoCard }
    internal var metaCardForTesting: GotooCardView { metaCard }

    internal func triggerCopyPathForTesting() {
        copyPath()
    }

    public func triggerClearTagForTesting() {
        clearTag()
    }

    public func triggerCalculateRemoteSizeForTesting() {
        toggleRemoteSizeCalculation()
    }

    public func waitForPendingOperationsForTesting() async {
        while true {
            let currentMetadata = metadataTask
            let currentDirSize = dirSizeTask
            let currentRemoteSize = remoteSizeTask
            let currentWrites = Array(pendingWriteTasks.values)
            if currentMetadata == nil && currentDirSize == nil && currentRemoteSize == nil && currentWrites.isEmpty {
                break
            }
            if let currentMetadata {
                await currentMetadata.value
            }
            if let currentDirSize {
                await currentDirSize.value
            }
            if let currentRemoteSize {
                await currentRemoteSize.value
            }
            for writeTask in currentWrites {
                await writeTask.value
            }
        }
    }

    private func trackWriteTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                self?.pendingWriteTasks.removeValue(forKey: taskID)
            }
            await operation()
        }
        pendingWriteTasks[taskID] = task
    }

    @objc private func permCheckToggled(_ sender: GotooPillButton) {
        sender.isToggledOn.toggle()
        sender.applyTheme()
        isMixedPermissionsDisplay = false
        let mode = currentCheckMode()
        permCodeLabel.stringValue = FileService.formatPOSIXPermissions(mode)
        isUpdatingOctalField = true
        permOctalField.stringValue = String(format: "%04o", mode & 0o7777)
        isUpdatingOctalField = false
    }

    private func resolveModeToApply() -> Int? {
        let octalText = permOctalField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !octalText.isEmpty {
            guard let parsed = FileService.parseOctalPermissionString(octalText) else {
                setStatusHint(
                    GotooL10n.text(
                        "remotePerm.error.invalidOctalInput",
                        defaultValue: "Enter a valid 3-digit or 4-digit octal mode (e.g. 0755)."
                    ),
                    severity: .error
                )
                return nil
            }
            isMixedPermissionsDisplay = false
            currentSpecialBits = parsed & 0o7000
            syncChips(to: parsed)
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(parsed)
            return parsed
        }
        return currentCheckMode()
    }

    @objc private func applyPermissions() {
        guard !entries.isEmpty, let mode = resolveModeToApply() else { return }
        let remoteTargets = remoteEditableCandidateEntries
        let localTargets = localEditableEntries

        if !remoteTargets.isEmpty && remoteTargets.count == entries.count {
            guard let remoteCtx = remotePermissionContext else { return }
            let generation = selectionGeneration
            let formattedMode = FileService.formatPOSIXPermissions(mode)
            let wasApplyEnclosedEnabled = applyEnclosedBtn.isEnabled
            let targetCount = remoteTargets.count
            isWritingPermissions = true
            applyPermBtn.isEnabled = false
            applyEnclosedBtn.isEnabled = false
            permOctalField.isEnabled = false
            permOctalField.isEditable = false
            setPermissionChipsEnabled(false)
            setStatusHint(
                GotooL10n.text("fileInfo.status.applyingPermissions", defaultValue: "Updating remote permissions…"),
                severity: .info
            )

            trackWriteTask { [weak self] in
                let result = await remoteCtx.onApplyPermissions(mode, false, .all, false)
                guard let self else { return }
                let isSameSelection = (self.selectionGeneration == generation)
                if isSameSelection {
                    self.isWritingPermissions = false
                    self.applyPermBtn.isEnabled = true
                    self.applyEnclosedBtn.isEnabled = wasApplyEnclosedEnabled
                    self.permOctalField.isEnabled = true
                    self.permOctalField.isEditable = true
                    self.setPermissionChipsEnabled(true)
                }
                switch result {
                case .success:
                    if isSameSelection {
                        self.isMixedPermissionsDisplay = false
                        self.permCodeLabel.stringValue = formattedMode
                        self.isUpdatingOctalField = true
                        self.permOctalField.stringValue = String(format: "%04o", mode & 0o7777)
                        self.isUpdatingOctalField = false
                        let message: String
                        if targetCount > 1 {
                            message = String(
                                format: GotooL10n.text("fileInfo.status.permissionsUpdatedBatch", defaultValue: "Updated permissions for %d items: %@"),
                                targetCount,
                                formattedMode
                            )
                        } else {
                            message = String(
                                format: GotooL10n.text("fileInfo.status.permissionsUpdated", defaultValue: "Updated permissions: %@"),
                                formattedMode
                            )
                        }
                        self.setStatusHint(message, severity: .success)
                    }
                    self.onMetadataChanged?()
                case .failure(let err):
                    if isSameSelection {
                        self.setStatusHint(err.inlineSummary, severity: .error)
                    }
                }
            }
            return
        }

        let localURLs = localTargets.map(\.url)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let formattedMode = FileService.formatPOSIXPermissions(mode)
        let wasApplyEnclosedEnabled = applyEnclosedBtn.isEnabled
        isWritingPermissions = true
        applyPermBtn.isEnabled = false
        applyEnclosedBtn.isEnabled = false
        permOctalField.isEnabled = false
        permOctalField.isEditable = false
        setPermissionChipsEnabled(false)
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.applyingLocalPermissions",
                defaultValue: "Applying permissions…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> OpResult in
                if localURLs.count == 1 {
                    return FileService.setPOSIXPermissions(mode, for: localURLs[0])
                }
                return FileService.setPOSIXPermissions(mode, for: localURLs)
            }.value

            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingPermissions = false
                self.applyPermBtn.isEnabled = true
                self.applyEnclosedBtn.isEnabled = wasApplyEnclosedEnabled
                self.permOctalField.isEnabled = true
                self.permOctalField.isEditable = true
                self.setPermissionChipsEnabled(true)
            }
            switch result {
            case .success:
                if isSameSelection {
                    self.isMixedPermissionsDisplay = false
                    self.permCodeLabel.stringValue = formattedMode
                    self.isUpdatingOctalField = true
                    self.permOctalField.stringValue = String(format: "%04o", mode & 0o7777)
                    self.isUpdatingOctalField = false
                    let message: String
                    if localURLs.count > 1 {
                        message = String(
                            format: GotooL10n.text("fileInfo.status.permissionsUpdatedBatch", defaultValue: "Updated permissions for %d items: %@"),
                            localURLs.count,
                            formattedMode
                        )
                    } else {
                        message = GotooL10n.format("fileInfo.status.permissions_updated", defaultValue: "Permissions updated: %@", formattedMode)
                    }
                    self.setStatusHint(message, severity: .success)
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
        }
    }

    private var selectedRemoteRecursiveScope: RemoteRecursiveScope {
        switch remoteRecursiveScopeControl.selectedIndex {
        case 1:
            return .filesOnly
        case 2:
            return .directoriesOnly
        default:
            return .all
        }
    }

    private var effectiveAddDirectoryExecuteBit: Bool {
        selectedRemoteRecursiveScope != .filesOnly && addDirExecuteCheck.isChecked
    }

    private func syncAddDirExecuteEnabledState() {
        addDirExecuteCheck.isEnabled = showRemoteRecursiveOptions && selectedRemoteRecursiveScope != .filesOnly
    }

    private func localizedScopeSummary(_ scope: RemoteRecursiveScope) -> String {
        switch scope {
        case .all:
            return GotooL10n.text("fileInfo.permissions.scopeAll", defaultValue: "All")
        case .filesOnly:
            return GotooL10n.text("fileInfo.permissions.scopeFilesOnly", defaultValue: "Files Only")
        case .directoriesOnly:
            return GotooL10n.text("fileInfo.permissions.scopeDirectoriesOnly", defaultValue: "Directories Only")
        }
    }

    @objc private func applyPermissionsToEnclosedItems() {
        guard !entries.isEmpty else { return }
        let localFolders = localEditableEntries.filter(\.isEffectiveFolder)
        let remoteFolders = remoteEditableCandidateEntries.filter { $0.isEffectiveFolder && !$0.isSymlink }
        let isLocalRecursive = !localFolders.isEmpty && remoteEditableCandidateEntries.isEmpty
        let isRemoteRecursive =
            !remoteFolders.isEmpty
            && remoteEditableCandidateEntries.count == entries.count
            && (remotePermissionContext?.supportsRecursiveChmod == true)
        guard isLocalRecursive || isRemoteRecursive else { return }
        guard let mode = resolveModeToApply() else { return }
        let formattedMode = FileService.formatPOSIXPermissions(mode)
        let scope = selectedRemoteRecursiveScope
        let addDirExec = effectiveAddDirectoryExecuteBit
        let scopeTitle = localizedScopeSummary(scope)
        let folderURLs = localFolders.map(\.url)
        let confirmMessage: String
        if isRemoteRecursive {
            if remoteFolders.count == 1, let singleFolder = remoteFolders.first {
                confirmMessage = String(
                    format: GotooL10n.text(
                        "fileInfo.permissions.confirmRecursiveScopedSingle",
                        defaultValue: "Apply permissions %@ (%@) to \"%@\"? Symbolic links will be skipped."
                    ),
                    formattedMode,
                    scopeTitle,
                    singleFolder.name
                )
            } else {
                confirmMessage = String(
                    format: GotooL10n.text(
                        "fileInfo.permissions.confirmRecursiveScopedBatch",
                        defaultValue: "Apply permissions %@ (%@) to %d folders? Symbolic links will be skipped."
                    ),
                    formattedMode,
                    scopeTitle,
                    remoteFolders.count
                )
            }
        } else if localFolders.count == 1, let singleFolder = localFolders.first {
            confirmMessage = GotooL10n.format(
                "fileInfo.confirm.apply_enclosed_single",
                defaultValue: "Apply permissions %@ to all items inside “%@”? Symbolic links will be skipped automatically.",
                formattedMode,
                singleFolder.name
            )
        } else {
            confirmMessage = String(
                format: GotooL10n.text(
                    "fileInfo.permissions.confirmRecursiveBatch",
                    defaultValue: "Apply permissions %@ to all enclosed items in %d folders? Symbolic links will be skipped."
                ),
                formattedMode,
                localFolders.count
            )
        }
        let remoteCtx = remotePermissionContext
        let generation = selectionGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: GotooL10n.text("fileInfo.permissions.confirmRecursiveTitle", defaultValue: "Apply Permissions to Enclosed Items"),
                message: confirmMessage,
                confirmTitle: GotooL10n.text("fileInfo.permissions.confirmApply", defaultValue: "Apply"),
                cancelTitle: GotooL10n.text("fileInfo.permissions.confirmCancel", defaultValue: "Cancel"),
                style: .warning
            )
            guard confirmed else { return }
            let wasApplyPermEnabled = self.applyPermBtn.isEnabled
            let wasScopeEnabled = self.remoteRecursiveScopeControl.isEnabled
            if self.selectionGeneration == generation {
                self.isWritingPermissions = true
                self.applyPermBtn.isEnabled = false
                self.applyEnclosedBtn.isEnabled = false
                self.remoteRecursiveScopeControl.isEnabled = false
                self.addDirExecuteCheck.isEnabled = false
                self.setStatusHint(
                    GotooL10n.text("fileInfo.permissions.applyingRecursive", defaultValue: "Applying permissions recursively…"),
                    severity: .info
                )
            }

            let result: OpResult
            if isRemoteRecursive, let remoteCtx {
                result = await remoteCtx.onApplyPermissions(mode, true, scope, addDirExec)
            } else {
                result = await Task.detached(priority: .utility) {
                    if folderURLs.count == 1 {
                        return FileService.setPOSIXPermissions(mode, for: folderURLs[0], recursive: true)
                    }
                    return FileService.setPOSIXPermissions(mode, for: folderURLs, recursive: true)
                }.value
            }

            if self.selectionGeneration == generation {
                self.isWritingPermissions = false
                self.applyPermBtn.isEnabled = wasApplyPermEnabled
                self.applyEnclosedBtn.isEnabled = true
                self.remoteRecursiveScopeControl.isEnabled = wasScopeEnabled
                self.syncAddDirExecuteEnabledState()
                switch result {
                case .success:
                    let doneMsg = String(
                        format: GotooL10n.text("fileInfo.permissions.updatedRecursive", defaultValue: "Applied permissions recursively: %@"),
                        formattedMode
                    )
                    self.setStatusHint(doneMsg, severity: .success)
                case .failure(let err):
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
            self.onMetadataChanged?()
        }
    }

    private func resolveRemoteOwnershipSpec() -> NetworkService.RemoteOwnershipSpec? {
        let ownerText = remoteOwnerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupText = remoteGroupField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch NetworkService.validatedRemoteOwnershipSpec(
            owner: ownerText.isEmpty ? nil : ownerText,
            group: groupText.isEmpty ? nil : groupText
        ) {
        case .success(let spec):
            return spec
        case .failure(let err):
            setStatusHint(err.inlineSummary, severity: .error)
            return nil
        }
    }

    @objc private func applyRemoteOwnership() {
        guard !entries.isEmpty,
            !isWritingOwnership,
            let remoteCtx = remotePermissionContext,
            remoteCtx.supportsOwnershipChange,
            let onApplyOwnership = remoteCtx.onApplyOwnership,
            let spec = resolveRemoteOwnershipSpec()
        else {
            return
        }
        let targetCount = remoteEditableCandidateEntries.count
        let generation = selectionGeneration
        let wasEnclosedEnabled = applyOwnershipEnclosedBtn.isEnabled
        isWritingOwnership = true
        remoteOwnerField.isEnabled = false
        remoteOwnerField.isEditable = false
        remoteGroupField.isEnabled = false
        remoteGroupField.isEditable = false
        applyOwnershipBtn.isEnabled = false
        applyOwnershipEnclosedBtn.isEnabled = false
        setStatusHint(
            GotooL10n.text("fileInfo.ownership.applying", defaultValue: "Updating remote ownership…"),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let result = await onApplyOwnership(spec.owner, spec.group, false, .all)
            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingOwnership = false
                self.remoteOwnerField.isEnabled = true
                self.remoteOwnerField.isEditable = true
                self.remoteGroupField.isEnabled = true
                self.remoteGroupField.isEditable = true
                self.applyOwnershipBtn.isEnabled = true
                self.applyOwnershipEnclosedBtn.isEnabled = wasEnclosedEnabled
            }
            switch result {
            case .success:
                if isSameSelection {
                    let message: String
                    if targetCount > 1 {
                        message = String(
                            format: GotooL10n.text("fileInfo.ownership.updatedBatch", defaultValue: "Updated ownership for %d items: %@"),
                            targetCount,
                            spec.sshOwnershipArgument
                        )
                    } else {
                        message = String(
                            format: GotooL10n.text("fileInfo.ownership.updated", defaultValue: "Updated ownership: %@"),
                            spec.sshOwnershipArgument
                        )
                    }
                    self.setStatusHint(message, severity: .success)
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
        }
    }

    @objc private func applyRemoteOwnershipToEnclosedItems() {
        guard !entries.isEmpty,
            !isWritingOwnership,
            let remoteCtx = remotePermissionContext,
            remoteCtx.supportsOwnershipChange,
            let onApplyOwnership = remoteCtx.onApplyOwnership
        else {
            return
        }
        let remoteFolders = remoteEditableCandidateEntries.filter { $0.isEffectiveFolder && !$0.isSymlink }
        guard !remoteFolders.isEmpty else { return }
        guard let spec = resolveRemoteOwnershipSpec() else { return }

        let scope = selectedRemoteRecursiveScope
        let scopeTitle = localizedScopeSummary(scope)
        let confirmMessage: String
        if remoteFolders.count == 1, let singleFolder = remoteFolders.first {
            confirmMessage = String(
                format: GotooL10n.text(
                    "fileInfo.ownership.confirmRecursiveSingle",
                    defaultValue: "Apply ownership %@ (%@) to \"%@\"? Symbolic links will be skipped."
                ),
                spec.sshOwnershipArgument,
                scopeTitle,
                singleFolder.name
            )
        } else {
            confirmMessage = String(
                format: GotooL10n.text(
                    "fileInfo.ownership.confirmRecursiveBatch",
                    defaultValue: "Apply ownership %@ (%@) to %d folders? Symbolic links will be skipped."
                ),
                spec.sshOwnershipArgument,
                scopeTitle,
                remoteFolders.count
            )
        }

        let generation = selectionGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: GotooL10n.text("fileInfo.ownership.confirmRecursiveTitle", defaultValue: "Apply Ownership to Enclosed Items"),
                message: confirmMessage,
                confirmTitle: GotooL10n.text("fileInfo.permissions.confirmApply", defaultValue: "Apply"),
                cancelTitle: GotooL10n.text("fileInfo.permissions.confirmCancel", defaultValue: "Cancel"),
                style: .warning
            )
            guard confirmed else { return }
            let wasApplyEnabled = self.applyOwnershipBtn.isEnabled
            let wasScopeEnabled = self.remoteRecursiveScopeControl.isEnabled
            if self.selectionGeneration == generation {
                self.isWritingOwnership = true
                self.remoteOwnerField.isEnabled = false
                self.remoteOwnerField.isEditable = false
                self.remoteGroupField.isEnabled = false
                self.remoteGroupField.isEditable = false
                self.applyOwnershipBtn.isEnabled = false
                self.applyOwnershipEnclosedBtn.isEnabled = false
                self.remoteRecursiveScopeControl.isEnabled = false
                self.setStatusHint(
                    GotooL10n.text("fileInfo.ownership.applyingRecursive", defaultValue: "Applying remote ownership recursively…"),
                    severity: .info
                )
            }

            let result = await onApplyOwnership(spec.owner, spec.group, true, scope)
            if self.selectionGeneration == generation {
                self.isWritingOwnership = false
                self.remoteOwnerField.isEnabled = true
                self.remoteOwnerField.isEditable = true
                self.remoteGroupField.isEnabled = true
                self.remoteGroupField.isEditable = true
                self.applyOwnershipBtn.isEnabled = wasApplyEnabled
                self.applyOwnershipEnclosedBtn.isEnabled = true
                self.remoteRecursiveScopeControl.isEnabled = wasScopeEnabled
                switch result {
                case .success:
                    let doneMsg = String(
                        format: GotooL10n.text("fileInfo.ownership.updatedRecursive", defaultValue: "Applied ownership recursively: %@"),
                        spec.sshOwnershipArgument
                    )
                    self.setStatusHint(doneMsg, severity: .success)
                case .failure(let err):
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
            self.onMetadataChanged?()
        }
    }

    private func handleOpenWithSelection(index: Int) {
        let appIndex: Int
        if hasMixedOpenWithOption {
            guard index > 0 else {
                selectedOpenWithAppURL = nil
                changeAllBtn.isEnabled = false
                return
            }
            appIndex = index - 1
        } else {
            appIndex = index
        }
        guard let appURL = openWithAppURLs[safe: appIndex] else { return }
        selectedOpenWithAppURL = appURL
        changeAllBtn.isEnabled = cachedCommonContentTypeIdentifier != nil
        let appName = openWithAppDisplayNames[safe: appIndex] ?? appURL.deletingPathExtension().lastPathComponent
        setStatusHint(
            GotooL10n.format("fileInfo.status.open_with_selected", defaultValue: "Selected app: %@", appName),
            severity: .info
        )
    }

    @objc private func changeAllOpenWith() {
        guard let appURL = selectedOpenWithAppURL,
            let contentTypeID = cachedCommonContentTypeIdentifier,
            let contentType = UTType(contentTypeID),
            let primary = localEditableEntries.first
        else {
            return
        }
        let appIndex = openWithAppURLs.firstIndex(of: appURL)
        let appName = appIndex.flatMap { openWithAppDisplayNames[safe: $0] } ?? appURL.deletingPathExtension().lastPathComponent
        let kindName = primary.localizedKind
        let generation = selectionGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: GotooL10n.text("fileInfo.confirm.change_all_title", defaultValue: "Change All Default Apps"),
                message: GotooL10n.format(
                    "fileInfo.confirm.change_all_message",
                    defaultValue: "Change all similar “%@” documents to open with “%@”?",
                    kindName,
                    appName
                ),
                confirmTitle: GotooL10n.text("fileInfo.confirm.change_all_confirm", defaultValue: "Change All"),
                cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                style: .informational
            )
            guard confirmed else { return }
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType)
                guard self.selectionGeneration == generation else { return }
                self.scheduleBackgroundLoads(debounced: false)
                self.setStatusHint(
                    GotooL10n.format(
                        "fileInfo.status.change_all_succeeded",
                        defaultValue: "Changed all “%@” items to open with “%@”",
                        kindName,
                        appName
                    ),
                    severity: .success
                )
            } catch {
                guard self.selectionGeneration == generation else { return }
                self.setStatusHint(UserFacingErrorMapper.map(error).inlineSummary, severity: .error)
            }
        }
    }

    private func applyHiddenExtension(_ hidden: Bool) {
        let hideExtURLs =
            localEditableEntries
            .filter { (!$0.isDirectory || $0.isPackage) && !$0.fileExtension.isEmpty }
            .map(\.url)
        guard !hideExtURLs.isEmpty else { return }
        let generation = selectionGeneration
        let localURLs = localEditableEntries.map(\.url)
        isWritingHideExtension = true
        hideExtensionCheck.isEnabled = false
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.updatingHiddenExtension",
                defaultValue: "Updating extension visibility…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let writeOutcome = await Task.detached(priority: .utility) { () -> WriteRefreshResult in
                let result: OpResult =
                    hideExtURLs.count == 1
                    ? FileService.setHiddenExtension(hidden, for: hideExtURLs[0])
                    : FileService.setHiddenExtension(hidden, for: hideExtURLs)
                if case .success = result {
                    let refreshed = Self.loadRefreshedLocalEntries(for: localURLs)
                    return WriteRefreshResult(opResult: result, refreshedEntries: refreshed)
                }
                return WriteRefreshResult(opResult: result, refreshedEntries: [:])
            }.value

            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingHideExtension = false
                self.hideExtensionCheck.isEnabled = true
            }
            switch writeOutcome.opResult {
            case .success:
                if isSameSelection {
                    self.mergeRefreshedEntries(writeOutcome.refreshedEntries)
                    let message: String
                    if hideExtURLs.count > 1 {
                        message =
                            hidden
                            ? String(
                                format: GotooL10n.text("fileInfo.status.hiddenExtensionBatch", defaultValue: "Hidden extensions for %d items"),
                                hideExtURLs.count
                            )
                            : String(
                                format: GotooL10n.text("fileInfo.status.shownExtensionBatch", defaultValue: "Shown extensions for %d items"),
                                hideExtURLs.count
                            )
                    } else {
                        message =
                            hidden
                            ? GotooL10n.text("fileInfo.status.extension_hidden", defaultValue: "Extension hidden")
                            : GotooL10n.text("fileInfo.status.extension_shown", defaultValue: "Extension shown")
                    }
                    self.setStatusHint(message, severity: .success)
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.hideExtensionCheck.isChecked = !hidden
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
        }
    }

    private struct TimestampSummary: Sendable {
        let creationUniform: Date?
        let isMixedCreation: Bool
        let fallbackCreation: Date?
        let modificationUniform: Date?
        let isMixedModification: Bool
        let fallbackModification: Date?
    }

    nonisolated private static func summarizeTimestamps(
        creationDates: [Date?],
        modificationDates: [Date?]
    ) -> TimestampSummary {
        func summarize(_ dates: [Date?]) -> (uniform: Date?, isMixed: Bool, fallback: Date?) {
            var firstDate: Date?
            var firstSecond: Int64?
            var hasMissing = false
            var isMixed = false
            for maybeDate in dates {
                guard let date = maybeDate else {
                    hasMissing = true
                    if firstDate != nil {
                        isMixed = true
                    }
                    continue
                }
                let sec = Int64(date.timeIntervalSince1970)
                if let existingSecond = firstSecond {
                    if existingSecond != sec {
                        isMixed = true
                    }
                } else {
                    firstDate = date
                    firstSecond = sec
                    if hasMissing {
                        isMixed = true
                    }
                }
            }
            return (isMixed ? nil : firstDate, isMixed, firstDate)
        }

        let created = summarize(creationDates)
        let modified = summarize(modificationDates)
        return TimestampSummary(
            creationUniform: created.uniform,
            isMixedCreation: created.isMixed,
            fallbackCreation: created.fallback,
            modificationUniform: modified.uniform,
            isMixedModification: modified.isMixed,
            fallbackModification: modified.fallback
        )
    }

    private func syncTimestampsPickerAccessibility(showMixedCreated: Bool, showMixedModified: Bool) {
        let mixedSuffix = GotooL10n.text("fileInfo.timestamps.mixedBoth", defaultValue: "Multiple Values")
        let createdHelp =
            showMixedCreated
            ? GotooL10n.text(
                "fileInfo.timestamps.mixedCreatedHelp",
                defaultValue: "Selected items have different creation dates. Leave unchanged to keep each item's current creation date when applying."
            )
            : nil
        let modifiedHelp =
            showMixedModified
            ? GotooL10n.text(
                "fileInfo.timestamps.mixedModifiedHelp",
                defaultValue: "Selected items have different modification dates. Leave unchanged to keep each item's current modification date when applying."
            )
            : nil

        GotooAccessibilityHelpers.associateStatefulLabel(
            createdDateLabel,
            with: createdDatePicker,
            stateSuffix: showMixedCreated ? mixedSuffix : nil,
            help: createdHelp
        )
        GotooAccessibilityHelpers.associateStatefulLabel(
            modifiedDateLabel,
            with: modifiedDatePicker,
            stateSuffix: showMixedModified ? mixedSuffix : nil,
            help: modifiedHelp
        )
    }

    private func updateTimestampsHintLabel() {
        let showMixedCreated = hasMixedCreationDates && !didEditCreationDate
        let showMixedModified = hasMixedModificationDates && !didEditModificationDate
        let newHint: String
        if showMixedCreated && showMixedModified {
            newHint = GotooL10n.text("fileInfo.timestamps.mixedBoth", defaultValue: "Multiple Values")
        } else if showMixedCreated {
            newHint = GotooL10n.text("fileInfo.timestamps.mixedCreated", defaultValue: "Created: Multiple Values")
        } else if showMixedModified {
            newHint = GotooL10n.text("fileInfo.timestamps.mixedModified", defaultValue: "Modified: Multiple Values")
        } else {
            newHint = ""
        }
        let previousHint = timestampsHintLabel.stringValue
        let previousHidden = timestampsHintLabel.isHidden
        timestampsHintLabel.stringValue = newHint
        timestampsHintLabel.isHidden = newHint.isEmpty
        syncTimestampsPickerAccessibility(
            showMixedCreated: showMixedCreated,
            showMixedModified: showMixedModified
        )
        if previousHint != newHint || previousHidden != timestampsHintLabel.isHidden {
            layoutPersistentViews()
        }
    }

    private func applyTimestampSummaryToUI(_ summary: TimestampSummary, isEditable: Bool) {
        let now = Date()
        hasMixedCreationDates = summary.isMixedCreation
        hasMixedModificationDates = summary.isMixedModification
        didEditCreationDate = false
        didEditModificationDate = false
        loadedCreationDate = summary.creationUniform
        loadedModificationDate = summary.modificationUniform
        createdDatePicker.dateValue = summary.creationUniform ?? summary.fallbackCreation ?? now
        modifiedDatePicker.dateValue = summary.modificationUniform ?? summary.fallbackModification ?? now
        createdDatePicker.isEnabled = isEditable && !isWritingTimestamps
        modifiedDatePicker.isEnabled = isEditable && !isWritingTimestamps
        applyTimestampsBtn.isEnabled = isEditable && !isWritingTimestamps
        updateTimestampsHintLabel()
    }

    @objc private func createdDatePickerChanged(_ sender: NSDatePicker) {
        didEditCreationDate = true
        updateTimestampsHintLabel()
    }

    @objc private func modifiedDatePickerChanged(_ sender: NSDatePicker) {
        didEditModificationDate = true
        updateTimestampsHintLabel()
    }

    @objc private func applyTimestamps() {
        let localURLs = localEditableEntries.map(\.url)
        guard !localURLs.isEmpty else { return }

        let creationToApply: Date?
        if hasMixedCreationDates {
            creationToApply = didEditCreationDate ? createdDatePicker.dateValue : nil
        } else if didEditCreationDate || loadedCreationDate == nil
            || abs(createdDatePicker.dateValue.timeIntervalSince(loadedCreationDate ?? .distantPast)) >= 1.0
        {
            creationToApply = createdDatePicker.dateValue
        } else {
            creationToApply = nil
        }

        let modificationToApply: Date?
        if hasMixedModificationDates {
            modificationToApply = didEditModificationDate ? modifiedDatePicker.dateValue : nil
        } else if didEditModificationDate || loadedModificationDate == nil
            || abs(modifiedDatePicker.dateValue.timeIntervalSince(loadedModificationDate ?? .distantPast)) >= 1.0
        {
            modificationToApply = modifiedDatePicker.dateValue
        } else {
            modificationToApply = nil
        }

        guard creationToApply != nil || modificationToApply != nil else {
            setStatusHint(
                GotooL10n.text(
                    "fileInfo.status.timestampsNoChanges",
                    defaultValue: "Change Created or Modified date before applying."
                ),
                severity: .info
            )
            return
        }

        let generation = selectionGeneration
        isWritingTimestamps = true
        createdDatePicker.isEnabled = false
        modifiedDatePicker.isEnabled = false
        applyTimestampsBtn.isEnabled = false
        setStatusHint(
            GotooL10n.text("fileInfo.status.updatingTimestamps", defaultValue: "Updating timestamps…"),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> TimestampWriteRefreshResult in
                let result = FileService.setTimestamps(
                    localURLs,
                    creationDate: creationToApply,
                    modificationDate: modificationToApply
                )
                let refreshed = Self.loadRefreshedLocalEntries(for: localURLs)
                return TimestampWriteRefreshResult(result: result, refreshedEntries: refreshed)
            }.value

            guard let self else { return }
            if !outcome.result.applied.isEmpty {
                let undoLabel =
                    outcome.result.applied.count == 1
                    ? String(
                        format: GotooL10n.text("undo.label.updateTimestampsSingle", defaultValue: "Update Timestamps (%@)"),
                        outcome.result.applied[0].url.lastPathComponent
                    )
                    : String(
                        format: GotooL10n.text("undo.label.updateTimestampsBatch", defaultValue: "Update Timestamps (%d items)"),
                        outcome.result.applied.count
                    )
                AppState.shared.undoService.record(.timestampChanges(outcome.result.applied, label: undoLabel))
            }

            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingTimestamps = false
                self.mergeRefreshedEntries(outcome.refreshedEntries)
                let refreshedLocal = self.localEditableEntries
                let refreshedSummary = Self.summarizeTimestamps(
                    creationDates: refreshedLocal.map(\.creationDate),
                    modificationDates: refreshedLocal.map(\.modificationDate)
                )
                self.applyTimestampSummaryToUI(refreshedSummary, isEditable: !refreshedLocal.isEmpty)

                if outcome.result.hasFailures {
                    let firstFailure = outcome.result.failures.first ?? ""
                    let message: String
                    if outcome.result.applied.isEmpty {
                        message = firstFailure
                    } else {
                        message = String(
                            format: GotooL10n.text(
                                "fileInfo.status.timestampsPartialFailure",
                                defaultValue: "Updated %d items; failed: %@"
                            ),
                            outcome.result.applied.count,
                            firstFailure
                        )
                    }
                    self.setStatusHint(message, severity: .error)
                } else {
                    let message: String
                    if outcome.result.applied.count > 1 {
                        message = String(
                            format: GotooL10n.text(
                                "fileInfo.status.timestampsUpdatedBatch",
                                defaultValue: "Updated timestamps for %d items"
                            ),
                            outcome.result.applied.count
                        )
                    } else {
                        message = GotooL10n.text(
                            "fileInfo.status.timestampsUpdated",
                            defaultValue: "Updated timestamps"
                        )
                    }
                    self.setStatusHint(message, severity: .success)
                }
            }
            if !outcome.result.applied.isEmpty {
                self.onMetadataChanged?()
            }
        }
    }

    @objc private func saveComment() {
        let localURLs = localEditableEntries.map(\.url)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let commentText = commentField.stringValue
        isWritingComment = true
        commentField.isEnabled = false
        saveCommentBtn.isEnabled = false
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.savingComment",
                defaultValue: "Saving Finder comment…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> OpResult in
                if localURLs.count == 1 {
                    return FileService.writeFinderComment(commentText, for: localURLs[0])
                }
                return FileService.writeFinderComment(commentText, for: localURLs)
            }.value

            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingComment = false
                self.commentField.isEnabled = true
                self.saveCommentBtn.isEnabled = true
            }
            switch result {
            case .success:
                if isSameSelection {
                    let message: String
                    if localURLs.count > 1 {
                        message = String(
                            format: GotooL10n.text("fileInfo.status.commentSavedBatch", defaultValue: "Saved Finder comment for %d items"),
                            localURLs.count
                        )
                    } else {
                        message = GotooL10n.text("fileInfo.status.comment_saved", defaultValue: "Finder comment saved")
                    }
                    self.setStatusHint(message, severity: .success)
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
        }
    }

    private func applyLockState(_ locked: Bool) {
        let localURLs = localEditableEntries.map(\.url)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let entryCountAtStart = entries.count
        isWritingLock = true
        lockedCheck.isEnabled = false
        setStatusHint(
            locked
                ? GotooL10n.text("fileInfo.status.lockingItems", defaultValue: "Locking items…")
                : GotooL10n.text("fileInfo.status.unlockingItems", defaultValue: "Unlocking items…"),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> OpResult in
                FileService.setLocked(locked, for: localURLs)
            }.value

            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingLock = false
                self.lockedCheck.isEnabled = true
            }
            switch result {
            case .success:
                if isSameSelection {
                    let message =
                        locked
                        ? (entryCountAtStart > 1
                            ? GotooL10n.format("fileInfo.status.locked_all", defaultValue: "Locked all %lld items", Int64(localURLs.count))
                            : GotooL10n.text("fileInfo.status.locked_single", defaultValue: "File locked"))
                        : (entryCountAtStart > 1
                            ? GotooL10n.format("fileInfo.status.unlocked_all", defaultValue: "Unlocked all %lld items", Int64(localURLs.count))
                            : GotooL10n.text("fileInfo.status.unlocked_single", defaultValue: "File unlocked"))
                    self.setStatusHint(message, severity: .success)
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.lockedCheck.isChecked = !locked
                    self.setStatusHint(err.inlineSummary, severity: .error)
                }
            }
        }
    }

    nonisolated private static func loadRefreshedLocalEntries(for urls: [URL]) -> [URL: FileEntry] {
        var refreshed: [URL: FileEntry] = [:]
        refreshed.reserveCapacity(urls.count)
        for url in urls where url.isFileURL {
            refreshed[url] = FileService.makeEntry(for: url)
        }
        return refreshed
    }

    private func mergeRefreshedEntries(_ refreshedByURL: [URL: FileEntry]) {
        guard !refreshedByURL.isEmpty else { return }
        entries = entries.map { item in
            guard !item.isRemote && !item.isArchiveMember && item.url.isFileURL,
                let updated = refreshedByURL[item.url]
            else {
                return item
            }
            return updated
        }
    }

    private func setTagControlsEnabled(_ enabled: Bool) {
        for pair in tagDotButtons {
            pair.button.isEnabled = enabled
        }
        tagTokenField.isEnabled = enabled
        clearTagBtn.isEnabled = enabled
    }

    private func refreshTagUI() {
        let localEntries = localEditableEntries
        let hasLocal = !localEntries.isEmpty
        for pair in tagDotButtons {
            let state = hasLocal ? FileService.tagState(for: pair.name, in: localEntries) : .off
            pair.button.isEnabled = hasLocal && !isWritingTags
            pair.button.tagSelectionState = state
            pair.button.tagRingColor = pair.color
            switch state {
            case .on: pair.button.setAccessibilityValue(GotooL10n.text("common.accessibility.selected", defaultValue: "Selected"))
            case .mixed: pair.button.setAccessibilityValue(GotooL10n.text("common.accessibility.partially_selected", defaultValue: "Partially selected"))
            case .off: pair.button.setAccessibilityValue(GotooL10n.text("common.accessibility.unselected", defaultValue: "Not selected"))
            }
        }
        let common = FileService.commonTagNames(in: localEntries)
        previousCommonTags = common
        tagTokenField.isEnabled = hasLocal && !isWritingTags
        tagTokenField.setTags(common)
        clearTagBtn.isEnabled = hasLocal && !isWritingTags && localEntries.contains { !$0.tagNames.isEmpty }
    }

    private func reportTagOperation(_ report: FileService.FinderTagOperationReport) {
        if report.hasFailures {
            setStatusHint(
                GotooL10n.format(
                    "fileInfo.status.tag_partial_failure",
                    defaultValue: "Some tags failed to save (%lld succeeded): %@",
                    Int64(report.affectedCount),
                    report.failures.first ?? ""
                ),
                severity: .error
            )
            return
        }
        let message: String
        switch report.action {
        case .added(let name):
            message =
                entries.count > 1
                ? GotooL10n.format("fileInfo.status.tag_added_multi", defaultValue: "Added tag “%@” to %lld items", name, Int64(report.affectedCount))
                : GotooL10n.format("fileInfo.status.tag_added_single", defaultValue: "Added tag “%@”", name)
        case .removed(let name):
            message =
                entries.count > 1
                ? GotooL10n.format("fileInfo.status.tag_removed_multi", defaultValue: "Removed tag “%@” from %lld items", name, Int64(report.affectedCount))
                : GotooL10n.format("fileInfo.status.tag_removed_single", defaultValue: "Removed tag “%@”", name)
        case .updated:
            message =
                entries.count > 1
                ? GotooL10n.format("fileInfo.status.tags_updated_multi", defaultValue: "Updated tags on %lld items", Int64(report.affectedCount))
                : GotooL10n.text("fileInfo.status.tags_updated_single", defaultValue: "Tags updated")
        case .cleared:
            message =
                entries.count > 1
                ? GotooL10n.format("fileInfo.status.tags_cleared_multi", defaultValue: "Cleared tags on %lld items", Int64(report.affectedCount))
                : GotooL10n.text("fileInfo.status.tags_cleared_single", defaultValue: "Tags cleared")
        }
        setStatusHint(message, severity: .success)
    }

    @objc private func applyTag(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let skipped = entries.count - localURLs.count
        isWritingTags = true
        setTagControlsEnabled(false)
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.updatingTags",
                defaultValue: "Updating tags…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> TagWriteRefreshResult in
                let report = FileService.toggleFinderTag(name, for: localURLs, skippedExternalCount: skipped)
                let refreshed = Self.loadRefreshedLocalEntries(for: localURLs)
                return TagWriteRefreshResult(report: report, refreshedEntries: refreshed)
            }.value

            guard let self else { return }
            if case .added(let addedName) = outcome.report.action {
                AppState.shared.recordUsedTags([addedName])
            }
            if self.selectionGeneration == generation {
                self.isWritingTags = false
                self.mergeRefreshedEntries(outcome.refreshedEntries)
                self.refreshTagUI()
                self.reportTagOperation(outcome.report)
            }
            self.onMetadataChanged?()
        }
    }

    private func commitTokenFieldTags(_ newTags: [String]) {
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let skipped = entries.count - localURLs.count
        let capturedPreviousCommon = previousCommonTags
        isWritingTags = true
        setTagControlsEnabled(false)
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.updatingTags",
                defaultValue: "Updating tags…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> TagWriteRefreshResult in
                let report = FileService.applyTokenFieldChanges(
                    previousCommonTags: capturedPreviousCommon,
                    newTags: newTags,
                    to: localURLs,
                    skippedExternalCount: skipped
                )
                let refreshed = Self.loadRefreshedLocalEntries(for: localURLs)
                return TagWriteRefreshResult(report: report, refreshedEntries: refreshed)
            }.value

            guard let self else { return }
            AppState.shared.recordUsedTags(newTags)
            if self.selectionGeneration == generation {
                self.isWritingTags = false
                self.mergeRefreshedEntries(outcome.refreshedEntries)
                self.refreshTagUI()
                self.reportTagOperation(outcome.report)
            }
            self.onMetadataChanged?()
        }
    }

    @objc private func clearTag() {
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let skipped = entries.count - localURLs.count
        isWritingTags = true
        setTagControlsEnabled(false)
        setStatusHint(
            GotooL10n.text(
                "fileInfo.status.clearingTags",
                defaultValue: "Clearing tags…"
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> TagWriteRefreshResult in
                let report = FileService.clearFinderTags(for: localURLs, skippedExternalCount: skipped)
                let refreshed = Self.loadRefreshedLocalEntries(for: localURLs)
                return TagWriteRefreshResult(report: report, refreshedEntries: refreshed)
            }.value

            guard let self else { return }
            if self.selectionGeneration == generation {
                self.isWritingTags = false
                self.mergeRefreshedEntries(outcome.refreshedEntries)
                self.refreshTagUI()
                self.reportTagOperation(outcome.report)
            }
            self.onMetadataChanged?()
        }
    }

    @objc private func copyPath() {
        guard let currentEntry = entries.first else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentEntry.url.path, forType: .string)
        setStatusHint(GotooL10n.text("fileInfo.status.path_copied", defaultValue: "File path copied"), severity: .success)
    }

    @objc private func copyAllPaths() {
        guard !entries.isEmpty else { return }
        let joined = entries.map(\.url.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(joined, forType: .string)
        setStatusHint(
            GotooL10n.format("fileInfo.status.paths_copied", defaultValue: "Copied %lld paths", Int64(entries.count)),
            severity: .success
        )
    }

    @objc private func openHash() {
        guard let currentEntry = entries.first else { return }
        onCalculateHash?(currentEntry)
    }

    @objc private func closeWin() {
        window?.close()
    }

    public override func cancelOperation(_ sender: Any?) {
        window?.close()
    }

    private func commitRename() {
        guard let currentEntry = entries.first else { return }
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != currentEntry.name {
            let newURL = currentEntry.url.deletingLastPathComponent().appendingPathComponent(trimmed)
            onRenamed?(currentEntry, trimmed)
            let generation = selectionGeneration
            trackWriteTask { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                let updated: FileEntry? = await Task.detached(priority: .utility) {
                    guard FileManager.default.fileExists(atPath: newURL.path) else { return nil }
                    return FileService.makeEntry(for: newURL)
                }.value
                guard let self, self.selectionGeneration == generation, let updated else { return }
                self.entry = updated
                self.pathValLabel.stringValue = updated.url.path
            }
            window?.title =
                isInspectorMode
                ? String(format: GotooL10n.text("fileInfo.inspector.titleSingle", defaultValue: "%@ Inspector"), trimmed)
                : GotooL10n.format("fileInfo.title.single", defaultValue: "%@ Info", trimmed)
        }
        window?.makeFirstResponder(nil)
    }

    private func applyExtendedAttributesSnapshot(_ snapshot: ExtendedAttributesSnapshot) {
        guard snapshot.isApplicable else {
            xattrAttributes = []
            selectedXattrName = nil
            xattrTotalCount = 0
            xattrQuarantinedItemCount = 0
            xattrHasLocalDirectory = false
            syncExtendedAttributesUI()
            layoutPersistentViews()
            return
        }

        xattrAttributes = snapshot.singleAttributes
        xattrTotalCount = snapshot.totalAttributeCount
        xattrQuarantinedItemCount = snapshot.quarantinedItemCount
        xattrHasLocalDirectory = snapshot.hasLocalDirectory

        if let currentName = selectedXattrName, xattrAttributes.contains(where: { $0.name == currentName }) {
            // Preserve current selection across refreshes
        } else {
            selectedXattrName = xattrAttributes.first?.name
        }

        syncExtendedAttributesUI()
        layoutPersistentViews()
        rebuildKeyViewLoop()
    }

    private func syncExtendedAttributesUI() {
        if xattrTotalCount > 0 {
            xattrToggleBtn.title = String(
                format: GotooL10n.text("fileInfo.xattr.titleWithCount", defaultValue: "Extended Attributes (%d)"),
                xattrTotalCount
            )
        } else {
            xattrToggleBtn.title = GotooL10n.text("fileInfo.xattr.title", defaultValue: "Extended Attributes")
        }
        xattrToggleBtn.symbolName = isXattrExpanded ? "chevron.down" : "chevron.right"
        xattrToggleBtn.invalidateIntrinsicContentSize()
        xattrToggleBtn.needsDisplay = true

        clearQuarantineBtn.isEnabled = !isWritingXattr && xattrQuarantinedItemCount > 0
        clearQuarantineBtn.invalidateIntrinsicContentSize()
        clearQuarantineBtn.needsDisplay = true

        if isMultiSelectionMode {
            let itemCount = localEditableEntries.count
            if xattrQuarantinedItemCount > 0 {
                xattrMultiSummaryLabel.stringValue = String(
                    format: GotooL10n.text(
                        "fileInfo.xattr.multiSummaryQuarantined",
                        defaultValue: "%d extended attributes across %d items · %d quarantined"
                    ),
                    xattrTotalCount,
                    itemCount,
                    xattrQuarantinedItemCount
                )
            } else if xattrTotalCount > 0 {
                xattrMultiSummaryLabel.stringValue = String(
                    format: GotooL10n.text(
                        "fileInfo.xattr.multiSummary",
                        defaultValue: "%d extended attributes across %d items"
                    ),
                    xattrTotalCount,
                    itemCount
                )
            } else {
                xattrMultiSummaryLabel.stringValue = String(
                    format: GotooL10n.text(
                        "fileInfo.xattr.multiSummaryEmpty",
                        defaultValue: "No extended attributes across %d items"
                    ),
                    itemCount
                )
            }
            xattrTableAdapter.attributes = []
            xattrTableView.reloadData()
            xattrPreviewTextView.string = ""
            xattrCopyValueBtn.isEnabled = false
            xattrRemoveBtn.isEnabled = false
            return
        }

        xattrTableAdapter.attributes = xattrAttributes
        xattrTableView.reloadData()

        if let selectedName = selectedXattrName,
            let idx = xattrAttributes.firstIndex(where: { $0.name == selectedName })
        {
            xattrTableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        } else if !xattrAttributes.isEmpty {
            selectedXattrName = xattrAttributes[0].name
            xattrTableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else {
            xattrTableView.deselectAll(nil)
        }
        updateExtendedAttributePreview()
    }

    private func selectedExtendedAttribute() -> ExtendedAttributesService.AttributeEntry? {
        if let name = selectedXattrName,
            let match = xattrAttributes.first(where: { $0.name == name })
        {
            return match
        }
        let row = xattrTableView.selectedRow
        if row >= 0 && row < xattrAttributes.count {
            return xattrAttributes[row]
        }
        return nil
    }

    private func handleExtendedAttributeSelectionChanged(index: Int) {
        if index >= 0 && index < xattrAttributes.count {
            selectedXattrName = xattrAttributes[index].name
        } else {
            selectedXattrName = nil
        }
        updateExtendedAttributePreview()
    }

    private func updateExtendedAttributePreview() {
        guard let selected = selectedExtendedAttribute() else {
            xattrPreviewTextView.string = ""
            xattrCopyValueBtn.isEnabled = false
            xattrRemoveBtn.isEnabled = false
            return
        }
        xattrPreviewTextView.string = selected.decodedValue?.previewText ?? ""
        xattrCopyValueBtn.isEnabled = !xattrPreviewTextView.string.isEmpty
        xattrRemoveBtn.isEnabled = !isWritingXattr
    }

    @objc private func toggleExtendedAttributesSection() {
        guard isXattrSectionApplicable else { return }
        isXattrExpanded.toggle()
        syncExtendedAttributesUI()
        layoutPersistentViews()
        rebuildKeyViewLoop()
    }

    @objc private func copySelectedExtendedAttributeValue() {
        guard let selected = selectedExtendedAttribute() else { return }
        let valueText = selected.decodedValue?.previewText ?? ""
        guard !valueText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(valueText, forType: .string)
        setStatusHint(
            String(
                format: GotooL10n.text("fileInfo.xattr.statusCopied", defaultValue: "Copied value for %@"),
                selected.name
            ),
            severity: .success
        )
    }

    @objc private func removeSelectedExtendedAttribute() {
        guard !isWritingXattr,
            let selected = selectedExtendedAttribute(),
            localEditableEntries.count == 1,
            let targetURL = localEditableEntries.first?.url
        else {
            return
        }

        if selected.isQuarantine {
            clearQuarantineClicked()
            return
        }

        let generation = selectionGeneration
        let attrName = selected.name
        isWritingXattr = true
        xattrRemoveBtn.isEnabled = false
        clearQuarantineBtn.isEnabled = false
        setStatusHint(
            String(
                format: GotooL10n.text("fileInfo.xattr.statusRemoving", defaultValue: "Removing %@…"),
                attrName
            ),
            severity: .info
        )

        trackWriteTask { [weak self] in
            let result = await Task.detached(priority: .utility) {
                ExtendedAttributesService.removeAttribute(named: attrName, at: targetURL)
            }.value

            guard let self else { return }
            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingXattr = false
            }
            switch result {
            case .success:
                if isSameSelection {
                    self.setStatusHint(
                        String(
                            format: GotooL10n.text(
                                "fileInfo.xattr.statusRemoved",
                                defaultValue: "Removed extended attribute %@"
                            ),
                            attrName
                        ),
                        severity: .success
                    )
                    self.scheduleBackgroundLoads(debounced: false)
                }
                self.onMetadataChanged?()
            case .failure(let failure):
                if isSameSelection {
                    self.updateExtendedAttributePreview()
                    self.clearQuarantineBtn.isEnabled = self.xattrQuarantinedItemCount > 0
                    self.setStatusHint(
                        String(
                            format: GotooL10n.text(
                                "fileInfo.xattr.statusRemoveFailed",
                                defaultValue: "Failed to remove %@: %@"
                            ),
                            attrName,
                            failure.message
                        ),
                        severity: .error
                    )
                }
            }
        }
    }

    private func requestQuarantineConfirmation(
        itemCount: Int,
        includesDirectory: Bool
    ) async -> QuarantineConfirmationChoice {
        if let hook = quarantineConfirmationHandlerForTesting {
            return hook(itemCount, includesDirectory)
        }

        let cancelTitle = GotooL10n.text("common.cancel", defaultValue: "Cancel")
        let alertTitle = GotooL10n.text(
            "fileInfo.xattr.confirmQuarantineTitle",
            defaultValue: "Clear Gatekeeper Quarantine?"
        )
        if includesDirectory {
            let dirMessage = GotooL10n.text(
                "fileInfo.xattr.confirmQuarantineDirMessage",
                defaultValue: """
                    Removing com.apple.quarantine bypasses macOS Gatekeeper security checks. \
                    Only proceed if you trust this source. Clearing recursively skips symbolic links.
                    """
            )
            let clearRecursivelyTitle = GotooL10n.text(
                "fileInfo.xattr.clearRecursively",
                defaultValue: "Clear Recursively"
            )
            let clearFolderOnlyTitle = GotooL10n.text(
                "fileInfo.xattr.clearFolderOnly",
                defaultValue: "Clear Folder Only"
            )
            let response = await WindowSheetCoordinator.presentAlert(
                in: window,
                title: alertTitle,
                message: dirMessage,
                buttons: [clearRecursivelyTitle, clearFolderOnlyTitle, cancelTitle],
                style: .warning,
                destructiveButtonIndices: [0, 1]
            )
            switch response {
            case .alertFirstButtonReturn:
                return .clearRecursive
            case .alertSecondButtonReturn:
                return .clearTopLevel
            default:
                return .cancel
            }
        }

        let itemMessage: String
        if itemCount > 1 {
            itemMessage = String(
                format: GotooL10n.text(
                    "fileInfo.xattr.confirmQuarantineMultiMessage",
                    defaultValue:
                        "Removing com.apple.quarantine bypasses macOS Gatekeeper security checks for these %d items. Only proceed if you trust the source."
                ),
                itemCount
            )
        } else {
            itemMessage = GotooL10n.text(
                "fileInfo.xattr.confirmQuarantineSingleMessage",
                defaultValue:
                    "Removing com.apple.quarantine bypasses macOS Gatekeeper security checks for this item. Only proceed if you trust the source."
            )
        }
        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: alertTitle,
            message: itemMessage,
            confirmTitle: GotooL10n.text("fileInfo.xattr.clearQuarantine", defaultValue: "Clear Quarantine"),
            cancelTitle: cancelTitle,
            style: .warning,
            isDestructive: true
        )
        return confirmed ? .clearTopLevel : .cancel
    }

    @objc private func clearQuarantineClicked() {
        guard !isWritingXattr, isXattrSectionApplicable else { return }
        let targetURLs = localEditableEntries.map(\.url)
        guard !targetURLs.isEmpty else { return }

        let includesDirectory = xattrHasLocalDirectory
        let generation = selectionGeneration

        trackWriteTask { [weak self] in
            guard let self else { return }
            let choice = await self.requestQuarantineConfirmation(
                itemCount: targetURLs.count,
                includesDirectory: includesDirectory
            )
            guard choice != .cancel else { return }
            guard self.selectionGeneration == generation else { return }

            let recursive = (choice == .clearRecursive)
            self.isWritingXattr = true
            self.clearQuarantineBtn.isEnabled = false
            self.xattrRemoveBtn.isEnabled = false
            self.setStatusHint(
                GotooL10n.text(
                    "fileInfo.xattr.statusClearingQuarantine",
                    defaultValue: "Clearing Gatekeeper quarantine…"
                ),
                severity: .info
            )

            let report = await Task.detached(priority: .utility) {
                ExtendedAttributesService.clearQuarantine(at: targetURLs, recursive: recursive)
            }.value

            let isSameSelection = (self.selectionGeneration == generation)
            if isSameSelection {
                self.isWritingXattr = false
                let severity: StatusSeverity =
                    report.hasFailures ? .error : (report.clearedCount > 0 ? .success : .info)
                self.setStatusHint(report.summaryMessage, severity: severity)
                self.scheduleBackgroundLoads(debounced: false)
            }
            if report.clearedCount > 0 {
                self.onMetadataChanged?()
            }
        }
    }

    private func circleImage(color: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: size - 2, height: size - 2)).fill()
            return true
        }
    }
}

@MainActor
private final class FileInfoXattrTableAdapter: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let nameColumnID = NSUserInterfaceItemIdentifier("xattrNameSize")

    var attributes: [ExtendedAttributesService.AttributeEntry] = []
    var onSelectIndex: ((Int) -> Void)?

    func numberOfRows(in tableView: NSTableView) -> Int {
        attributes.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < attributes.count else { return nil }
        let entry = attributes[row]
        let cell = Reuse.cell(tableView, FileInfoXattrRowCell.self)
        cell.configure(entry: entry)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tableView = notification.object as? NSTableView else { return }
        onSelectIndex?(tableView.selectedRow)
    }
}

@MainActor
private final class FileInfoXattrRowCell: NSTableCellView {
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        alignment: .left,
        lineBreakMode: .byTruncatingMiddle
    )
    private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        alignment: .right,
        lineBreakMode: .byTruncatingTail
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(nameLabel)
        addSubview(sizeLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        let sizeW = min(max(52, ceil(sizeLabel.intrinsicContentSize.width) + 4), bounds.width * 0.38)
        sizeLabel.frame = NSRect(x: bounds.width - sizeW - 8, y: 0, width: sizeW, height: h)
        nameLabel.frame = NSRect(x: 8, y: 0, width: max(40, sizeLabel.frame.minX - 14), height: h)
    }

    func configure(entry: ExtendedAttributesService.AttributeEntry) {
        let theme = AppState.shared.resolvedTheme
        nameLabel.font = DesignTokens.fontSmall(11)
        sizeLabel.font = DesignTokens.fontMonoDigits(10.5)
        nameLabel.stringValue = entry.name
        nameLabel.toolTip = entry.name
        nameLabel.textColor = entry.isQuarantine ? theme.warning : theme.inkPrimary
        sizeLabel.stringValue = "\(entry.byteSize) B"
        sizeLabel.textColor = theme.inkTertiary
        needsLayout = true
    }
}

// MARK: - 2. 传输文件冲突解决窗口

public enum ConflictDecision: Sendable {
    case overwrite
    case resume
    case keepBoth
    case skip
    case merge
    case overwriteIfNewer
    case overwriteIfDifferentSize
    case overwriteIfLarger
    case cancel
}

@MainActor
public final class ConflictResolutionWindowController: GotooAccessibleWindowController, GotooThemeable, TextScaleResponsive {

    private struct ConflictCardViews {
        let card: BackgroundView
        let badgeLabel: NSTextField
        let iconView: NSImageView
        let nameLabel: NSTextField
        let metaLabel: NSTextField
        let isNewer: Bool
    }

    private struct ActionButtonSpec {
        let button: GotooPillButton
        let baseWidth: CGFloat
    }

    private static let conditionalChoices: [(decision: ConflictDecision, policy: ConflictPolicy, option: ConflictPolicyOption)] = [
        (.overwriteIfNewer, .overwriteIfNewer, .overwriteIfNewer),
        (.overwriteIfDifferentSize, .overwriteIfDifferentSize, .overwriteIfDifferentSize),
        (.overwriteIfLarger, .overwriteIfLarger, .overwriteIfLarger),
    ]

    private var decision: ConflictDecision = .skip
    private var didFinish = false
    private let sourceEntry: FileEntry
    private let existingEntry: FileEntry
    private let isDirectoryConflict: Bool
    private let hasWideButtonSet: Bool
    private let hasRemainingConflicts: Bool
    private let movesReplacedToTrash: Bool
    private let conditionalRuleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("conflict.conditional.label", defaultValue: "Conditional Rule"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let conditionalRulePopUp = GotooPopUpButton(frame: .zero)
    private let applyConditionalButton = GotooPillButton(
        title: GotooL10n.text("conflict.conditional.applyButton", defaultValue: "Apply Rule"),
        style: .neutral
    )
    private let conditionalPreviewLabel: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = DesignTokens.fontSmall(11)
        label.alignment = .left
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        return label
    }()
    private let applyAllCheck = GotooCheckBox(
        title: GotooL10n.text("conflict.applyAll.default", defaultValue: "Apply to all remaining conflicts"),
        isChecked: false
    )
    private let replaceTrashHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "conflict.replace.trashHint",
            defaultValue: "Replacing moves the existing item to the Trash so Undo can restore it."
        ),
        font: DesignTokens.fontSmall(11),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private var headerLabel: NSTextField?
    private var conflictCardViews: [ConflictCardViews] = []
    private var actionButtonSpecs: [ActionButtonSpec] = []

    internal var applyAllCheckForTesting: GotooCheckBox { applyAllCheck }
    internal var conflictCardsForTesting: [BackgroundView] { conflictCardViews.map(\.card) }
    internal var conflictCardBadgeTextsForTesting: [String] { conflictCardViews.map(\.badgeLabel.stringValue) }
    internal var conflictCardIsNewerFlagsForTesting: [Bool] { conflictCardViews.map(\.isNewer) }
    internal var actionButtonsForTesting: [GotooPillButton] { actionButtonSpecs.map(\.button) }
    internal var replaceButtonForTesting: GotooPillButton? { actionButtonSpecs.last?.button }
    internal var replaceTrashHintLabelForTesting: NSTextField { replaceTrashHintLabel }
    internal var headerLabelForTesting: NSTextField? { headerLabel }
    internal var conditionalRuleLabelForTesting: NSTextField { conditionalRuleLabel }
    internal var conditionalRulePopUpForTesting: GotooPopUpButton { conditionalRulePopUp }
    internal var applyConditionalButtonForTesting: GotooPillButton { applyConditionalButton }
    internal var conditionalPreviewLabelForTesting: NSTextField { conditionalPreviewLabel }
    internal var selectedDecisionForTesting: ConflictDecision { decision }

    public static func presentSheet(
        in hostWindow: NSWindow?,
        source: URL,
        existing: URL,
        remainingCount: Int,
        movesReplacedToTrash: Bool = true
    ) async -> (decision: ConflictDecision, applyToAll: Bool) {
        let srcEntry = FileService.makeEntry(for: source)
        let dstEntry = FileService.makeEntry(for: existing)
        return await presentSheet(
            in: hostWindow,
            sourceEntry: srcEntry,
            existingEntry: dstEntry,
            remainingCount: remainingCount,
            allowMerge: srcEntry.isDirectory && dstEntry.isDirectory,
            movesReplacedToTrash: movesReplacedToTrash
        )
    }

    public static func presentSheet(
        in hostWindow: NSWindow?,
        sourceEntry: FileEntry,
        existingEntry: FileEntry,
        remainingCount: Int,
        allowMerge: Bool? = nil,
        allowResume: Bool = false,
        movesReplacedToTrash: Bool = true
    ) async -> (decision: ConflictDecision, applyToAll: Bool) {
        let canMerge = allowMerge ?? (sourceEntry.isDirectory && existingEntry.isDirectory)
        let canResume = allowResume && !sourceEntry.isDirectory && !existingEntry.isDirectory
        let ctrl = ConflictResolutionWindowController(
            sourceEntry: sourceEntry,
            existingEntry: existingEntry,
            remainingCount: remainingCount,
            allowMerge: canMerge,
            allowResume: canResume,
            movesReplacedToTrash: movesReplacedToTrash
        )
        if let win = ctrl.window {
            let response = await WindowSheetCoordinator.presentCustomSheet(win, in: hostWindow)
            if response == .cancel && !ctrl.didFinish {
                ctrl.decision = .cancel
            }
        }
        return (ctrl.decision, ctrl.applyAllCheck.isChecked)
    }

    public convenience init(
        source: URL,
        existing: URL,
        remainingCount: Int,
        allowMerge: Bool? = nil,
        allowResume: Bool = false,
        movesReplacedToTrash: Bool = true
    ) {
        let srcEntry = FileService.makeEntry(for: source)
        let dstEntry = FileService.makeEntry(for: existing)
        self.init(
            sourceEntry: srcEntry,
            existingEntry: dstEntry,
            remainingCount: remainingCount,
            allowMerge: allowMerge ?? (srcEntry.isDirectory && dstEntry.isDirectory),
            allowResume: allowResume && !srcEntry.isDirectory && !dstEntry.isDirectory,
            movesReplacedToTrash: movesReplacedToTrash
        )
    }

    internal init(
        sourceEntry: FileEntry,
        existingEntry: FileEntry,
        remainingCount: Int,
        allowMerge: Bool? = nil,
        allowResume: Bool = false,
        movesReplacedToTrash: Bool = true
    ) {
        let resolvedAllowMerge = allowMerge ?? (sourceEntry.isDirectory && existingEntry.isDirectory)
        let canResume = allowResume && !resolvedAllowMerge && !sourceEntry.isDirectory && !existingEntry.isDirectory
        self.sourceEntry = sourceEntry
        self.existingEntry = existingEntry
        self.isDirectoryConflict = sourceEntry.isDirectory || existingEntry.isDirectory
        self.hasWideButtonSet = resolvedAllowMerge || canResume
        self.hasRemainingConflicts = remainingCount > 0
        self.movesReplacedToTrash = movesReplacedToTrash
        let layout = UtilityWindowScaledLayout()
        let baseWidth: CGFloat = hasWideButtonSet ? 560 : 500
        let initialSize = layout.clampedWindowContentSize(
            desired: NSSize(width: layout.dimension(baseWidth), height: layout.dimension(336)),
            visibleFrame: NSScreen.main?.visibleFrame
        ).contentSize
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("conflict.window.title", defaultValue: "Item Already Exists")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI(
            sourceEntry: sourceEntry,
            existingEntry: existingEntry,
            remainingCount: remainingCount,
            allowMerge: resolvedAllowMerge,
            allowResume: canResume
        )
        registerForThemeUpdates()
        applyTheme()
        applyTextScale()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        headerLabel?.textColor = theme.inkPrimary
        let highlightBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        for item in conflictCardViews {
            item.card.backgroundColor = theme.surfaceRaised
            item.card.borderWidth = item.isNewer ? highlightBorderWidth : DesignTokens.strokeHairline
            item.card.borderColor = item.isNewer ? theme.accent : theme.hairline
            item.badgeLabel.textColor = item.isNewer ? theme.accent : theme.inkSecondary
            item.nameLabel.textColor = theme.inkPrimary
            item.metaLabel.textColor = theme.inkSecondary
        }
        conditionalRuleLabel.textColor = theme.inkSecondary
        conditionalRulePopUp.applyTheme()
        applyConditionalButton.needsDisplay = true
        conditionalPreviewLabel.textColor = theme.inkSecondary
        applyAllCheck.needsDisplay = true
        replaceTrashHintLabel.textColor = theme.inkSecondary
        for spec in actionButtonSpecs {
            spec.button.needsDisplay = true
        }
    }

    public func applyTextScale() {
        headerLabel?.font = DesignTokens.fontTitle(13.5)
        for item in conflictCardViews {
            item.badgeLabel.font = DesignTokens.fontMicro(10.5)
            item.nameLabel.font = DesignTokens.fontMedium(12)
            item.metaLabel.font = DesignTokens.fontMonoDigits(10.5)
        }
        conditionalRuleLabel.font = DesignTokens.fontSmall(11.5)
        conditionalRulePopUp.applyTextScale()
        applyConditionalButton.font = DesignTokens.fontSmall(12)
        applyConditionalButton.invalidateIntrinsicContentSize()
        conditionalPreviewLabel.font = DesignTokens.fontSmall(11)
        applyAllCheck.applyTextScale()
        replaceTrashHintLabel.font = DesignTokens.fontSmall(11)
        for spec in actionButtonSpecs {
            spec.button.font = DesignTokens.fontSmall(12)
            spec.button.invalidateIntrinsicContentSize()
        }
        layoutViews()
    }

    private func buildUI(sourceEntry: FileEntry, existingEntry: FileEntry, remainingCount: Int, allowMerge: Bool, allowResume: Bool) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let headerText = String(
            format: GotooL10n.text(
                "conflict.header.format",
                defaultValue: "\"%@\" already exists in this location. Choose how to proceed:"
            ),
            existingEntry.name
        )
        let header = NSTextField.gotooOpticallyCenteredLabel(
            headerText,
            font: DesignTokens.fontTitle(13.5),
            textColor: theme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        headerLabel = header
        content.addSubview(header)

        let sourceIsNewer: Bool
        let existingIsNewer: Bool
        if let srcDate = sourceEntry.modificationDate, let dstDate = existingEntry.modificationDate {
            sourceIsNewer = srcDate > dstDate
            existingIsNewer = dstDate > srcDate
        } else {
            sourceIsNewer = false
            existingIsNewer = false
        }
        let highlightBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        func makeCard(title: String, entry: FileEntry, highlightNewer: Bool) {
            let card = BackgroundView(frame: .zero)
            card.cornerRadius = DesignTokens.radiusPanel
            card.borderWidth = highlightNewer ? highlightBorderWidth : DesignTokens.strokeHairline
            card.backgroundColor = theme.surfaceRaised
            card.borderColor = highlightNewer ? theme.accent : theme.hairline

            let badge =
                highlightNewer
                ? String(
                    format: GotooL10n.text("conflict.card.newerBadgeFormat", defaultValue: "%@ · Newer"),
                    title
                )
                : title
            let tl = NSTextField.gotooOpticallyCenteredLabel(
                badge,
                font: DesignTokens.fontMicro(10.5),
                textColor: highlightNewer ? theme.accent : theme.inkSecondary,
                alignment: .left
            )
            card.addSubview(tl)

            let icon = NSImageView(frame: .zero)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.image = ThumbnailService.shared.immediateIcon(for: entry, size: 40)
            card.addSubview(icon)

            let nl = NSTextField.gotooOpticallyCenteredLabel(
                entry.name,
                font: DesignTokens.fontMedium(12),
                textColor: theme.inkPrimary,
                alignment: .left,
                lineBreakMode: .byTruncatingMiddle
            )
            card.addSubview(nl)

            let metaText = String(
                format: GotooL10n.text("conflict.card.metaFormat", defaultValue: "Size: %@\nModified: %@"),
                entry.formattedSize,
                entry.formattedDate
            )
            let ml = NSTextField(labelWithString: metaText)
            ml.font = DesignTokens.fontMonoDigits(10.5)
            ml.textColor = theme.inkSecondary
            ml.maximumNumberOfLines = 2
            card.addSubview(ml)

            conflictCardViews.append(
                ConflictCardViews(
                    card: card,
                    badgeLabel: tl,
                    iconView: icon,
                    nameLabel: nl,
                    metaLabel: ml,
                    isNewer: highlightNewer
                )
            )
            content.addSubview(card)
        }

        makeCard(
            title: GotooL10n.text("conflict.card.source", defaultValue: "Source"),
            entry: sourceEntry,
            highlightNewer: sourceIsNewer
        )
        makeCard(
            title: GotooL10n.text("conflict.card.existing", defaultValue: "Existing"),
            entry: existingEntry,
            highlightNewer: existingIsNewer
        )

        conditionalRuleLabel.textColor = theme.inkSecondary
        conditionalRuleLabel.isHidden = isDirectoryConflict
        content.addSubview(conditionalRuleLabel)
        conditionalRulePopUp.setItems(Self.conditionalChoices.map { $0.option.localizedTitle }, selectedIndex: 0)
        conditionalRulePopUp.isHidden = isDirectoryConflict
        conditionalRulePopUp.isEnabled = !isDirectoryConflict
        conditionalRulePopUp.onSelect = { [weak self] _, _ in
            self?.updateConditionalPreview()
        }
        GotooAccessibilityHelpers.associateLabel(conditionalRuleLabel, with: conditionalRulePopUp)
        content.addSubview(conditionalRulePopUp)
        applyConditionalButton.target = self
        applyConditionalButton.action = #selector(actApplyConditional)
        applyConditionalButton.isHidden = isDirectoryConflict
        applyConditionalButton.isEnabled = !isDirectoryConflict
        content.addSubview(applyConditionalButton)

        conditionalPreviewLabel.textColor = theme.inkSecondary
        conditionalPreviewLabel.isHidden = isDirectoryConflict
        content.addSubview(conditionalPreviewLabel)

        applyAllCheck.title =
            remainingCount > 0
            ? String(
                format: GotooL10n.text("conflict.applyAll.countFormat", defaultValue: "Apply to all %lld conflicts"),
                Int64(remainingCount + 1)
            )
            : GotooL10n.text("conflict.applyAll.default", defaultValue: "Apply to all remaining conflicts")
        applyAllCheck.isHidden = remainingCount <= 0
        applyAllCheck.onToggle = { [weak self] _ in
            self?.updateConditionalPreview()
        }
        content.addSubview(applyAllCheck)

        replaceTrashHintLabel.textColor = theme.inkSecondary
        replaceTrashHintLabel.isHidden = !movesReplacedToTrash
        content.addSubview(replaceTrashHintLabel)

        updateConditionalPreview(relayout: false)

        let cancelTitle = GotooL10n.text("conflict.action.cancel", defaultValue: "Cancel")
        let skipTitle = GotooL10n.text("conflict.action.skip", defaultValue: "Skip")
        let keepBothTitle = GotooL10n.text("conflict.action.keepBoth", defaultValue: "Keep Both")
        let replaceTitle = GotooL10n.text("conflict.action.replace", defaultValue: "Replace")
        let replaceStyle: GotooPillButton.Style = movesReplacedToTrash ? .neutral : .destructive
        let buttons: [(String, Selector, CGFloat, GotooPillButton.Style, String)]
        if allowMerge || allowResume {
            let primaryAction: (String, Selector) =
                allowMerge
                ? (GotooL10n.text("conflict.action.merge", defaultValue: "Merge"), #selector(actMerge))
                : (GotooL10n.text("conflict.action.resume", defaultValue: "Resume"), #selector(actResume))
            buttons = [
                (cancelTitle, #selector(actCancel), 74, .neutral, "\u{1b}"),
                (skipTitle, #selector(actSkip), 76, .neutral, ""),
                (keepBothTitle, #selector(actKeepBoth), 88, .neutral, ""),
                (primaryAction.0, primaryAction.1, 88, .accent, "\r"),
                (replaceTitle, #selector(actOverwrite), 96, replaceStyle, ""),
            ]
        } else {
            buttons = [
                (cancelTitle, #selector(actCancel), 88, .neutral, "\u{1b}"),
                (skipTitle, #selector(actSkip), 88, .neutral, ""),
                (keepBothTitle, #selector(actKeepBoth), 88, .accent, "\r"),
                (replaceTitle, #selector(actOverwrite), 88, replaceStyle, ""),
            ]
        }
        for (title, sel, width, style, keyEq) in buttons {
            let b = GotooPillButton(title: title, style: style)
            b.target = self
            b.action = sel
            if !keyEq.isEmpty { b.keyEquivalent = keyEq }
            actionButtonSpecs.append(ActionButtonSpec(button: b, baseWidth: width))
            content.addSubview(b)
        }
    }

    private func selectedConditionalPolicy() -> ConflictPolicy {
        Self.conditionalChoices[safe: conditionalRulePopUp.indexOfSelectedItem]?.policy ?? .overwriteIfNewer
    }

    private func updateConditionalPreview(relayout: Bool = true) {
        guard !isDirectoryConflict else {
            conditionalPreviewLabel.stringValue = ""
            return
        }
        let evaluation = ConditionalConflictEvaluator.evaluate(
            policy: selectedConditionalPolicy(),
            source: sourceEntry,
            existing: existingEntry
        )
        let basePreview = Self.localizedPreviewText(for: evaluation)
        if hasRemainingConflicts && applyAllCheck.isChecked {
            let folderNote = GotooL10n.text(
                "conflict.conditional.preview.applyAllFolderNote",
                defaultValue: "Any remaining folder conflicts will be skipped."
            )
            conditionalPreviewLabel.stringValue = "\(basePreview) \(folderNote)"
        } else {
            conditionalPreviewLabel.stringValue = basePreview
        }
        if relayout {
            layoutViews()
        }
    }

    internal static func localizedPreviewText(for evaluation: ConditionalConflictEvaluator.Evaluation) -> String {
        switch evaluation.reason {
        case .sourceNewer:
            return GotooL10n.text(
                "conflict.conditional.preview.overwriteNewer",
                defaultValue: "Preview: Will overwrite — source is newer."
            )
        case .sourceOlder:
            return GotooL10n.text(
                "conflict.conditional.preview.skipOlder",
                defaultValue: "Preview: Will skip — source is older."
            )
        case .sameModificationDate:
            return GotooL10n.text(
                "conflict.conditional.preview.skipSameDate",
                defaultValue: "Preview: Will skip — modification dates are equal."
            )
        case .missingModificationDate:
            return GotooL10n.text(
                "conflict.conditional.preview.skipMissingDate",
                defaultValue: "Preview: Will skip — modification date is unavailable."
            )
        case .differentFileSize:
            return GotooL10n.text(
                "conflict.conditional.preview.overwriteDifferentSize",
                defaultValue: "Preview: Will overwrite — file sizes differ."
            )
        case .sameFileSize:
            return GotooL10n.text(
                "conflict.conditional.preview.skipSameSize",
                defaultValue: "Preview: Will skip — file sizes are equal."
            )
        case .sourceLarger:
            return GotooL10n.text(
                "conflict.conditional.preview.overwriteLarger",
                defaultValue: "Preview: Will overwrite — source is larger."
            )
        case .sourceSmaller:
            return GotooL10n.text(
                "conflict.conditional.preview.skipSmaller",
                defaultValue: "Preview: Will skip — source is smaller."
            )
        case .missingFileSize:
            return GotooL10n.text(
                "conflict.conditional.preview.skipMissingSize",
                defaultValue: "Preview: Will skip — file size is unavailable."
            )
        case .directoryConflict:
            return GotooL10n.text(
                "conflict.conditional.preview.skipDirectory",
                defaultValue: "Preview: Will skip — conditional rules do not apply to folders."
            )
        case .unconditional:
            return ""
        }
    }

    private func layoutViews() {
        guard let win = window, let content = win.contentView else { return }
        let layout = UtilityWindowScaledLayout()
        let outerPad = layout.dimension(20)
        let cardGap = layout.dimension(16)
        let cardPad = layout.dimension(12)
        let btnGap = layout.dimension(8)
        let btnH = layout.targetHeight(28)

        let buttonWidths: [CGFloat] = actionButtonSpecs.map { spec in
            max(layout.targetWidth(spec.baseWidth), ceil(spec.button.intrinsicContentSize.width))
        }
        let buttonsRowMinW =
            outerPad * 2
            + buttonWidths.reduce(0, +)
            + CGFloat(max(0, buttonWidths.count - 1)) * btnGap
            + layout.dimension(16)
        let condH = max(
            btnH,
            max(
                layout.targetHeight(26),
                max(
                    ceil(conditionalRulePopUp.intrinsicContentSize.height),
                    ceil(applyConditionalButton.intrinsicContentSize.height)
                )
            )
        )
        let condLabelW = ceil(conditionalRuleLabel.intrinsicContentSize.width) + layout.dimension(6)
        let condApplyW = max(layout.targetWidth(84), ceil(applyConditionalButton.intrinsicContentSize.width))
        let condMinRowW: CGFloat =
            isDirectoryConflict
            ? 0
            : (outerPad * 2 + condLabelW + btnGap + layout.dimension(160) + btnGap + condApplyW)
        let baseWinW: CGFloat = hasWideButtonSet ? 560 : 500
        let desiredW = max(max(layout.dimension(baseWinW), buttonsRowMinW), condMinRowW)

        let headerH = layout.labelHeight(20)
        let badgeH = layout.labelHeight(14)
        let iconSize = layout.dimension(40)
        let nameH = layout.labelHeight(16)
        let middleRowH = max(iconSize, nameH)
        let metaH = layout.labelHeight(34)
        let cardInnerGap = layout.rowSpacing(10)
        let cardH = layout.cardHeight(
            headerHeight: badgeH,
            rows: [middleRowH, metaH],
            rowGap: cardInnerGap,
            topPadding: cardPad,
            bottomPadding: cardPad
        )

        let checkH = max(layout.targetHeight(24), ceil(applyAllCheck.intrinsicContentSize.height))
        let hintH = layout.labelHeight(16)
        let topPad = layout.dimension(18)
        let bottomPad = layout.dimension(14)
        let sectionGap = layout.rowSpacing(12)
        let hintGap = layout.rowSpacing(8)
        let previewGap = layout.rowSpacing(6)
        let previewMeasureW = max(120, desiredW - outerPad * 2)
        let previewH: CGFloat
        if isDirectoryConflict {
            previewH = 0
        } else {
            conditionalPreviewLabel.preferredMaxLayoutWidth = previewMeasureW
            let fittedH = ceil(
                conditionalPreviewLabel.sizeThatFits(NSSize(width: previewMeasureW, height: .greatestFiniteMagnitude)).height
            )
            previewH = max(layout.labelHeight(16), fittedH)
        }
        let hintSectionH: CGFloat = movesReplacedToTrash ? (hintH + hintGap) : 0
        let checkSectionH: CGFloat = hasRemainingConflicts ? (checkH + sectionGap) : 0
        let condSectionH: CGFloat = isDirectoryConflict ? 0 : (previewH + previewGap + condH + sectionGap)
        let desiredH = ceil(
            bottomPad + btnH + sectionGap + hintSectionH + checkSectionH + condSectionH + cardH + sectionGap + headerH + topPad
        )

        let visibleFrame = win.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let clamped = layout.clampedWindowContentSize(
            desired: NSSize(width: desiredW, height: desiredH),
            visibleFrame: visibleFrame
        ).contentSize

        let oldFrame = win.frame
        let targetFrameSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: clamped)).size
        if abs(oldFrame.size.width - targetFrameSize.width) > 0.5 || abs(oldFrame.size.height - targetFrameSize.height) > 0.5 {
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - targetFrameSize.height)
            win.setFrame(NSRect(origin: newOrigin, size: targetFrameSize), display: false)
        }

        let W = content.bounds.width
        let H = content.bounds.height

        // Top header
        let headerY = H - topPad - headerH
        headerLabel?.frame = NSRect(x: outerPad, y: headerY, width: max(120, W - outerPad * 2), height: headerH)

        // Side-by-side conflict comparison cards
        let cardY = headerY - sectionGap - cardH
        let cardW = floor((W - outerPad * 2 - cardGap) / 2)
        for (idx, item) in conflictCardViews.enumerated() {
            let cx = outerPad + CGFloat(idx) * (cardW + cardGap)
            item.card.frame = NSRect(x: cx, y: cardY, width: cardW, height: cardH)

            let innerW = max(60, cardW - cardPad * 2)
            let badgeY = cardH - cardPad - badgeH
            item.badgeLabel.frame = NSRect(x: cardPad, y: badgeY, width: innerW, height: badgeH)

            let middleBottom = badgeY - cardInnerGap - middleRowH
            item.iconView.frame = NSRect(
                x: cardPad,
                y: middleBottom + floor((middleRowH - iconSize) / 2),
                width: iconSize,
                height: iconSize
            )
            let nameX = cardPad + iconSize + layout.dimension(8)
            item.nameLabel.frame = NSRect(
                x: nameX,
                y: middleBottom + floor((middleRowH - nameH) / 2),
                width: max(40, cardW - nameX - cardPad),
                height: nameH
            )

            item.metaLabel.frame = NSRect(x: cardPad, y: cardPad, width: innerW, height: metaH)
        }

        // Trash/Undo helper note directly above action buttons when local Replace moves targets to Trash
        let hintY = bottomPad + btnH + sectionGap
        replaceTrashHintLabel.frame =
            movesReplacedToTrash
            ? NSRect(x: outerPad, y: hintY, width: max(120, W - outerPad * 2), height: hintH)
            : .zero

        // Apply-to-all checkbox (>= 24pt height)
        let checkY = movesReplacedToTrash ? (hintY + hintH + hintGap) : (bottomPad + btnH + sectionGap)
        applyAllCheck.frame =
            hasRemainingConflicts
            ? NSRect(x: outerPad, y: checkY, width: max(120, W - outerPad * 2), height: checkH)
            : .zero

        // Compact conditional rule selector row + live outcome preview (file conflicts only)
        if isDirectoryConflict {
            conditionalRuleLabel.frame = .zero
            conditionalRulePopUp.frame = .zero
            applyConditionalButton.frame = .zero
            conditionalPreviewLabel.frame = .zero
        } else {
            let previewY = hasRemainingConflicts ? (checkY + checkH + sectionGap) : checkY
            let contentW = max(120, W - outerPad * 2)
            conditionalPreviewLabel.preferredMaxLayoutWidth = contentW
            conditionalPreviewLabel.frame = NSRect(x: outerPad, y: previewY, width: contentW, height: previewH)

            let condY = previewY + previewH + previewGap
            let condRowW = max(160, W - outerPad * 2)
            let condPopW = max(120, condRowW - condLabelW - condApplyW - btnGap * 2)
            conditionalRuleLabel.frame = NSRect(x: outerPad, y: condY, width: condLabelW, height: condH)
            conditionalRulePopUp.frame = NSRect(x: outerPad + condLabelW + btnGap, y: condY, width: condPopW, height: condH)
            applyConditionalButton.frame = NSRect(
                x: W - outerPad - condApplyW,
                y: condY + floor((condH - btnH) / 2),
                width: condApplyW,
                height: btnH
            )
        }

        // Action button row (Cancel left-aligned, remaining actions right-aligned)
        if let firstSpec = actionButtonSpecs.first, let firstW = buttonWidths.first {
            firstSpec.button.frame = NSRect(x: outerPad, y: bottomPad, width: firstW, height: btnH)
        }
        var rightX = W - outerPad
        for idx in stride(from: actionButtonSpecs.count - 1, through: 1, by: -1) {
            let w = buttonWidths[idx]
            rightX -= w
            actionButtonSpecs[idx].button.frame = NSRect(x: rightX, y: bottomPad, width: w, height: btnH)
            rightX -= btnGap
        }
    }

    public override func cancelOperation(_ sender: Any?) { actCancel() }

    private func finish(with choice: ConflictDecision, returnCode: NSApplication.ModalResponse) {
        guard !didFinish else { return }
        didFinish = true
        decision = choice
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: returnCode)
        }
    }

    @objc private func actCancel() { finish(with: .cancel, returnCode: .cancel) }
    @objc private func actSkip() { finish(with: .skip, returnCode: .OK) }
    @objc private func actKeepBoth() { finish(with: .keepBoth, returnCode: .OK) }
    @objc private func actMerge() { finish(with: .merge, returnCode: .OK) }
    @objc private func actResume() { finish(with: .resume, returnCode: .OK) }
    @objc private func actOverwrite() { finish(with: .overwrite, returnCode: .OK) }
    @objc private func actApplyConditional() {
        guard !isDirectoryConflict else { return }
        let selected = Self.conditionalChoices[safe: conditionalRulePopUp.indexOfSelectedItem]?.decision ?? .overwriteIfNewer
        finish(with: selected, returnCode: .OK)
    }

    internal func triggerApplyConditionalForTesting() {
        actApplyConditional()
    }

    internal func selectConditionalRuleForTesting(at index: Int) {
        conditionalRulePopUp.selectItem(at: index)
        updateConditionalPreview()
    }

    internal func setApplyAllForTesting(_ checked: Bool) {
        applyAllCheck.isChecked = checked
        updateConditionalPreview()
    }
}

// MARK: - 3. 统一媒体转换与压缩窗口

public typealias ConvertImageWindowController = ConvertAndShrinkWindowController

@MainActor
public final class ConvertAndShrinkWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let convertibleEntries: [FileEntry]
    private let imageEntries: [FileEntry]
    private let pdfEntries: [FileEntry]
    private let videoEntries: [FileEntry]
    private let skippedCount: Int
    private var isMaxDimValidationError = false

    public var onFinished: ((Int, [String]) -> Void)?
    public var onBatchFinished: ((MediaConversionBatchResult) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    private let bodyScrollView = GotooScrollView(frame: .zero)
    private let bodyDocView = NSView(frame: .zero)
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let skippedNoteLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // Image section
    private let imageCard = GotooCardView(frame: .zero)
    private let imageSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let formatRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let formatPopUp = GotooPopUpButton(frame: .zero)
    private let qualityTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let qualitySlider = NSSlider(value: 85, minValue: 10, maxValue: 100, target: nil, action: nil)
    private let qualityValueLabel = NSTextField.gotooOpticallyCenteredLabel("85%", alignment: .right)
    private let qualityHintLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let resizeRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let resizeSwitch = GotooToggleSwitch(isOn: false)
    private let maxDimLbl = NSTextField.gotooOpticallyCenteredLabel("")
    private let maxDimField = GotooCapsuleTextField(frame: .zero)
    private let stripRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let stripMetadataSwitch = GotooToggleSwitch(isOn: true)
    private let stripMetadataDescLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // PDF section
    private let pdfCard = GotooCardView(frame: .zero)
    private let pdfSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let pdfModeRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let pdfModeSegmented = GotooSegmentedPill(frame: .zero)
    private let pdfPresetRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let pdfPresetPopUp = GotooPopUpButton(frame: .zero)
    private let includeImagesRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let includeImagesInPDFSwitch = GotooToggleSwitch(isOn: true)
    private let includeImagesInPDFLbl = NSTextField.gotooOpticallyCenteredLabel("")

    // Video section
    private let videoCard = GotooCardView(frame: .zero)
    private let videoSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let videoPresetRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let videoPresetPopUp = GotooPopUpButton(frame: .zero)
    private let gifHintLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // Destination section
    private let destinationCard = GotooCardView(frame: .zero)
    private let destinationSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let destinationRowLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let destinationPopUp = GotooPopUpButton(frame: .zero)
    private let noteLabel = NSTextField(wrappingLabelWithString: "")

    // Inline failure summary card (expanded when batch has failures)
    private let failureCard = NSView(frame: .zero)
    private let failureHeaderIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 12.5,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text(
            "convert.failures.warningAccessibility",
            defaultValue: "Conversion failures"
        )
    )
    private let failureHeaderLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12))
    private let failureHeaderDivider = HairlineView(frame: .zero)
    private let failureScrollView = GotooScrollView(frame: .zero)
    private let failureListDocView = FlippedConvertFailureListView(frame: .zero)
    private let failureFooterDivider = HairlineView(frame: .zero)
    private let copyErrorsBtn = GotooPillButton(
        title: GotooL10n.text("convert.failures.copyErrors", defaultValue: "Copy Errors"),
        style: .neutral
    )
    private let closeFailureBtn = GotooPillButton(
        title: GotooL10n.text("convert.failures.close", defaultValue: "Close"),
        style: .neutral
    )
    private var failureRowLabels: [NSTextField] = []
    private var failureRowDividers: [HairlineView] = []
    private var displayedFailures: [MediaConversionFailure] = []
    private var copyResetTask: Task<Void, Never>?

    // Footer
    private let footerDivider = HairlineView(frame: .zero)
    private let progressText = NSTextField.gotooOpticallyCenteredLabel("")
    private let operationBar = ToolOperationBar(frame: .zero)
    private let convertBtn = GotooPillButton(
        title: GotooL10n.text("convert.action.start", defaultValue: "Convert"),
        style: .accent
    )
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )

    internal typealias BatchRunner =
        @Sendable (
            [FileEntry],
            MediaConversionOptions,
            ToolOperationCancelToken?,
            (@Sendable (ToolOperationProgress) -> Void)?
        ) async -> MediaConversionBatchResult

    internal var batchRunnerForTesting: BatchRunner = { entries, options, cancelToken, onProgress in
        await MediaConversionService.convertBatch(
            entries: entries,
            options: options,
            cancelToken: cancelToken,
            onProgress: onProgress
        )
    }

    private var formSecondaryLabels: [NSTextField] = []
    private var sectionTitleLabels: [NSTextField] = []
    private var allCards: [GotooCardView] = []
    private var convertTask: Task<Void, Never>?
    private var convertCancelToken: ToolOperationCancelToken?
    private var convertGeneration: UInt64 = 0
    private var isConverting = false

    private var showsImageSection: Bool {
        !imageEntries.isEmpty || convertibleEntries.isEmpty
    }

    private var showsPDFSection: Bool {
        !pdfEntries.isEmpty
    }

    private var showsVideoSection: Bool {
        !videoEntries.isEmpty
    }

    private var showsIncludeImagesRow: Bool {
        showsPDFSection && !imageEntries.isEmpty
    }

    public init(entries: [FileEntry]) {
        let supported = entries.filter(\.isConvertibleMedia)
        self.convertibleEntries = supported
        self.imageEntries = supported.filter(\.isImage)
        self.pdfEntries = supported.filter(\.isPDF)
        self.videoEntries = supported.filter(\.isVideo)
        self.skippedCount = max(0, entries.count - supported.count)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 488, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("convert.window.title", defaultValue: "Convert & Shrink")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        summaryLabel.textColor = theme.inkPrimary
        skippedNoteLabel.textColor = theme.inkTertiary
        for label in sectionTitleLabels {
            label.textColor = theme.inkPrimary
        }
        for label in formSecondaryLabels {
            label.textColor = theme.inkSecondary
        }
        qualityTitleLabel.textColor = selectedImageFormat.supportsQuality ? theme.inkSecondary : theme.inkTertiary
        qualityValueLabel.textColor = theme.inkPrimary
        qualityHintLabel.textColor = theme.inkTertiary
        maxDimLbl.textColor = resizeSwitch.isOn ? theme.inkPrimary : theme.inkTertiary
        stripMetadataDescLabel.textColor = stripMetadataSwitch.isOn ? theme.inkPrimary : theme.inkTertiary
        includeImagesInPDFLbl.textColor = (selectedPDFMode == .combine && includeImagesInPDFSwitch.isOn) ? theme.inkPrimary : theme.inkTertiary
        gifHintLabel.textColor = theme.inkTertiary
        noteLabel.textColor = theme.inkTertiary
        progressText.textColor = isMaxDimValidationError ? theme.danger : theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        qualitySlider.trackFillColor = theme.accent
        qualitySlider.needsDisplay = true
        maxDimField.applyTheme()
        for card in allCards {
            card.needsDisplay = true
        }
        formatPopUp.needsDisplay = true
        pdfModeSegmented.applyTheme()
        pdfPresetPopUp.needsDisplay = true
        videoPresetPopUp.needsDisplay = true
        destinationPopUp.needsDisplay = true
        resizeSwitch.needsDisplay = true
        stripMetadataSwitch.needsDisplay = true
        includeImagesInPDFSwitch.needsDisplay = true
        cancelBtn.needsDisplay = true
        convertBtn.needsDisplay = true
        let failureTintBg = theme.danger.scalingAlpha(by: theme.isDark ? 0.14 : 0.08)
        let failureCardSurface = failureTintBg.composited(over: theme.surfaceRaised)
        let failureHeaderInk = theme.danger.blendedToEnsureContrast(
            over: failureCardSurface,
            minimumRatio: theme.isIncreasedContrast ? 7.0 : 4.5,
            target: theme.inkPrimary
        )
        failureCard.layer?.backgroundColor = failureCardSurface.cgColor
        failureCard.layer?.borderWidth = DesignTokens.strokeRegular
        failureCard.layer?.borderColor =
            theme.danger.scalingAlpha(by: theme.isIncreasedContrast ? 0.85 : (theme.isDark ? 0.48 : 0.36)).cgColor
        failureHeaderIcon.tintColor = theme.danger
        failureHeaderLabel.textColor = failureHeaderInk
        let failureLineColor = theme.danger.scalingAlpha(by: theme.isDark ? 0.30 : 0.22)
        failureHeaderDivider.lineColor = failureLineColor
        failureFooterDivider.lineColor = failureLineColor
        for label in failureRowLabels {
            label.textColor = theme.inkPrimary
        }
        for divider in failureRowDividers {
            divider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.85 : 0.65)
        }
        copyErrorsBtn.needsDisplay = true
        closeFailureBtn.needsDisplay = true
        operationBar.applyTheme()
        applyTextScale()
    }

    public func applyTextScale() {
        operationBar.applyTextScale()
        summaryLabel.font = DesignTokens.fontMedium(12.5)
        skippedNoteLabel.font = DesignTokens.fontSmall(11)
        for label in sectionTitleLabels {
            label.font = DesignTokens.fontSection(11.5)
        }
        for label in formSecondaryLabels {
            label.font = DesignTokens.fontSmall(11.5)
        }
        qualityTitleLabel.font = DesignTokens.fontSmall(11.5)
        qualityValueLabel.font = DesignTokens.fontMonoDigits(11.5)
        qualityHintLabel.font = DesignTokens.fontSmall(10.5)
        maxDimLbl.font = DesignTokens.fontSmall(11.5)
        stripMetadataDescLabel.font = DesignTokens.fontSmall(11.5)
        includeImagesInPDFLbl.font = DesignTokens.fontSmall(11.5)
        gifHintLabel.font = DesignTokens.fontSmall(10.5)
        noteLabel.font = DesignTokens.fontSmall(11)
        progressText.font = DesignTokens.fontSmall(11.5)
        failureHeaderLabel.font = DesignTokens.fontMedium(12)
        for label in failureRowLabels {
            label.font = DesignTokens.fontSmall(11.5)
        }
        formatPopUp.applyTextScale()
        maxDimField.font = DesignTokens.fontMonoDigits(12)
        maxDimField.applyTextScale()
        pdfModeSegmented.applyTextScale()
        pdfPresetPopUp.applyTextScale()
        videoPresetPopUp.applyTextScale()
        destinationPopUp.applyTextScale()
        for btn in [convertBtn, cancelBtn, copyErrorsBtn, closeFailureBtn] {
            btn.font = DesignTokens.fontSmall(11.5)
            btn.invalidateIntrinsicContentSize()
        }
        relayoutVerticalSections()
    }

    private func layoutFailureCard(width cardWidth: CGFloat) -> CGFloat {
        guard !failureCard.isHidden, !displayedFailures.isEmpty else { return 0 }

        let headerH = max(28, DesignTokens.scaledDimension(30))
        let buttonH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(26))
        let actionRowH = buttonH + 12
        let dividerH = DesignTokens.strokeHairline
        let labelWidth = max(120, cardWidth - 28)

        var yCursor: CGFloat = 0
        for (idx, label) in failureRowLabels.enumerated() {
            let measured =
                label.cell?.cellSize(
                    forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: .greatestFiniteMagnitude)
                ).height ?? DesignTokens.scaledDimension(16)
            let textH = max(DesignTokens.scaledDimension(16), ceil(measured))
            let rowPad: CGFloat = 5
            let rowH = textH + rowPad * 2
            label.frame = NSRect(x: 12, y: yCursor + rowPad, width: labelWidth, height: textH)
            yCursor += rowH
            if idx < failureRowDividers.count {
                failureRowDividers[idx].frame = NSRect(x: 12, y: yCursor, width: cardWidth - 24, height: dividerH)
                yCursor += dividerH
            }
        }

        let minListH = DesignTokens.scaledDimension(48)
        let maxListH = DesignTokens.scaledDimension(136)
        let listH = min(maxListH, max(minListH, ceil(yCursor)))
        failureListDocView.frame = NSRect(x: 0, y: 0, width: cardWidth, height: max(listH, ceil(yCursor)))

        let totalH = actionRowH + dividerH + listH + dividerH + headerH
        let headerY = totalH - headerH
        failureHeaderIcon.frame = NSRect(x: 10, y: headerY, width: 18, height: headerH)
        failureHeaderLabel.frame = NSRect(x: 32, y: headerY, width: max(80, cardWidth - 44), height: headerH)
        failureHeaderDivider.frame = NSRect(x: 0, y: headerY - dividerH, width: cardWidth, height: dividerH)
        failureScrollView.frame = NSRect(x: 0, y: actionRowH + dividerH, width: cardWidth, height: listH)
        failureFooterDivider.frame = NSRect(x: 0, y: actionRowH, width: cardWidth, height: dividerH)

        let closeW = max(72, ceil(closeFailureBtn.intrinsicContentSize.width))
        let copyW = max(92, ceil(copyErrorsBtn.intrinsicContentSize.width))
        let btnY = floor((actionRowH - buttonH) / 2)
        closeFailureBtn.frame = NSRect(x: cardWidth - 10 - closeW, y: btnY, width: closeW, height: buttonH)
        copyErrorsBtn.frame = NSRect(x: closeFailureBtn.frame.minX - 8 - copyW, y: btnY, width: copyW, height: buttonH)
        return totalH
    }

    private func relayoutVerticalSections() {
        guard let win = window, let content = win.contentView else { return }
        let layout = UtilityWindowScaledLayout()
        let outerPad = layout.dimension(16)
        let cardInnerPad = layout.dimension(12)
        let leftX = outerPad + cardInnerPad
        let cardGap = layout.rowSpacing(10)
        let rowGap = layout.rowSpacing(8)
        let dividerH = DesignTokens.strokeHairline

        let desiredW = layout.dimension(488)
        let visibleFrame = win.screen?.visibleFrame ?? NSScreen.main?.visibleFrame

        // Footer metrics
        let footerBottom = layout.dimension(12)
        let footerTop = layout.dimension(8)
        let barHeight = max(layout.targetHeight(28), operationBar.preferredHeight())
        let footerHeight = footerBottom + barHeight + footerTop

        // Compute provisional content width clamped to screen so wrapping labels measure accurately.
        let provisionalW = layout.clampedWindowContentSize(
            desired: NSSize(width: desiredW, height: layout.dimension(420)),
            visibleFrame: visibleFrame
        ).contentSize.width
        let cardW = provisionalW - outerPad * 2
        let cardContentW = max(120, provisionalW - leftX * 2)

        // Scaled row and control metrics shared across all four settings cards.
        let sectionTitleH = layout.labelHeight(16)
        let rowLabelW = layout.labelWidth(96, maxWidth: floor(cardContentW * 0.34))
        let controlX = leftX + rowLabelW + layout.dimension(8)
        let popUpH = max(layout.targetHeight(26), ceil(formatPopUp.intrinsicContentSize.height))
        let segH = max(layout.targetHeight(26), ceil(pdfModeSegmented.intrinsicContentSize.height))
        let sliderH = layout.targetHeight(24)
        let switchW = max(36, layout.targetWidth(36))
        let switchH = layout.targetHeight(24)
        let fieldH = max(layout.targetHeight(26), ceil(maxDimField.intrinsicContentSize.height))
        let singleLineH = layout.labelHeight(18)

        let imageCardH: CGFloat =
            showsImageSection
            ? layout.cardHeight(
                headerHeight: sectionTitleH,
                rows: [popUpH, sliderH, max(switchH, fieldH), max(switchH, singleLineH)],
                rowGap: rowGap,
                topPadding: cardInnerPad,
                bottomPadding: cardInnerPad
            )
            : 0

        let pdfRows: [CGFloat] =
            showsIncludeImagesRow
            ? [segH, popUpH, max(switchH, singleLineH)]
            : [segH, popUpH]
        let pdfCardH: CGFloat =
            showsPDFSection
            ? layout.cardHeight(
                headerHeight: sectionTitleH,
                rows: pdfRows,
                rowGap: rowGap,
                topPadding: cardInnerPad,
                bottomPadding: cardInnerPad
            )
            : 0

        let gifMeasuredH =
            gifHintLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: cardContentW, height: .greatestFiniteMagnitude)
            ).height ?? layout.labelHeight(18)
        let gifHintH = max(layout.labelHeight(18), ceil(gifMeasuredH))
        let videoCardH: CGFloat =
            showsVideoSection
            ? layout.cardHeight(
                headerHeight: sectionTitleH,
                rows: [popUpH, gifHintH],
                rowGap: rowGap,
                topPadding: cardInnerPad,
                bottomPadding: cardInnerPad
            )
            : 0

        let noteMeasuredH =
            noteLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: cardContentW, height: .greatestFiniteMagnitude)
            ).height ?? layout.labelHeight(32)
        let noteH = max(layout.labelHeight(32), ceil(noteMeasuredH))
        let destCardH = layout.cardHeight(
            headerHeight: sectionTitleH,
            rows: [popUpH, noteH],
            rowGap: rowGap,
            topPadding: cardInnerPad,
            bottomPadding: cardInnerPad
        )

        var visibleCardHeights: [CGFloat] = []
        if imageCardH > 0 { visibleCardHeights.append(imageCardH) }
        if pdfCardH > 0 { visibleCardHeights.append(pdfCardH) }
        if videoCardH > 0 { visibleCardHeights.append(videoCardH) }
        visibleCardHeights.append(destCardH)

        let totalCardsH = visibleCardHeights.reduce(0, +) + CGFloat(max(0, visibleCardHeights.count - 1)) * cardGap
        let summaryH = layout.labelHeight(18)
        let skippedH = skippedCount > 0 ? layout.labelHeight(16) : 0
        let headerGap = layout.rowSpacing(4)
        let headerTopPad = layout.dimension(14)
        let headerBottomGap = layout.rowSpacing(10)
        let headerTotalH = headerTopPad + summaryH + (skippedCount > 0 ? (headerGap + skippedH) : 0) + headerBottomGap
        let cardsBottomPad = layout.dimension(12)
        let docDesiredH = ceil(headerTotalH + totalCardsH + cardsBottomPad)

        let failureCardH = layoutFailureCard(width: cardW)
        let failureSectionTotal: CGFloat = failureCardH > 0 ? (failureCardH + cardGap) : 0
        let desiredTotalH = ceil(footerHeight + dividerH + failureSectionTotal + docDesiredH)

        let clamped = layout.clampedWindowContentSize(
            desired: NSSize(width: desiredW, height: desiredTotalH),
            visibleFrame: visibleFrame
        ).contentSize

        let oldFrame = win.frame
        let targetFrameSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: clamped)).size
        if abs(oldFrame.size.width - targetFrameSize.width) > 0.5 || abs(oldFrame.size.height - targetFrameSize.height) > 0.5 {
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - targetFrameSize.height)
            win.setFrame(NSRect(origin: newOrigin, size: targetFrameSize), display: false)
        }

        let width = content.bounds.width
        let height = content.bounds.height
        let resolvedCardW = width - outerPad * 2
        let resolvedControlW = max(120, width - leftX - controlX)

        // 1. Scrollable settings cards region
        let scrollY = footerHeight + dividerH + failureSectionTotal
        let scrollH = max(layout.dimension(120), height - scrollY)
        bodyScrollView.frame = NSRect(x: 0, y: scrollY, width: width, height: scrollH)
        let docH = max(scrollH, docDesiredH)
        bodyDocView.frame = NSRect(x: 0, y: 0, width: width, height: docH)

        var cursorY = docH - headerTopPad
        cursorY -= summaryH
        summaryLabel.frame = NSRect(x: outerPad + 4, y: cursorY, width: width - (outerPad + 4) * 2, height: summaryH)
        if skippedCount > 0 {
            cursorY -= headerGap + skippedH
            skippedNoteLabel.frame = NSRect(x: outerPad + 4, y: cursorY, width: width - (outerPad + 4) * 2, height: skippedH)
        }
        cursorY -= headerBottomGap

        // Image card layout
        if showsImageSection {
            let cardY = cursorY - imageCardH
            imageCard.frame = NSRect(x: outerPad, y: cardY, width: resolvedCardW, height: imageCardH)
            var rowTop = cursorY - cardInnerPad
            imageSectionTitle.frame = NSRect(x: leftX, y: rowTop - sectionTitleH, width: width - leftX * 2, height: sectionTitleH)
            rowTop -= sectionTitleH + rowGap

            let fmtY = rowTop - popUpH
            formatRowLabel.frame = NSRect(x: leftX, y: fmtY, width: rowLabelW, height: popUpH)
            formatPopUp.frame = NSRect(x: controlX, y: fmtY, width: resolvedControlW, height: popUpH)
            rowTop = fmtY - rowGap

            let qualY = rowTop - sliderH
            qualityTitleLabel.frame = NSRect(x: leftX, y: qualY, width: rowLabelW, height: sliderH)
            let valW = layout.dimension(54)
            let hintW = layout.dimension(82)
            qualityValueLabel.frame = NSRect(x: width - leftX - valW, y: qualY, width: valW, height: sliderH)
            qualityHintLabel.frame = NSRect(x: width - leftX - hintW, y: qualY, width: hintW, height: sliderH)
            let sliderW = max(80, qualityValueLabel.frame.minX - layout.dimension(8) - controlX)
            qualitySlider.frame = NSRect(x: controlX, y: qualY, width: sliderW, height: sliderH)
            rowTop = qualY - rowGap

            let resizeRowH = max(switchH, fieldH)
            let resizeY = rowTop - resizeRowH
            resizeRowLabel.frame = NSRect(x: leftX, y: resizeY, width: rowLabelW, height: resizeRowH)
            resizeSwitch.frame = NSRect(
                x: controlX,
                y: resizeY + floor((resizeRowH - switchH) / 2),
                width: switchW,
                height: switchH
            )
            let maxDimFieldW = max(layout.dimension(88), layout.targetWidth(88))
            maxDimField.frame = NSRect(
                x: width - leftX - maxDimFieldW,
                y: resizeY + floor((resizeRowH - fieldH) / 2),
                width: maxDimFieldW,
                height: fieldH
            )
            let maxDimLabelX = resizeSwitch.frame.maxX + layout.dimension(8)
            maxDimLbl.frame = NSRect(
                x: maxDimLabelX,
                y: resizeY,
                width: max(60, maxDimField.frame.minX - layout.dimension(8) - maxDimLabelX),
                height: resizeRowH
            )
            rowTop = resizeY - rowGap

            let stripRowH = max(switchH, singleLineH)
            let stripY = rowTop - stripRowH
            stripRowLabel.frame = NSRect(x: leftX, y: stripY, width: rowLabelW, height: stripRowH)
            stripMetadataSwitch.frame = NSRect(
                x: controlX,
                y: stripY + floor((stripRowH - switchH) / 2),
                width: switchW,
                height: switchH
            )
            let stripDescX = stripMetadataSwitch.frame.maxX + layout.dimension(8)
            stripMetadataDescLabel.frame = NSRect(
                x: stripDescX,
                y: stripY,
                width: max(80, width - leftX - stripDescX),
                height: stripRowH
            )

            cursorY = cardY - cardGap
        }

        // PDF card layout
        if showsPDFSection {
            let cardY = cursorY - pdfCardH
            pdfCard.frame = NSRect(x: outerPad, y: cardY, width: resolvedCardW, height: pdfCardH)
            var rowTop = cursorY - cardInnerPad
            pdfSectionTitle.frame = NSRect(x: leftX, y: rowTop - sectionTitleH, width: width - leftX * 2, height: sectionTitleH)
            rowTop -= sectionTitleH + rowGap

            let modeY = rowTop - segH
            pdfModeRowLabel.frame = NSRect(x: leftX, y: modeY, width: rowLabelW, height: segH)
            pdfModeSegmented.frame = NSRect(x: controlX, y: modeY, width: resolvedControlW, height: segH)
            rowTop = modeY - rowGap

            let presetY = rowTop - popUpH
            pdfPresetRowLabel.frame = NSRect(x: leftX, y: presetY, width: rowLabelW, height: popUpH)
            pdfPresetPopUp.frame = NSRect(x: controlX, y: presetY, width: resolvedControlW, height: popUpH)
            rowTop = presetY - rowGap

            if showsIncludeImagesRow {
                let incRowH = max(switchH, singleLineH)
                let incY = rowTop - incRowH
                includeImagesRowLabel.frame = NSRect(x: leftX, y: incY, width: rowLabelW, height: incRowH)
                includeImagesInPDFSwitch.frame = NSRect(
                    x: controlX,
                    y: incY + floor((incRowH - switchH) / 2),
                    width: switchW,
                    height: switchH
                )
                let incDescX = includeImagesInPDFSwitch.frame.maxX + layout.dimension(8)
                includeImagesInPDFLbl.frame = NSRect(
                    x: incDescX,
                    y: incY,
                    width: max(80, width - leftX - incDescX),
                    height: incRowH
                )
            }

            cursorY = cardY - cardGap
        }

        // Video card layout
        if showsVideoSection {
            let cardY = cursorY - videoCardH
            videoCard.frame = NSRect(x: outerPad, y: cardY, width: resolvedCardW, height: videoCardH)
            var rowTop = cursorY - cardInnerPad
            videoSectionTitle.frame = NSRect(x: leftX, y: rowTop - sectionTitleH, width: width - leftX * 2, height: sectionTitleH)
            rowTop -= sectionTitleH + rowGap

            let presetY = rowTop - popUpH
            videoPresetRowLabel.frame = NSRect(x: leftX, y: presetY, width: rowLabelW, height: popUpH)
            videoPresetPopUp.frame = NSRect(x: controlX, y: presetY, width: resolvedControlW, height: popUpH)
            rowTop = presetY - rowGap

            gifHintLabel.frame = NSRect(x: leftX, y: rowTop - gifHintH, width: width - leftX * 2, height: gifHintH)
            cursorY = cardY - cardGap
        }

        // Destination card layout
        let destCardY = cursorY - destCardH
        destinationCard.frame = NSRect(x: outerPad, y: destCardY, width: resolvedCardW, height: destCardH)
        var destRowTop = cursorY - cardInnerPad
        destinationSectionTitle.frame = NSRect(x: leftX, y: destRowTop - sectionTitleH, width: width - leftX * 2, height: sectionTitleH)
        destRowTop -= sectionTitleH + rowGap

        let destY = destRowTop - popUpH
        destinationRowLabel.frame = NSRect(x: leftX, y: destY, width: rowLabelW, height: popUpH)
        destinationPopUp.frame = NSRect(x: controlX, y: destY, width: resolvedControlW, height: popUpH)
        destRowTop = destY - rowGap

        noteLabel.frame = NSRect(x: leftX, y: destRowTop - noteH, width: width - leftX * 2, height: noteH)

        // 2. Failure summary card above footer
        if failureCardH > 0 {
            failureCard.frame = NSRect(x: outerPad, y: footerHeight + dividerH + cardGap / 2, width: resolvedCardW, height: failureCardH)
        }

        // 3. Fixed footer
        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: dividerH)
        let convertWidth = max(layout.dimension(86), ceil(convertBtn.intrinsicContentSize.width))
        let cancelWidth = max(layout.dimension(80), ceil(cancelBtn.intrinsicContentSize.width))
        convertBtn.frame = NSRect(x: width - outerPad - convertWidth, y: footerBottom, width: convertWidth, height: barHeight)
        cancelBtn.frame = NSRect(x: convertBtn.frame.minX - layout.dimension(8) - cancelWidth, y: footerBottom, width: cancelWidth, height: barHeight)
        operationBar.frame = NSRect(
            x: outerPad,
            y: footerBottom,
            width: max(120, convertBtn.frame.minX - layout.dimension(10) - outerPad),
            height: barHeight
        )
        let progressHeight = layout.labelHeight(16)
        progressText.frame = NSRect(
            x: outerPad + 2,
            y: footerBottom + floor((barHeight - progressHeight) / 2),
            width: max(80, cancelBtn.frame.minX - layout.dimension(10) - (outerPad + 2)),
            height: progressHeight
        )
        operationBar.needsLayout = true
        content.needsLayout = true
        content.needsDisplay = true
    }

    private func showFailureSummary(_ failures: [MediaConversionFailure]) {
        guard !failures.isEmpty else {
            hideFailureSummary()
            return
        }
        displayedFailures = failures
        failureHeaderLabel.stringValue = String(
            format: GotooL10n.text("convert.failures.header", defaultValue: "%lld item(s) failed"),
            Int64(failures.count)
        )
        failureHeaderLabel.lineBreakMode = .byTruncatingTail

        for view in failureListDocView.subviews {
            view.removeFromSuperview()
        }
        failureRowLabels.removeAll()
        failureRowDividers.removeAll()

        for (idx, item) in failures.enumerated() {
            let text = item.displayText
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = DesignTokens.fontSmall(11.5)
            label.toolTip = text
            label.setAccessibilityLabel(text)
            failureListDocView.addSubview(label)
            failureRowLabels.append(label)

            if idx < failures.count - 1 {
                let divider = HairlineView(frame: .zero)
                failureListDocView.addSubview(divider)
                failureRowDividers.append(divider)
            }
        }

        failureCard.isHidden = false
        applyTheme()
        rebuildKeyViewLoop()
    }

    private func hideFailureSummary() {
        copyResetTask?.cancel()
        copyResetTask = nil
        copyErrorsBtn.title = GotooL10n.text("convert.failures.copyErrors", defaultValue: "Copy Errors")
        displayedFailures.removeAll()
        for view in failureListDocView.subviews {
            view.removeFromSuperview()
        }
        failureRowLabels.removeAll()
        failureRowDividers.removeAll()
        if !failureCard.isHidden {
            failureCard.isHidden = true
            relayoutVerticalSections()
            rebuildKeyViewLoop()
        }
    }

    private func formattedFailureCopyText() -> String {
        displayedFailures.map(\.displayText).joined(separator: "\n")
    }

    @objc private func copyFailureErrors() {
        let text = formattedFailureCopyText()
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)

        let copiedTitle = GotooL10n.text("convert.failures.copied", defaultValue: "Copied")
        copyErrorsBtn.title = copiedTitle
        copyErrorsBtn.invalidateIntrinsicContentSize()
        relayoutVerticalSections()

        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled else { return }
            self.copyErrorsBtn.title = GotooL10n.text("convert.failures.copyErrors", defaultValue: "Copy Errors")
            self.copyErrorsBtn.invalidateIntrinsicContentSize()
            self.relayoutVerticalSections()
        }
    }

    @objc private func closeFromFailureSummary() {
        window?.close()
    }

    private func buildSummaryText() -> String {
        var parts: [String] = []
        if !imageEntries.isEmpty {
            parts.append(
                String(
                    format: GotooL10n.text("convert.summary.images", defaultValue: "%lld image(s)"),
                    Int64(imageEntries.count)
                )
            )
        }
        if !pdfEntries.isEmpty {
            parts.append(
                String(
                    format: GotooL10n.text("convert.summary.pdfs", defaultValue: "%lld PDF(s)"),
                    Int64(pdfEntries.count)
                )
            )
        }
        if !videoEntries.isEmpty {
            parts.append(
                String(
                    format: GotooL10n.text("convert.summary.videos", defaultValue: "%lld video(s)"),
                    Int64(videoEntries.count)
                )
            )
        }
        if parts.isEmpty {
            return GotooL10n.text("convert.summary.empty", defaultValue: "No supported local media files selected")
        }
        var summary = parts.joined(separator: " · ")
        if imageEntries.count == 1, pdfEntries.isEmpty, videoEntries.isEmpty,
            let first = imageEntries.first,
            let meta = ImageToolsService.metadata(for: first.url)
        {
            summary += " · \(meta.formattedSummary)"
        }
        return summary
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        // Scrollable body host above failureCard and fixed footer
        bodyScrollView.hasVerticalScroller = true
        bodyScrollView.hasHorizontalScroller = false
        bodyScrollView.autohidesScrollers = true
        bodyScrollView.drawsBackground = false
        bodyScrollView.borderType = .noBorder
        bodyScrollView.documentView = bodyDocView
        content.addSubview(bodyScrollView)

        // Header summary
        summaryLabel.stringValue = buildSummaryText()
        summaryLabel.font = DesignTokens.fontMedium(12.5)
        summaryLabel.textColor = theme.inkPrimary
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        bodyDocView.addSubview(summaryLabel)

        if skippedCount > 0 {
            skippedNoteLabel.stringValue = String(
                format: GotooL10n.text(
                    "convert.summary.skipped",
                    defaultValue: "%lld remote or unsupported item(s) will be skipped."
                ),
                Int64(skippedCount)
            )
            skippedNoteLabel.font = DesignTokens.fontSmall(11)
            skippedNoteLabel.textColor = theme.inkTertiary
            bodyDocView.addSubview(skippedNoteLabel)
        }

        func addSectionHeader(_ label: NSTextField, title: String) {
            label.stringValue = title
            label.font = DesignTokens.fontSection(11.5)
            label.textColor = theme.inkPrimary
            sectionTitleLabels.append(label)
            bodyDocView.addSubview(label)
        }

        func addRowLabel(_ label: NSTextField, title: String) {
            label.stringValue = title
            label.font = DesignTokens.fontSmall(11.5)
            label.textColor = theme.inkSecondary
            label.alignment = .left
            formSecondaryLabels.append(label)
            bodyDocView.addSubview(label)
        }

        // 1. Images Section
        if showsImageSection {
            imageCard.showsShadow = false
            allCards.append(imageCard)
            bodyDocView.addSubview(imageCard)

            addSectionHeader(
                imageSectionTitle,
                title: GotooL10n.text("convert.section.images", defaultValue: "Images")
            )

            addRowLabel(formatRowLabel, title: GotooL10n.text("convert.images.format", defaultValue: "Format"))
            formatPopUp.setCases(ImageOutputFormat.allCases, selected: .jpeg, title: \.rawValue)
            formatPopUp.onSelect = { [weak self] _, _ in self?.formatChanged() }
            GotooAccessibilityHelpers.associateLabel(formatRowLabel, with: formatPopUp)
            bodyDocView.addSubview(formatPopUp)

            qualityTitleLabel.stringValue = GotooL10n.text("convert.images.quality", defaultValue: "Quality")
            qualityTitleLabel.font = DesignTokens.fontSmall(11.5)
            qualityTitleLabel.textColor = theme.inkSecondary
            bodyDocView.addSubview(qualityTitleLabel)

            qualitySlider.cell = GotooThemedSliderCell()
            qualitySlider.minValue = 10
            qualitySlider.maxValue = 100
            qualitySlider.doubleValue = 85
            qualitySlider.trackFillColor = theme.accent
            qualitySlider.target = self
            qualitySlider.action = #selector(sliderChanged)
            GotooAccessibilityHelpers.associateLabel(qualityTitleLabel, with: qualitySlider)
            bodyDocView.addSubview(qualitySlider)

            qualityValueLabel.font = DesignTokens.fontMonoDigits(11.5)
            qualityValueLabel.textColor = theme.inkPrimary
            bodyDocView.addSubview(qualityValueLabel)

            qualityHintLabel.stringValue = GotooL10n.text("convert.images.lossless", defaultValue: "Lossless")
            qualityHintLabel.font = DesignTokens.fontSmall(10.5)
            qualityHintLabel.textColor = theme.inkTertiary
            bodyDocView.addSubview(qualityHintLabel)

            addRowLabel(resizeRowLabel, title: GotooL10n.text("convert.images.resize", defaultValue: "Max Size"))
            resizeSwitch.onToggle = { [weak self] on in
                self?.maxDimField.isEnabled = on
                if !on {
                    self?.clearMaxDimValidationError()
                }
                let theme = AppState.shared.resolvedTheme
                self?.maxDimLbl.textColor = on ? theme.inkPrimary : theme.inkTertiary
                self?.rebuildKeyViewLoop()
            }
            GotooAccessibilityHelpers.associateLabel(resizeRowLabel, with: resizeSwitch)
            bodyDocView.addSubview(resizeSwitch)

            maxDimLbl.stringValue = GotooL10n.text("convert.images.maxDimensionPx", defaultValue: "Longest edge (px)")
            maxDimLbl.font = DesignTokens.fontSmall(11.5)
            maxDimLbl.textColor = theme.inkTertiary
            bodyDocView.addSubview(maxDimLbl)

            maxDimField.stringValue = "1920"
            maxDimField.font = DesignTokens.fontMonoDigits(12)
            maxDimField.isEnabled = false
            maxDimField.onTextChanged = { [weak self] _ in
                self?.clearMaxDimValidationError()
            }
            maxDimField.onSubmit = { [weak self] _ in self?.startConvert() }
            GotooAccessibilityHelpers.associateLabel(maxDimLbl, with: maxDimField)
            bodyDocView.addSubview(maxDimField)

            addRowLabel(stripRowLabel, title: GotooL10n.text("convert.images.privacy", defaultValue: "Privacy"))
            stripMetadataDescLabel.stringValue = GotooL10n.text(
                "convert.images.stripMetadata",
                defaultValue: "Remove EXIF, GPS & camera metadata"
            )
            stripMetadataDescLabel.font = DesignTokens.fontSmall(11.5)
            stripMetadataDescLabel.textColor = theme.inkPrimary
            bodyDocView.addSubview(stripMetadataDescLabel)

            stripMetadataSwitch.onToggle = { [weak self] on in
                let theme = AppState.shared.resolvedTheme
                self?.stripMetadataDescLabel.textColor = on ? theme.inkPrimary : theme.inkTertiary
            }
            GotooAccessibilityHelpers.associateLabel(stripMetadataDescLabel, with: stripMetadataSwitch)
            bodyDocView.addSubview(stripMetadataSwitch)
        }

        // 2. PDF Section
        if showsPDFSection {
            pdfCard.showsShadow = false
            allCards.append(pdfCard)
            bodyDocView.addSubview(pdfCard)

            addSectionHeader(
                pdfSectionTitle,
                title: GotooL10n.text("convert.section.pdf", defaultValue: "PDF Documents")
            )

            addRowLabel(pdfModeRowLabel, title: GotooL10n.text("convert.pdf.action", defaultValue: "Action"))
            pdfModeSegmented.configure(titles: PDFConversionMode.allCases.map(\.localizedTitle))
            pdfModeSegmented.selectedIndex = pdfEntries.count > 1 ? 1 : 0
            pdfModeSegmented.onSelect = { [weak self] _ in self?.pdfModeChanged() }
            GotooAccessibilityHelpers.associateLabel(pdfModeRowLabel, with: pdfModeSegmented)
            bodyDocView.addSubview(pdfModeSegmented)

            addRowLabel(pdfPresetRowLabel, title: GotooL10n.text("convert.pdf.compression", defaultValue: "Compression"))
            pdfPresetPopUp.setCases(PDFShrinkPreset.allCases, selected: .medium, title: \.localizedTitle)
            GotooAccessibilityHelpers.associateLabel(pdfPresetRowLabel, with: pdfPresetPopUp)
            bodyDocView.addSubview(pdfPresetPopUp)

            if showsIncludeImagesRow {
                addRowLabel(includeImagesRowLabel, title: GotooL10n.text("convert.pdf.mergeImages", defaultValue: "Merge"))
                includeImagesInPDFLbl.stringValue = GotooL10n.text(
                    "convert.pdf.includeImages",
                    defaultValue: "Include selected images in combined PDF"
                )
                includeImagesInPDFLbl.font = DesignTokens.fontSmall(11.5)
                bodyDocView.addSubview(includeImagesInPDFLbl)

                includeImagesInPDFSwitch.onToggle = { [weak self] _ in self?.pdfModeChanged() }
                GotooAccessibilityHelpers.associateLabel(includeImagesInPDFLbl, with: includeImagesInPDFSwitch)
                bodyDocView.addSubview(includeImagesInPDFSwitch)
            }
        }

        // 3. Video Section
        if showsVideoSection {
            videoCard.showsShadow = false
            allCards.append(videoCard)
            bodyDocView.addSubview(videoCard)

            addSectionHeader(
                videoSectionTitle,
                title: GotooL10n.text("convert.section.video", defaultValue: "Videos")
            )

            addRowLabel(videoPresetRowLabel, title: GotooL10n.text("convert.video.preset", defaultValue: "Output"))
            videoPresetPopUp.setCases(VideoConversionPreset.allCases, selected: .mp41080p, title: \.localizedTitle)
            videoPresetPopUp.onSelect = { [weak self] _, _ in self?.videoPresetChanged() }
            GotooAccessibilityHelpers.associateLabel(videoPresetRowLabel, with: videoPresetPopUp)
            bodyDocView.addSubview(videoPresetPopUp)

            gifHintLabel.stringValue = GotooL10n.text(
                "convert.video.gifHint",
                defaultValue: "Animated GIF caps at 10 fps and 640 px max width (up to 60s)."
            )
            gifHintLabel.font = DesignTokens.fontSmall(10.5)
            gifHintLabel.textColor = theme.inkTertiary
            bodyDocView.addSubview(gifHintLabel)
        }

        // 4. Destination Section
        destinationCard.showsShadow = false
        allCards.append(destinationCard)
        bodyDocView.addSubview(destinationCard)

        addSectionHeader(
            destinationSectionTitle,
            title: GotooL10n.text("convert.section.destination", defaultValue: "Destination")
        )

        addRowLabel(destinationRowLabel, title: GotooL10n.text("convert.destination.saveTo", defaultValue: "Save To"))
        destinationPopUp.setCases(ConversionDestinationMode.allCases, selected: .nextToOriginals, title: \.localizedTitle)
        destinationPopUp.onSelect = { [weak self] _, _ in self?.destinationChanged() }
        GotooAccessibilityHelpers.associateLabel(destinationRowLabel, with: destinationPopUp)
        bodyDocView.addSubview(destinationPopUp)

        noteLabel.font = DesignTokens.fontSmall(11)
        noteLabel.textColor = theme.inkTertiary
        bodyDocView.addSubview(noteLabel)

        // Inline failure summary card (hidden until a batch finishes with failures)
        failureCard.wantsLayer = true
        failureCard.layer?.cornerRadius = DesignTokens.paneCornerRadius
        failureCard.layer?.masksToBounds = true
        failureCard.isHidden = true
        failureCard.addSubview(failureHeaderIcon)
        failureCard.addSubview(failureHeaderLabel)
        failureCard.addSubview(failureHeaderDivider)

        failureScrollView.hasVerticalScroller = true
        failureScrollView.hasHorizontalScroller = false
        failureScrollView.drawsBackground = false
        failureScrollView.borderType = .noBorder
        failureScrollView.documentView = failureListDocView
        failureScrollView.setAccessibilityLabel(
            GotooL10n.text("convert.failures.listAccessibility", defaultValue: "Failed conversion items")
        )
        failureCard.addSubview(failureScrollView)
        failureCard.addSubview(failureFooterDivider)

        copyErrorsBtn.controlSize = .small
        copyErrorsBtn.font = DesignTokens.fontSmall(11.5)
        copyErrorsBtn.horizontalPadding = 10
        copyErrorsBtn.verticalPadding = 4
        copyErrorsBtn.target = self
        copyErrorsBtn.action = #selector(copyFailureErrors)
        failureCard.addSubview(copyErrorsBtn)

        closeFailureBtn.controlSize = .small
        closeFailureBtn.font = DesignTokens.fontSmall(11.5)
        closeFailureBtn.horizontalPadding = 10
        closeFailureBtn.verticalPadding = 4
        closeFailureBtn.target = self
        closeFailureBtn.action = #selector(closeFromFailureSummary)
        failureCard.addSubview(closeFailureBtn)

        content.addSubview(failureCard)

        // Footer
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        progressText.font = DesignTokens.fontSmall(11.5)
        progressText.textColor = theme.inkTertiary
        content.addSubview(progressText)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveConversion()
        }
        content.addSubview(operationBar)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        content.addSubview(cancelBtn)

        convertBtn.keyEquivalent = "\r"
        convertBtn.target = self
        convertBtn.action = #selector(startConvert)
        convertBtn.isEnabled = !convertibleEntries.isEmpty
        content.addSubview(convertBtn)

        formatChanged()
        pdfModeChanged()
        videoPresetChanged()
        destinationChanged()
    }

    @objc private func formatChanged() {
        let theme = AppState.shared.resolvedTheme
        let fmt = selectedImageFormat
        let enabled = fmt.supportsQuality
        qualitySlider.isEnabled = enabled
        qualitySlider.alphaValue = 1.0
        qualitySlider.needsDisplay = true
        qualityTitleLabel.textColor = enabled ? theme.inkSecondary : theme.inkTertiary
        qualityValueLabel.isHidden = !enabled
        qualityHintLabel.isHidden = enabled
        rebuildKeyViewLoop()
    }

    @objc private func sliderChanged() {
        qualityValueLabel.stringValue = "\(Int(qualitySlider.doubleValue.rounded()))%"
    }

    private func pdfModeChanged() {
        guard showsPDFSection else { return }
        let isCombine = selectedPDFMode == .combine
        includeImagesInPDFSwitch.isEnabled = isCombine
        let theme = AppState.shared.resolvedTheme
        includeImagesInPDFLbl.textColor = (isCombine && includeImagesInPDFSwitch.isOn) ? theme.inkPrimary : theme.inkTertiary
        rebuildKeyViewLoop()
    }

    private func videoPresetChanged() {
        guard showsVideoSection else { return }
        gifHintLabel.isHidden = selectedVideoPreset != .animatedGIF
    }

    private func destinationChanged() {
        let undoKey = AppState.shared.binding(for: .undo).displayString
        let undoHint = String(
            format: GotooL10n.text("convert.destination.undoHint", defaultValue: "Press %@ to undo."),
            undoKey
        )
        noteLabel.stringValue = "\(selectedDestinationMode.localizedDescription) \(undoHint)"
    }

    private var selectedImageFormat: ImageOutputFormat {
        formatPopUp.selectedCase(from: ImageOutputFormat.allCases) ?? .jpeg
    }

    private var selectedPDFMode: PDFConversionMode {
        let cases = PDFConversionMode.allCases
        guard cases.indices.contains(pdfModeSegmented.selectedIndex) else { return .shrink }
        return cases[pdfModeSegmented.selectedIndex]
    }

    private var selectedPDFShrinkPreset: PDFShrinkPreset {
        pdfPresetPopUp.selectedCase(from: PDFShrinkPreset.allCases) ?? .medium
    }

    private var selectedVideoPreset: VideoConversionPreset {
        videoPresetPopUp.selectedCase(from: VideoConversionPreset.allCases) ?? .mp41080p
    }

    private var selectedDestinationMode: ConversionDestinationMode {
        destinationPopUp.selectedCase(from: ConversionDestinationMode.allCases) ?? .nextToOriginals
    }

    private enum MaxDimensionValidationError: Error {
        case invalid(String)
    }

    private func validateMaxDimension() -> Result<Int?, MaxDimensionValidationError> {
        guard showsImageSection, resizeSwitch.isOn else {
            return .success(nil)
        }
        let trimmed = maxDimField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(trimmed), parsed >= 16 {
            return .success(parsed)
        }
        let errorMsg = GotooL10n.text(
            "convert.images.error.invalidMaxDimension",
            defaultValue: "Enter a whole number of at least 16 px for longest edge."
        )
        return .failure(.invalid(errorMsg))
    }

    private func clearMaxDimValidationError() {
        guard isMaxDimValidationError || maxDimField.showsValidationError else { return }
        isMaxDimValidationError = false
        maxDimField.showsValidationError = false
        progressText.stringValue = ""
        progressText.textColor = AppState.shared.resolvedTheme.inkTertiary
    }

    private func mediaAwareCompletionMessage(processedCount: Int, total: Int, failureCount: Int) -> String {
        let hasImages = !imageEntries.isEmpty
        let hasPDFs = !pdfEntries.isEmpty
        let hasVideos = !videoEntries.isEmpty
        let typeCount = (hasImages ? 1 : 0) + (hasPDFs ? 1 : 0) + (hasVideos ? 1 : 0)

        if failureCount == 0 {
            if typeCount == 1 && hasImages {
                return String(
                    format: GotooL10n.text("convert.status.completed.images", defaultValue: "Converted %lld of %lld image(s)"),
                    Int64(processedCount),
                    Int64(total)
                )
            }
            if typeCount == 1 && hasPDFs {
                return String(
                    format: GotooL10n.text("convert.status.completed.pdfs", defaultValue: "Converted %lld of %lld PDF(s)"),
                    Int64(processedCount),
                    Int64(total)
                )
            }
            if typeCount == 1 && hasVideos {
                return String(
                    format: GotooL10n.text("convert.status.completed.videos", defaultValue: "Converted %lld of %lld video(s)"),
                    Int64(processedCount),
                    Int64(total)
                )
            }
            return String(
                format: GotooL10n.text("convert.status.completed.mixed", defaultValue: "Converted %lld of %lld media items"),
                Int64(processedCount),
                Int64(total)
            )
        } else {
            if typeCount == 1 && hasImages {
                return String(
                    format: GotooL10n.text("convert.status.completedWithFailures.images", defaultValue: "Converted %lld image(s) (%lld failed)"),
                    Int64(processedCount),
                    Int64(failureCount)
                )
            }
            if typeCount == 1 && hasPDFs {
                return String(
                    format: GotooL10n.text("convert.status.completedWithFailures.pdfs", defaultValue: "Converted %lld PDF(s) (%lld failed)"),
                    Int64(processedCount),
                    Int64(failureCount)
                )
            }
            if typeCount == 1 && hasVideos {
                return String(
                    format: GotooL10n.text("convert.status.completedWithFailures.videos", defaultValue: "Converted %lld video(s) (%lld failed)"),
                    Int64(processedCount),
                    Int64(failureCount)
                )
            }
            return String(
                format: GotooL10n.text("convert.status.completedWithFailures.mixed", defaultValue: "Converted %lld media items (%lld failed)"),
                Int64(processedCount),
                Int64(failureCount)
            )
        }
    }

    public func currentOptions() -> MediaConversionOptions {
        let validatedMaxDim: Int?
        switch validateMaxDimension() {
        case .success(let value):
            validatedMaxDim = value
        case .failure:
            validatedMaxDim = nil
        }
        return MediaConversionOptions(
            imageFormat: selectedImageFormat,
            imageQuality: qualitySlider.doubleValue / 100.0,
            imageMaxDimension: validatedMaxDim,
            stripImageMetadata: stripMetadataSwitch.isOn,
            pdfMode: selectedPDFMode,
            pdfShrinkPreset: selectedPDFShrinkPreset,
            shrinkCombinedPDF: true,
            includeImagesInCombinedPDF: showsIncludeImagesRow && selectedPDFMode == .combine && includeImagesInPDFSwitch.isOn,
            videoPreset: selectedVideoPreset,
            gifFrameRate: 10,
            gifMaxWidth: 640,
            destinationMode: selectedDestinationMode
        )
    }

    public func windowWillClose(_ notification: Notification) {
        copyResetTask?.cancel()
        copyResetTask = nil
        stopConversionTask()
    }

    public override func cancelOperation(_ sender: Any?) {
        if isConverting {
            cancelActiveConversion()
        } else {
            window?.close()
        }
    }

    @objc private func cancel() {
        if isConverting {
            cancelActiveConversion()
        } else {
            window?.close()
        }
    }

    private func stopConversionTask() {
        guard isConverting || convertTask != nil || operationBar.isRunning else { return }
        convertCancelToken?.cancel()
        convertCancelToken = nil
        convertTask?.cancel()
        convertTask = nil
        convertGeneration &+= 1
        isConverting = false
        operationBar.stop(hide: true)
        cancelBtn.isHidden = false
        convertBtn.isEnabled = !convertibleEntries.isEmpty
        progressText.isHidden = false
    }

    public func cancelActiveConversion() {
        guard isConverting || convertTask != nil else { return }
        convertCancelToken?.cancel()
        convertTask?.cancel()
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var isConvertingForTesting: Bool { isConverting }
    internal var failureSummaryVisibleForTesting: Bool { !failureCard.isHidden }
    internal var failureRowTextsForTesting: [String] { failureRowLabels.map(\.stringValue) }
    internal var progressTextForTesting: String { progressText.stringValue }
    internal var copyErrorsButtonForTesting: GotooPillButton { copyErrorsBtn }
    internal var closeFailureButtonForTesting: GotooPillButton { closeFailureBtn }
    internal var failureSummaryCopyTextForTesting: String { formattedFailureCopyText() }
    internal var qualitySliderForTesting: NSSlider { qualitySlider }
    internal var resizeSwitchForTesting: GotooToggleSwitch { resizeSwitch }
    internal var stripMetadataSwitchForTesting: GotooToggleSwitch { stripMetadataSwitch }
    internal var includeImagesInPDFSwitchForTesting: GotooToggleSwitch { includeImagesInPDFSwitch }
    internal var maxDimFieldForTesting: GotooCapsuleTextField { maxDimField }
    internal var stripMetadataDescLabelForTesting: NSTextField { stripMetadataDescLabel }
    internal var includeImagesInPDFLabelForTesting: NSTextField { includeImagesInPDFLbl }
    internal var visibleCardsForTesting: [GotooCardView] { allCards }
    internal var isMaxDimValidationErrorForTesting: Bool { isMaxDimValidationError && maxDimField.showsValidationError }

    internal func setResizeEnabledForTesting(_ enabled: Bool) {
        resizeSwitch.isOn = enabled
        maxDimField.isEnabled = enabled
        if !enabled {
            clearMaxDimValidationError()
        }
    }

    internal func setMaxDimensionTextForTesting(_ text: String) {
        maxDimField.stringValue = text
    }

    internal func completionMessageForTesting(processedCount: Int, total: Int, failureCount: Int) -> String {
        mediaAwareCompletionMessage(processedCount: processedCount, total: total, failureCount: failureCount)
    }

    internal func startConvertForTesting() {
        startConvert()
    }

    @objc private func startConvert() {
        guard !convertibleEntries.isEmpty, !isConverting else { return }
        switch validateMaxDimension() {
        case .success:
            clearMaxDimValidationError()
        case .failure(.invalid(let errorMsg)):
            isMaxDimValidationError = true
            maxDimField.showsValidationError = true
            progressText.isHidden = false
            progressText.textColor = AppState.shared.resolvedTheme.danger
            progressText.setAccessibleStatus(
                errorMsg,
                priority: .high,
                channel: .fileTools,
                service: announcementService,
                element: window ?? progressText
            )
            return
        }
        let options = currentOptions()
        let targets = convertibleEntries
        let total = MediaConversionService.plannedUnitCount(entries: targets, options: options)
        guard total > 0 else { return }

        hideFailureSummary()
        stopConversionTask()
        let generation = convertGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        let batchRunner = batchRunnerForTesting
        let finalizer = BatchFinalizer(
            onBatchFinished: onBatchFinished,
            onFinished: onFinished
        )

        convertCancelToken = token
        isConverting = true
        convertBtn.isEnabled = false
        cancelBtn.isHidden = true
        progressText.isHidden = true
        operationBar.startDeterminate(status: "0 / \(total)", fraction: 0.0)

        convertTask = Task { @MainActor [weak self] in
            let outcome: MediaConversionBatchResult = await Task.detached(priority: .userInitiated) {
                await batchRunner(targets, options, token) { snapshot in
                    throttler.emit(snapshot) { progress in
                        guard let self, !token.isCancelled, self.convertGeneration == generation else { return }
                        self.operationBar.update(progress: progress)
                    }
                }
            }.value

            finalizer.finalizeOnce(with: outcome)

            guard let self, self.convertGeneration == generation else { return }
            self.convertTask = nil
            self.convertCancelToken = nil
            self.isConverting = false
            self.cancelBtn.isHidden = false
            self.convertBtn.isEnabled = !self.convertibleEntries.isEmpty
            self.progressText.isHidden = false

            let resolvedFailures: [MediaConversionFailure] =
                outcome.failureDetails.isEmpty
                ? outcome.failures.map { MediaConversionFailure(fileName: "", reason: $0) }
                : outcome.failureDetails

            if outcome.wasCancelled {
                let cancelMsg = String(
                    format: GotooL10n.text(
                        "convert.progress.cancelled",
                        defaultValue: "Cancelled (%lld of %lld completed)"
                    ),
                    Int64(outcome.processedCount),
                    Int64(total)
                )
                self.progressText.stringValue = cancelMsg
                self.operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
                if !resolvedFailures.isEmpty {
                    self.showFailureSummary(resolvedFailures)
                }
                return
            }

            if resolvedFailures.isEmpty {
                let doneMsg = self.mediaAwareCompletionMessage(
                    processedCount: outcome.processedCount,
                    total: total,
                    failureCount: 0
                )
                self.progressText.textColor = AppState.shared.resolvedTheme.inkTertiary
                self.progressText.stringValue = doneMsg
                self.operationBar.stop(hide: true, finalStatus: doneMsg, priority: .medium)
                self.window?.close()
            } else {
                let doneMsg = self.mediaAwareCompletionMessage(
                    processedCount: outcome.processedCount,
                    total: total,
                    failureCount: resolvedFailures.count
                )
                self.progressText.textColor = AppState.shared.resolvedTheme.inkTertiary
                self.progressText.stringValue = doneMsg
                self.operationBar.stop(hide: true, finalStatus: doneMsg, priority: .high)
                self.showFailureSummary(resolvedFailures)
            }
        }
    }
}

@MainActor
private final class BatchFinalizer {
    private var didFinalize = false
    private let onBatchFinished: ((MediaConversionBatchResult) -> Void)?
    private let onFinished: ((Int, [String]) -> Void)?

    init(
        onBatchFinished: ((MediaConversionBatchResult) -> Void)?,
        onFinished: ((Int, [String]) -> Void)?
    ) {
        self.onBatchFinished = onBatchFinished
        self.onFinished = onFinished
    }

    func finalizeOnce(with outcome: MediaConversionBatchResult) {
        guard !didFinalize else { return }
        didFinalize = true
        onBatchFinished?(outcome)
        onFinished?(outcome.processedCount, outcome.failures)
    }
}

@MainActor
private final class FlippedConvertFailureListView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 4. 符号链接 / 硬链接创建与修复 Sheet

@MainActor
public final class LinkCreationWindowController: GotooAccessibleWindowController, GotooThemeable, TextScaleResponsive {

    public enum LinkKind: String, Sendable, Equatable {
        case symlink
        case hardlink
    }

    public enum Mode: Sendable {
        case create(kind: LinkKind, sources: [FileEntry], defaultDestination: URL, isOppositePaneDefault: Bool)
        case retarget(entry: FileEntry, currentTarget: String)
    }

    public enum Submission: Sendable, Equatable {
        case create(kind: LinkKind, destinationDirectory: URL, customSingleName: String?, useRelativePath: Bool)
        case retarget(newTargetPath: String, useRelativePath: Bool)
    }

    private let mode: Mode
    private var submission: Submission?
    private var didFinish = false

    private let headerLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(14), alignment: .left)
    private let summaryCard = BackgroundView(frame: .zero)
    private let summaryTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12), alignment: .left)
    private let summaryDetailLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)

    private let primaryPathLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5), alignment: .left)
    private let primaryPathField = GotooCapsuleTextField(frame: .zero)
    private let browseButton = GotooPillButton(
        title: GotooL10n.text("linkSheet.browseButton", defaultValue: "Browse…"),
        style: .neutral
    )

    private let linkNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("linkSheet.linkNameLabel", defaultValue: "Link Name"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let linkNameField = GotooCapsuleTextField(frame: .zero)
    private let batchHintLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)

    private let relativePathCheck = GotooCheckBox(
        title: GotooL10n.text("linkSheet.useRelativePath", defaultValue: "Use relative path when possible"),
        isChecked: false
    )
    private let previewLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5), alignment: .left)

    private let cancelButton = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let confirmButton = GotooPillButton(
        title: GotooL10n.text("linkSheet.createButton", defaultValue: "Create"),
        style: .accent
    )

    private var hasUserEditedLinkName = false

    internal var primaryPathFieldForTesting: GotooCapsuleTextField { primaryPathField }
    internal var linkNameFieldForTesting: GotooCapsuleTextField { linkNameField }
    internal var relativePathCheckForTesting: GotooCheckBox { relativePathCheck }
    internal var confirmButtonForTesting: GotooPillButton { confirmButton }
    internal var browseButtonForTesting: GotooPillButton { browseButton }
    internal var summaryTitleLabelForTesting: NSTextField { summaryTitleLabel }
    internal var summaryDetailLabelForTesting: NSTextField { summaryDetailLabel }
    internal var previewLabelForTesting: NSTextField { previewLabel }
    internal var submissionForTesting: Submission? { submission }

    public static func presentSheet(
        in hostWindow: NSWindow?,
        mode: Mode
    ) async -> Submission? {
        let ctrl = LinkCreationWindowController(mode: mode)
        if let win = ctrl.window {
            let response = await WindowSheetCoordinator.presentCustomSheet(win, in: hostWindow)
            if response == .cancel && !ctrl.didFinish {
                ctrl.submission = nil
            }
        }
        return ctrl.submission
    }

    public init(mode: Mode) {
        self.mode = mode
        let layout = UtilityWindowScaledLayout()
        let desiredHeight: CGFloat
        switch mode {
        case .create(let kind, _, _, _):
            desiredHeight = kind == .symlink ? 292 : 254
        case .retarget:
            desiredHeight = 258
        }
        let initialSize = layout.clampedWindowContentSize(
            desired: NSSize(width: layout.dimension(520), height: layout.dimension(desiredHeight)),
            visibleFrame: NSScreen.main?.visibleFrame
        ).contentSize
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = Self.windowTitle(for: mode)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI()
        configureInitialState()
        registerForThemeUpdates()
        applyTheme()
        applyTextScale()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func windowTitle(for mode: Mode) -> String {
        switch mode {
        case .create(let kind, let sources, _, _):
            let isBatch = sources.count > 1
            switch kind {
            case .symlink:
                return isBatch
                    ? GotooL10n.text("linkSheet.title.createSymlinksBatch", defaultValue: "Create Symbolic Links")
                    : GotooL10n.text("linkSheet.title.createSymlink", defaultValue: "Create Symbolic Link")
            case .hardlink:
                return isBatch
                    ? GotooL10n.text("linkSheet.title.createHardlinksBatch", defaultValue: "Create Hard Links")
                    : GotooL10n.text("linkSheet.title.createHardlink", defaultValue: "Create Hard Link")
            }
        case .retarget(let entry, _):
            return entry.isBrokenSymlink
                ? GotooL10n.text("linkSheet.title.repairBrokenSymlink", defaultValue: "Repair Broken Symlink")
                : GotooL10n.text("linkSheet.title.editSymlinkTarget", defaultValue: "Edit Symlink Target")
        }
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        headerLabel.stringValue = Self.windowTitle(for: mode)
        headerLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(headerLabel)

        summaryCard.cornerRadius = DesignTokens.radiusPanel
        summaryTitleLabel.lineBreakMode = .byTruncatingMiddle
        summaryDetailLabel.lineBreakMode = .byTruncatingMiddle
        summaryCard.addSubview(summaryTitleLabel)
        summaryCard.addSubview(summaryDetailLabel)
        content.addSubview(summaryCard)

        primaryPathLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(primaryPathLabel)

        primaryPathField.lineBreakMode = .byTruncatingHead
        primaryPathField.onTextChanged = { [weak self] _ in
            self?.handlePrimaryPathChanged()
        }
        primaryPathField.onSubmit = { [weak self] _ in
            self?.handleConfirm()
        }
        content.addSubview(primaryPathField)

        browseButton.target = self
        browseButton.action = #selector(handleBrowse)
        content.addSubview(browseButton)

        linkNameLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(linkNameLabel)

        linkNameField.lineBreakMode = .byTruncatingMiddle
        linkNameField.onTextChanged = { [weak self] _ in
            guard let self else { return }
            self.hasUserEditedLinkName = true
            self.updateValidationAndPreview()
        }
        linkNameField.onSubmit = { [weak self] _ in
            self?.handleConfirm()
        }
        content.addSubview(linkNameField)

        batchHintLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(batchHintLabel)

        relativePathCheck.onToggle = { [weak self] _ in
            self?.updateValidationAndPreview()
        }
        content.addSubview(relativePathCheck)

        previewLabel.lineBreakMode = .byTruncatingMiddle
        content.addSubview(previewLabel)

        cancelButton.keyEquivalent = "\u{1B}"
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        content.addSubview(cancelButton)

        confirmButton.keyEquivalent = "\r"
        confirmButton.target = self
        confirmButton.action = #selector(handleConfirm)
        content.addSubview(confirmButton)
    }

    private func configureInitialState() {
        switch mode {
        case .create(let kind, let sources, let defaultDestination, let isOppositePaneDefault):
            primaryPathLabel.stringValue = GotooL10n.text("linkSheet.destinationLabel", defaultValue: "Destination Folder")
            primaryPathField.stringValue = defaultDestination.path
            primaryPathField.placeholderString = GotooL10n.text("linkSheet.destinationPlaceholder", defaultValue: "Enter or browse destination folder")
            confirmButton.title = GotooL10n.text("linkSheet.createButton", defaultValue: "Create")

            if sources.count == 1, let single = sources.first {
                summaryTitleLabel.stringValue = single.name
                summaryDetailLabel.stringValue =
                    isOppositePaneDefault
                    ? GotooL10n.text("linkSheet.summary.oppositePaneDefault", defaultValue: "Pre-filled with opposite pane folder")
                    : single.url.deletingLastPathComponent().path
                linkNameLabel.isHidden = false
                linkNameField.isHidden = false
                batchHintLabel.isHidden = true
                linkNameField.stringValue = defaultSingleLinkName(for: single, kind: kind, destination: defaultDestination)
                linkNameField.placeholderString = single.name
            } else {
                summaryTitleLabel.stringValue = String(
                    format: GotooL10n.text("linkSheet.summary.batchCount", defaultValue: "%d items selected"),
                    sources.count
                )
                let directoryCount = sources.filter(\.isDirectory).count
                if kind == .hardlink && directoryCount > 0 {
                    summaryDetailLabel.stringValue = String(
                        format: GotooL10n.text("linkSheet.summary.hardlinkSkipDirs", defaultValue: "%d folder(s) will be skipped (hard links require files)"),
                        directoryCount
                    )
                } else if isOppositePaneDefault {
                    summaryDetailLabel.stringValue = GotooL10n.text(
                        "linkSheet.summary.oppositePaneDefault",
                        defaultValue: "Pre-filled with opposite pane folder"
                    )
                } else {
                    summaryDetailLabel.stringValue = GotooL10n.text("linkSheet.summary.batchNaming", defaultValue: "Links keep each item's original name")
                }
                linkNameLabel.isHidden = true
                linkNameField.isHidden = true
                batchHintLabel.isHidden = false
                batchHintLabel.stringValue = GotooL10n.text(
                    "linkSheet.batchNameNote",
                    defaultValue: "Each selected item will be linked individually into the destination folder."
                )
            }

            let isSymlink = (kind == .symlink)
            relativePathCheck.isHidden = !isSymlink
            previewLabel.isHidden = !isSymlink

        case .retarget(let entry, let currentTarget):
            primaryPathLabel.stringValue = GotooL10n.text("linkSheet.targetPathLabel", defaultValue: "Target Path")
            primaryPathField.stringValue = currentTarget
            primaryPathField.placeholderString = GotooL10n.text("linkSheet.targetPlaceholder", defaultValue: "Enter or browse new symlink target")
            confirmButton.title =
                entry.isBrokenSymlink
                ? GotooL10n.text("linkSheet.repairButton", defaultValue: "Repair")
                : GotooL10n.text("linkSheet.updateButton", defaultValue: "Update")

            summaryTitleLabel.stringValue = entry.name
            summaryDetailLabel.stringValue = String(
                format: GotooL10n.text("linkSheet.currentTargetFormat", defaultValue: "Current target: %@"),
                currentTarget.isEmpty ? "—" : currentTarget
            )

            linkNameLabel.isHidden = true
            linkNameField.isHidden = true
            batchHintLabel.isHidden = true
            relativePathCheck.isHidden = false
            relativePathCheck.isChecked = !currentTarget.isEmpty && !currentTarget.hasPrefix("/")
            previewLabel.isHidden = false
        }

        updateValidationAndPreview()
    }

    private func defaultSingleLinkName(for entry: FileEntry, kind: LinkKind, destination: URL) -> String {
        let sameParent =
            entry.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            == destination.resolvingSymlinksInPath().standardizedFileURL.path
        if !sameParent {
            return entry.name
        }
        switch kind {
        case .symlink:
            return String(
                format: GotooL10n.text("fileService.symlinkNameFormat", defaultValue: "%@ symlink"),
                entry.name
            )
        case .hardlink:
            return FileService.uniqueCopyName(destination, entry.name).lastPathComponent
        }
    }

    private func handlePrimaryPathChanged() {
        if case .create(let kind, let sources, _, _) = mode,
            sources.count == 1,
            let single = sources.first,
            !hasUserEditedLinkName
        {
            let trimmedDest = primaryPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDest.isEmpty {
                let destURL = URL(fileURLWithPath: (trimmedDest as NSString).expandingTildeInPath, isDirectory: true)
                linkNameField.stringValue = defaultSingleLinkName(for: single, kind: kind, destination: destURL)
            }
        }
        updateValidationAndPreview()
    }

    private func updateValidationAndPreview() {
        let trimmedPrimary = primaryPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .create(let kind, let sources, _, _):
            var isValid = !trimmedPrimary.isEmpty
            if sources.count == 1 {
                let trimmedName = linkNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedName.isEmpty && !FileService.isValidItemName(trimmedName) {
                    isValid = false
                }
            }
            confirmButton.isEnabled = isValid

            if kind == .symlink {
                if !trimmedPrimary.isEmpty, let first = sources.first {
                    let destURL = URL(fileURLWithPath: (trimmedPrimary as NSString).expandingTildeInPath, isDirectory: true)
                    let targetStr =
                        relativePathCheck.isChecked
                        ? FileService.relativeSymlinkDestination(from: destURL, to: first.url)
                        : first.url.standardizedFileURL.path
                    previewLabel.stringValue = String(
                        format: GotooL10n.text("linkSheet.targetPreviewFormat", defaultValue: "Target: %@"),
                        targetStr
                    )
                } else {
                    previewLabel.stringValue = ""
                }
            }

        case .retarget(let entry, _):
            confirmButton.isEnabled = !trimmedPrimary.isEmpty
            if !trimmedPrimary.isEmpty {
                let resolved = FileService.resolvedSymlinkDestination(
                    targetPath: trimmedPrimary,
                    linkParentDirectory: entry.url.deletingLastPathComponent(),
                    useRelativePath: relativePathCheck.isChecked
                )
                previewLabel.stringValue = String(
                    format: GotooL10n.text("linkSheet.targetPreviewFormat", defaultValue: "Target: %@"),
                    resolved
                )
            } else {
                previewLabel.stringValue = ""
            }
        }
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        if !linkNameField.isHidden {
            return linkNameField.textField
        }
        return primaryPathField.textField
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        headerLabel.textColor = theme.inkPrimary
        summaryCard.backgroundColor = theme.surfaceRaised
        summaryCard.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        if case .retarget(let entry, _) = mode, entry.isBrokenSymlink {
            summaryCard.borderColor = theme.danger.withAlphaComponent(theme.isIncreasedContrast ? 0.85 : 0.45)
            summaryDetailLabel.textColor = theme.danger
        } else {
            summaryCard.borderColor = theme.hairline
            summaryDetailLabel.textColor = theme.inkSecondary
        }
        summaryTitleLabel.textColor = theme.inkPrimary

        primaryPathLabel.textColor = theme.inkSecondary
        primaryPathField.applyTheme()
        browseButton.needsDisplay = true

        linkNameLabel.textColor = theme.inkSecondary
        linkNameField.applyTheme()
        batchHintLabel.textColor = theme.inkSecondary

        relativePathCheck.applyTheme()
        previewLabel.textColor = theme.inkTertiary

        cancelButton.needsDisplay = true
        confirmButton.needsDisplay = true
    }

    public func applyTextScale() {
        headerLabel.font = DesignTokens.fontTitle(14)
        summaryTitleLabel.font = DesignTokens.fontMedium(12)
        summaryDetailLabel.font = DesignTokens.fontSmall(11)
        primaryPathLabel.font = DesignTokens.fontSmall(11.5)
        primaryPathField.applyTextScale()
        browseButton.font = DesignTokens.fontSmall(12)
        browseButton.invalidateIntrinsicContentSize()
        linkNameLabel.font = DesignTokens.fontSmall(11.5)
        linkNameField.applyTextScale()
        batchHintLabel.font = DesignTokens.fontSmall(11)
        relativePathCheck.applyTextScale()
        previewLabel.font = DesignTokens.fontMonoDigits(10.5)
        cancelButton.font = DesignTokens.fontSmall(12)
        cancelButton.invalidateIntrinsicContentSize()
        confirmButton.font = DesignTokens.fontSmall(12)
        confirmButton.invalidateIntrinsicContentSize()
        layoutViews()
    }

    private func layoutViews() {
        guard let win = window, let content = win.contentView else { return }
        let layout = UtilityWindowScaledLayout()
        let padX: CGFloat = 20
        let padTop: CGFloat = 18
        let padBottom: CGFloat = 16
        let gap: CGFloat = layout.rowSpacing(10)
        let width = content.bounds.width
        let innerW = max(280, width - padX * 2)

        let headerH = layout.labelHeight(20)
        let cardH = layout.cardHeight(
            rows: [layout.labelHeight(17), layout.labelHeight(16)],
            rowGap: 4,
            topPadding: 10,
            bottomPadding: 10
        )
        let labelH = layout.labelHeight(16)
        let fieldH = layout.targetHeight(28)
        let checkH = max(DesignTokens.minPointerTarget, relativePathCheck.intrinsicContentSize.height)
        let previewH = layout.labelHeight(16)
        let btnH = layout.targetHeight(28)

        var y = content.bounds.height - padTop

        y -= headerH
        headerLabel.frame = NSRect(x: padX, y: y, width: innerW, height: headerH)

        y -= (gap + cardH)
        summaryCard.frame = NSRect(x: padX, y: y, width: innerW, height: cardH)
        let cardPadX: CGFloat = 12
        let cardInnerW = max(120, innerW - cardPadX * 2)
        summaryTitleLabel.frame = NSRect(
            x: cardPadX,
            y: cardH - 10 - layout.labelHeight(17),
            width: cardInnerW,
            height: layout.labelHeight(17)
        )
        summaryDetailLabel.frame = NSRect(
            x: cardPadX,
            y: 10,
            width: cardInnerW,
            height: layout.labelHeight(16)
        )

        y -= (gap + labelH)
        primaryPathLabel.frame = NSRect(x: padX, y: y, width: innerW, height: labelH)

        let browseW = max(78, ceil(browseButton.intrinsicContentSize.width) + 12)
        y -= (4 + fieldH)
        primaryPathField.frame = NSRect(x: padX, y: y, width: max(120, innerW - browseW - 8), height: fieldH)
        browseButton.frame = NSRect(x: padX + innerW - browseW, y: y, width: browseW, height: fieldH)

        if !linkNameField.isHidden {
            y -= (gap + labelH)
            linkNameLabel.frame = NSRect(x: padX, y: y, width: innerW, height: labelH)
            y -= (4 + fieldH)
            linkNameField.frame = NSRect(x: padX, y: y, width: innerW, height: fieldH)
        } else if !batchHintLabel.isHidden {
            y -= (gap + labelH)
            batchHintLabel.frame = NSRect(x: padX, y: y, width: innerW, height: labelH)
        }

        if !relativePathCheck.isHidden {
            y -= (gap + checkH)
            relativePathCheck.frame = NSRect(x: padX, y: y, width: innerW, height: checkH)
        }

        if !previewLabel.isHidden {
            y -= (4 + previewH)
            previewLabel.frame = NSRect(x: padX, y: y, width: innerW, height: previewH)
        }

        let confirmW = max(84, ceil(confirmButton.intrinsicContentSize.width) + 16)
        let cancelW = max(78, ceil(cancelButton.intrinsicContentSize.width) + 16)
        confirmButton.frame = NSRect(x: padX + innerW - confirmW, y: padBottom, width: confirmW, height: btnH)
        cancelButton.frame = NSRect(x: confirmButton.frame.minX - 8 - cancelW, y: padBottom, width: cancelW, height: btnH)
    }

    @objc private func handleBrowse() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        switch mode {
        case .create:
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = GotooL10n.text("common.choose", defaultValue: "Choose")
            let currentPath = primaryPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentPath.isEmpty {
                panel.directoryURL = URL(fileURLWithPath: (currentPath as NSString).expandingTildeInPath, isDirectory: true)
            }
        case .retarget(let entry, _):
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.canCreateDirectories = false
            panel.prompt = GotooL10n.text("common.choose", defaultValue: "Choose")
            panel.directoryURL = entry.url.deletingLastPathComponent()
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let chosen = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: self.window) else {
                return
            }
            self.primaryPathField.stringValue = chosen.path
            self.handlePrimaryPathChanged()
        }
    }

    @objc private func handleCancel() {
        cancelForTesting()
    }

    @objc private func handleConfirm() {
        submitForTesting()
    }

    @discardableResult
    internal func submitForTesting() -> Submission? {
        guard confirmButton.isEnabled else { return nil }
        let trimmedPrimary = primaryPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrimary.isEmpty else { return nil }

        let result: Submission
        switch mode {
        case .create(let kind, let sources, _, _):
            let destURL = URL(fileURLWithPath: (trimmedPrimary as NSString).expandingTildeInPath, isDirectory: true)
            let customName: String?
            if sources.count == 1 {
                let trimmedName = linkNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                customName = trimmedName.isEmpty ? nil : trimmedName
            } else {
                customName = nil
            }
            result = .create(
                kind: kind,
                destinationDirectory: destURL,
                customSingleName: customName,
                useRelativePath: kind == .symlink && relativePathCheck.isChecked
            )
        case .retarget:
            result = .retarget(
                newTargetPath: trimmedPrimary,
                useRelativePath: relativePathCheck.isChecked
            )
        }

        submission = result
        didFinish = true
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
        return result
    }

    internal func cancelForTesting() {
        submission = nil
        didFinish = true
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }
}
