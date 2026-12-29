import AppKit
import Foundation
import GotooAI
import UniformTypeIdentifiers

// MARK: - 1. 增强版文件简介窗口 (⌘I)

@MainActor
public final class FileInfoWindowController: GotooAccessibleWindowController, GotooThemeable {

    public struct RemotePermissionContext: Sendable {
        public let serverKind: ServerProtocolKind
        public let supportsRecursiveChmod: Bool
        public let onApplyPermissions: @Sendable (_ mode: Int, _ recursive: Bool) async -> OpResult

        public init(
            serverKind: ServerProtocolKind,
            supportsRecursiveChmod: Bool,
            onApplyPermissions: @escaping @Sendable (_ mode: Int, _ recursive: Bool) async -> OpResult
        ) {
            self.serverKind = serverKind
            self.supportsRecursiveChmod = supportsRecursiveChmod
            self.onApplyPermissions = onApplyPermissions
        }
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
    }

    private struct WriteRefreshResult: Sendable {
        let opResult: OpResult
        let refreshedEntries: [URL: FileEntry]
    }

    private struct TagWriteRefreshResult: Sendable {
        let report: FileService.FinderTagOperationReport
        let refreshedEntries: [URL: FileEntry]
    }

    private static let inspectorDebounceDuration: Duration = .milliseconds(75)

    private var entries: [FileEntry]
    private var remotePermissionContext: RemotePermissionContext?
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
    public var isCommentEditable: Bool { commentField.isEnabled }
    public var displayedCommentText: String { commentField.stringValue }
    public var commentPlaceholderText: String { commentField.placeholderString ?? "" }
    public var displayedPermissionsText: String { permCodeLabel.stringValue }
    public var displayedOctalText: String { permOctalField.stringValue }
    public var displayedOwnerGroupText: String { ownerGroupValLabel.stringValue }
    public var displayedOriginalTargetText: String { origValLabel.stringValue }
    public var displayedSizeText: String {
        isMultiSelectionMode ? multiSizeValLabel.stringValue : sizeValLabel.stringValue
    }
    public var statusHintTextForTesting: String { statusHintLabel.stringValue }

    public var onRenamed: ((FileEntry, String) -> Void)?
    public var onMetadataChanged: (() -> Void)?
    public var onCalculateHash: ((FileEntry) -> Void)?

    // Persistent mode containers (reused across all selection updates)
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
    private let singleSizeKeyLabel = NSTextField(labelWithString: "大小")
    private let sizeValLabel = NSTextField(labelWithString: "—")
    private let singleDimsKeyLabel = NSTextField(labelWithString: "")
    private let dimsValLabel = NSTextField(labelWithString: "—")
    private let singleDatesKeyLabel = NSTextField(labelWithString: "日期")
    private let datesValLabel = NSTextField(labelWithString: "")
    private let singleOwnerGroupKeyLabel = NSTextField(labelWithString: "")
    private let ownerGroupValLabel = NSTextField(labelWithString: "")
    private let singleOrigKeyLabel = NSTextField(labelWithString: "")
    private let origValLabel = NSTextField(labelWithString: "")
    private let singlePathKeyLabel = NSTextField(labelWithString: "位置")
    private let pathValLabel = NSTextField(labelWithString: "")
    private let copyPathBtn = GotooPillButton(title: "复制", symbol: "doc.on.doc", style: .ghost)

    // Multi-item mode views
    private let multiIconView = NSImageView()
    private let multiTitleLabel = NSTextField(labelWithString: "")
    private let multiSubtitleLabel = NSTextField(labelWithString: "")
    private let multiInfoCard = GotooCardView(frame: .zero)
    private let multiSizeKeyLabel = NSTextField(labelWithString: "总大小")
    private let multiSizeValLabel = NSTextField(labelWithString: "—")
    private let multiPathKeyLabel = NSTextField(labelWithString: "位置")
    private let multiPathValLabel = NSTextField(labelWithString: "")
    private let copyAllBtn = GotooPillButton(title: "复制路径", symbol: "doc.on.doc", style: .ghost)
    private let multiKindKeyLabel = NSTextField(labelWithString: "种类")
    private let multiKindValLabel = NSTextField(labelWithString: "")

    // Shared metadata card & controls
    private let metaCard = GotooCardView(frame: .zero)
    private let tagTitleLabel = NSTextField(labelWithString: "标签")
    private let clearTagBtn = GotooPillButton(title: "清除标签", style: .neutral)
    private var tagDotButtons: [(button: GotooHoverButton, name: String, color: NSColor)] = []
    private let tagTokenField = FinderTagTokenField(frame: .zero)
    private var previousCommonTags: [String] = []
    private let div1 = HairlineView(frame: .zero)

    private let cmtTitleLabel = NSTextField(labelWithString: "访达备注")
    private let commentField = GotooCapsuleTextField(frame: .zero)
    private let saveCommentBtn = GotooPillButton(title: "保存备注", style: .neutral)
    private let div2 = HairlineView(frame: .zero)

    private let openWithTitleLabel = NSTextField(labelWithString: "打开方式")
    private let openWithPopUp = GotooPopUpButton(frame: .zero)
    private let changeAllBtn = GotooPillButton(title: "全部更改…", style: .neutral)
    private var openWithAppURLs: [URL] = []
    private var openWithAppDisplayNames: [String] = []
    private var selectedOpenWithAppURL: URL?
    private var cachedCommonContentTypeIdentifier: String?
    private var hasMixedOpenWithOption = false
    private let divOpenWith = HairlineView(frame: .zero)

    private let permTitleLabel = NSTextField(labelWithString: "读写权限")
    private let permCodeLabel = NSTextField(labelWithString: "")
    private let applyEnclosedBtn = GotooPillButton(title: "应用到包含项…", style: .neutral)
    private let applyPermBtn = GotooPillButton(title: "应用权限", style: .neutral)
    private var permRoleLabels: [NSTextField] = []
    private var permChecks: [[GotooPillButton]] = []
    private let octalLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.octalMode", defaultValue: "Octal"))
    private let permOctalField = GotooCapsuleTextField(frame: .zero)
    private var currentSpecialBits: Int = 0
    private var isUpdatingOctalField = false
    private var isMixedPermissionsDisplay = false
    private let div3 = HairlineView(frame: .zero)

    private let lockedCheck = GotooCheckBox(title: "已锁定 (防止修改与删除)", isChecked: false)
    private let hideExtensionCheck = GotooCheckBox(title: "隐藏扩展名", isChecked: false)

    // Shared footer views
    private let footerDivider = HairlineView(frame: .zero)
    private let statusHintLabel = NSTextField(labelWithString: "")
    private let hashBtn = GotooPillButton(title: "计算哈希…", style: .neutral)
    private let closeBtn = GotooPillButton(title: "关闭", style: .neutral)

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
    private var isWritingPermissions = false
    private var isWritingComment = false
    private var isWritingLock = false
    private var isWritingHideExtension = false
    private var isWritingTags = false

    nonisolated(unsafe) private var dirSizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var metadataTask: Task<Void, Never>?
    private var pendingWriteTasks: [UUID: Task<Void, Never>] = [:]

    private var localEditableEntries: [FileEntry] {
        entries.filter { !$0.isRemote && !$0.isArchiveMember && $0.url.isFileURL }
    }

    private var remoteEditableCandidateEntries: [FileEntry] {
        entries.filter { $0.isRemote && !$0.isArchiveMember }
    }

    deinit {
        dirSizeTask?.cancel()
        metadataTask?.cancel()
    }

    public convenience init(
        entry: FileEntry,
        remotePermissionContext: RemotePermissionContext? = nil,
        isInspectorMode: Bool = false
    ) {
        self.init(entries: [entry], remotePermissionContext: remotePermissionContext, isInspectorMode: isInspectorMode)
    }

    public init(
        entries: [FileEntry],
        remotePermissionContext: RemotePermissionContext? = nil,
        isInspectorMode: Bool = false
    ) {
        let safeEntries: [FileEntry]
        if isInspectorMode {
            safeEntries = entries
        } else {
            safeEntries = entries.isEmpty ? [Self.fallbackHomeEntry()] : entries
        }
        self.entries = safeEntries
        self.remotePermissionContext = remotePermissionContext
        self.isInspectorMode = isInspectorMode

        let metrics = Self.computeWindowMetrics(for: safeEntries, isInspectorMode: isInspectorMode, resolvedOriginalText: nil)
        self.resolvedOriginalText = metrics.originalText
        self.ownerGroupDisplayText = metrics.ownerGroupText

        let win: NSWindow
        if isInspectorMode {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 472, height: metrics.height),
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
                contentRect: NSRect(x: 0, y: 0, width: 472, height: metrics.height),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
        }
        win.title = metrics.title
        win.isReleasedWhenClosed = false
        super.init(window: win)
        setupPersistentViewHierarchy()
        registerForThemeUpdates()
        updateUIForCurrentEntries()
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
        let height: CGFloat
        let title: String
    }

    private static func computeWindowMetrics(
        for entries: [FileEntry],
        isInspectorMode: Bool,
        resolvedOriginalText: String?
    ) -> WindowMetrics {
        if entries.isEmpty {
            return WindowMetrics(
                originalText: nil,
                ownerGroupText: nil,
                height: 260,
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

        let height: CGFloat
        if isMulti {
            height = 622
        } else {
            let extraImage: CGFloat = primary.isImage ? 28 : 0
            let extraOrig: CGFloat = origText != nil ? 28 : 0
            let extraOwnerGroup: CGFloat = ownerGroupText != nil ? 28 : 0
            height = 620 + extraImage + extraOrig + extraOwnerGroup
        }

        let title: String
        if isInspectorMode {
            title =
                isMulti
                ? String(format: GotooL10n.text("fileInfo.inspector.titleMultiple", defaultValue: "Inspector (%d Items)"), entries.count)
                : String(format: GotooL10n.text("fileInfo.inspector.titleSingle", defaultValue: "%@ Inspector"), primary.name)
        } else {
            title = isMulti ? "多项简介（\(entries.count) 个项目）" : "\(primary.name) 简介"
        }

        return WindowMetrics(
            originalText: origText,
            ownerGroupText: ownerGroupText,
            height: height,
            title: title
        )
    }

    public func updateSelection(entries newEntries: [FileEntry], remotePermissionContext newRemoteContext: RemotePermissionContext? = nil) {
        dirSizeTask?.cancel()
        dirSizeTask = nil
        metadataTask?.cancel()
        metadataTask = nil
        selectionGeneration &+= 1
        isWritingPermissions = false
        isWritingComment = false
        isWritingLock = false
        isWritingHideExtension = false
        isWritingTags = false

        if isInspectorMode {
            self.entries = newEntries
        } else {
            self.entries = newEntries.isEmpty ? [Self.fallbackHomeEntry()] : newEntries
        }
        self.remotePermissionContext = newRemoteContext

        let metrics = Self.computeWindowMetrics(for: self.entries, isInspectorMode: isInspectorMode, resolvedOriginalText: nil)
        self.resolvedOriginalText = metrics.originalText
        self.ownerGroupDisplayText = metrics.ownerGroupText

        applyWindowMetrics(metrics)
        updateUIForCurrentEntries()
    }

    private func applyWindowMetrics(_ metrics: WindowMetrics) {
        guard let win = window else { return }
        let oldFrame = win.frame
        let targetSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 472, height: metrics.height)).size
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
        content.addSubview(emptyModeContainer)

        // 2. Single-item mode container
        singleIconView.imageScaling = .scaleProportionallyUpOrDown
        singleIconView.contentTintColor = nil
        singleModeContainer.addSubview(singleIconView)

        nameField.font = DesignTokens.fontTitle(14.5)
        nameField.showsBorderOnlyWhenFocused = true
        nameField.setAccessibilityLabel("文件名称")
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
        configureInfoRow(keyLabel: singleDatesKeyLabel, valLabel: datesValLabel, in: infoCard.contentContainer)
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
        content.addSubview(singleModeContainer)

        // 3. Multi-item mode container
        multiIconView.imageScaling = .scaleProportionallyUpOrDown
        let stackImg =
            NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "多项简介")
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
        content.addSubview(multiModeContainer)

        // 4. Shared metadata container
        metaCard.showsShadow = false
        metadataContainer.addSubview(metaCard)

        tagTitleLabel.font = DesignTokens.fontSmall(12)
        secondaryLabels.append(tagTitleLabel)
        metadataContainer.addSubview(tagTitleLabel)

        for pair in FileService.standardTagPalette {
            let dot = GotooHoverButton(title: "", target: self, action: #selector(applyTag(_:)))
            dot.isBordered = false
            let tip = "标记为「\(pair.name)」"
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

        let roles = ["所有者", "群组", "其他人"]
        let bits = ["读 (r)", "写 (w)", "执行 (x)"]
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
        content.addSubview(metadataContainer)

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
        guard let content = window?.contentView else { return }
        let W = content.bounds.width
        let H = content.bounds.height

        // Shared footer
        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        closeBtn.frame = NSRect(x: W - 96, y: 14, width: 80, height: 28)

        if entries.isEmpty {
            hashBtn.isHidden = true
            statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 126, height: 16)

            let containerY: CGFloat = 51
            let containerH = max(0, H - containerY)
            emptyModeContainer.frame = NSRect(x: 0, y: containerY, width: W, height: containerH)
            emptyIconView.frame = NSRect(x: (W - 42) / 2, y: H - 108 - containerY, width: 42, height: 42)
            emptyTitleLabel.frame = NSRect(x: 24, y: H - 140 - containerY, width: W - 48, height: 22)
            emptySubtitleLabel.frame = NSRect(x: 32, y: H - 182 - containerY, width: W - 64, height: 36)
            return
        }

        let isMulti = entries.count > 1
        let cardBottomY: CGFloat

        if isMulti {
            hashBtn.isHidden = true
            statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 126, height: 16)

            let infoCardH: CGFloat = 104
            cardBottomY = H - 68 - (infoCardH + 14)
            multiModeContainer.frame = NSRect(x: 0, y: cardBottomY, width: W, height: max(0, H - cardBottomY))

            let headerY = infoCardH + 14
            multiIconView.frame = NSRect(x: 20, y: headerY, width: 48, height: 48)
            multiTitleLabel.frame = NSRect(x: 78, y: headerY + 23, width: W - 98, height: 22)
            multiSubtitleLabel.frame = NSRect(x: 78, y: headerY + 3, width: W - 98, height: 16)

            multiInfoCard.frame = NSRect(x: 16, y: 0, width: W - 32, height: infoCardH)
            let cardW = multiInfoCard.bounds.width
            var rowY = infoCardH - 30
            multiSizeKeyLabel.frame = NSRect(x: 12, y: rowY, width: 48, height: 16)
            multiSizeValLabel.frame = NSRect(x: 66, y: rowY, width: cardW - 66 - 14, height: 16)

            rowY -= 28
            multiPathKeyLabel.frame = NSRect(x: 12, y: rowY, width: 48, height: 16)
            multiPathValLabel.frame = NSRect(x: 66, y: rowY, width: cardW - 66 - 86, height: 16)
            copyAllBtn.frame = NSRect(x: cardW - 82, y: rowY - 2, width: 70, height: 20)

            rowY -= 28
            multiKindKeyLabel.frame = NSRect(x: 12, y: rowY, width: 48, height: 16)
            multiKindValLabel.frame = NSRect(x: 66, y: rowY, width: cardW - 66 - 14, height: 16)
        } else {
            hashBtn.isHidden = false
            hashBtn.frame = NSRect(x: W - 202, y: 14, width: 96, height: 28)
            statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 220, height: 16)

            let current = entries[0]
            let showDims = current.isImage
            let showOwner = ownerGroupDisplayText != nil
            let showOrig = resolvedOriginalText != nil
            let extraRows = (showDims ? 1 : 0) + (showOrig ? 1 : 0) + (showOwner ? 1 : 0)
            let infoCardH: CGFloat = 102 + CGFloat(extraRows) * 28
            cardBottomY = H - 68 - (infoCardH + 14)
            singleModeContainer.frame = NSRect(x: 0, y: cardBottomY, width: W, height: max(0, H - cardBottomY))

            let headerY = infoCardH + 14
            singleIconView.frame = NSRect(x: 20, y: headerY, width: 48, height: 48)
            nameField.frame = NSRect(x: 78, y: headerY + 21, width: W - 98, height: 27)
            singleSubtitleLabel.frame = NSRect(x: 78, y: headerY + 2, width: W - 98, height: 16)

            infoCard.frame = NSRect(x: 16, y: 0, width: W - 32, height: infoCardH)
            let cardW = infoCard.bounds.width
            var rowY = infoCardH - 30

            singleSizeKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
            sizeValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 14, height: 16)
            rowY -= 27

            singleDimsKeyLabel.isHidden = !showDims
            dimsValLabel.isHidden = !showDims
            singleDimsKeyLabel.stringValue = showDims ? "尺寸" : ""
            if showDims {
                singleDimsKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
                dimsValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 14, height: 16)
                rowY -= 27
            }

            singleDatesKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
            datesValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 14, height: 16)
            rowY -= 28

            singleOwnerGroupKeyLabel.isHidden = !showOwner
            ownerGroupValLabel.isHidden = !showOwner
            singleOwnerGroupKeyLabel.stringValue = showOwner ? GotooL10n.text("fileInfo.ownerGroup", defaultValue: "Owner") : ""
            if showOwner {
                singleOwnerGroupKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
                ownerGroupValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 14, height: 16)
                rowY -= 28
            }

            singleOrigKeyLabel.isHidden = !showOrig
            origValLabel.isHidden = !showOrig
            singleOrigKeyLabel.stringValue = showOrig ? "原身" : ""
            if showOrig {
                singleOrigKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
                origValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 14, height: 16)
                rowY -= 28
            }

            singlePathKeyLabel.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
            pathValLabel.frame = NSRect(x: 64, y: rowY, width: cardW - 64 - 72, height: 16)
            copyPathBtn.frame = NSRect(x: cardW - 66, y: rowY - 2, width: 54, height: 20)
        }

        // Metadata container layout
        let metaContainerY: CGFloat = 51
        let metaContainerH = max(0, cardBottomY - metaContainerY)
        metadataContainer.frame = NSRect(x: 0, y: metaContainerY, width: W, height: metaContainerH)

        let metaCardBottom: CGFloat = 58 - metaContainerY
        let metaCardTop = (cardBottomY - 12) - metaContainerY
        metaCard.frame = NSRect(x: 16, y: metaCardBottom, width: W - 32, height: max(0, metaCardTop - metaCardBottom))

        var y = metaContainerH

        // Finder tags section
        y -= 44
        let tagTitleW: CGFloat = isMulti ? 58 : 44
        let tagStartX: CGFloat = isMulti ? 90 : 76
        tagTitleLabel.stringValue = isMulti ? "批量标签" : "标签"
        tagTitleLabel.frame = NSRect(x: 28, y: y + 4, width: tagTitleW, height: 16)

        var tx = tagStartX
        for pair in tagDotButtons {
            let tip = isMulti ? "批量标记为「\(pair.name)」" : "标记为「\(pair.name)」"
            pair.button.toolTip = tip
            pair.button.setAccessibilityLabel(tip)
            pair.button.frame = NSRect(x: tx, y: y + 2, width: 22, height: 22)
            tx += 24
        }
        clearTagBtn.frame = NSRect(x: W - 104, y: y, width: 76, height: 24)

        y -= 32
        tagTokenField.frame = NSRect(x: tagStartX, y: y + 2, width: W - tagStartX - 28, height: 24)
        div1.frame = NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5)

        // Finder comment section
        y -= 64
        cmtTitleLabel.frame = NSRect(x: 28, y: y + 34, width: W - 136, height: 16)
        commentField.frame = NSRect(x: 28, y: y + 2, width: W - 140, height: 26)
        saveCommentBtn.frame = NSRect(x: W - 104, y: y + 3, width: 76, height: 24)
        div2.frame = NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5)

        // Open With section
        y -= 64
        openWithTitleLabel.frame = NSRect(x: 28, y: y + 34, width: W - 136, height: 16)
        openWithPopUp.frame = NSRect(x: 28, y: y + 2, width: W - 140, height: 26)
        changeAllBtn.frame = NSRect(x: W - 104, y: y + 3, width: 76, height: 24)
        divOpenWith.frame = NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5)

        // POSIX permissions section
        y -= 124
        permTitleLabel.frame = NSRect(x: 28, y: y + 92, width: 56, height: 16)
        permCodeLabel.frame = NSRect(x: 88, y: y + 92, width: 122, height: 16)
        applyEnclosedBtn.frame = NSRect(x: 214, y: y + 88, width: 146, height: 24)
        applyPermBtn.frame = NSRect(x: W - 104, y: y + 88, width: 76, height: 24)

        for rIdx in 0..<permRoleLabels.count {
            let rowY = y + CGFloat(2 - rIdx) * 28 + 6
            permRoleLabels[rIdx].frame = NSRect(x: 32, y: rowY + 3, width: 64, height: 16)
            if permChecks.indices.contains(rIdx) {
                for bIdx in 0..<permChecks[rIdx].count {
                    permChecks[rIdx][bIdx].frame = NSRect(x: 104 + CGFloat(bIdx) * 86, y: rowY, width: 76, height: 22)
                }
            }
        }

        octalLabel.frame = NSRect(x: 364, y: y + 65, width: 80, height: 16)
        permOctalField.frame = NSRect(x: 364, y: y + 34, width: 80, height: 24)
        div3.frame = NSRect(x: 28, y: y - 4, width: W - 56, height: 0.5)

        lockedCheck.frame = NSRect(x: 28, y: y - 34, width: 224, height: 22)
        hideExtensionCheck.frame = NSRect(x: 260, y: y - 34, width: W - 288, height: 22)
    }

    private func updateUIForCurrentEntries() {
        statusHintLabel.stringValue = ""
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
            dimsValLabel.stringValue = "—"
            origValLabel.stringValue = ""
            ownerGroupValLabel.stringValue = ""
            pathValLabel.stringValue = ""
            datesValLabel.stringValue = ""
            multiPathValLabel.stringValue = ""
            multiKindValLabel.stringValue = ""

            commentField.stringValue = ""
            commentField.isEnabled = false
            saveCommentBtn.isEnabled = false
            openWithPopUp.setItems(["不适用"], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
            permOctalField.stringValue = ""
            permOctalField.isEnabled = false
            permOctalField.isEditable = false
            permCodeLabel.stringValue = "—"
            applyPermBtn.isEnabled = false
            applyEnclosedBtn.isEnabled = false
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
            sizeText = current.isRemote ? "—" : "正在计算目录大小…"
        } else if (current.fileSize ?? 0) < 1000 {
            sizeText = current.formattedSize
        } else {
            sizeText = "\(current.formattedSize) (\(current.fileSize ?? 0) 字节)"
        }
        sizeValLabel.stringValue = sizeText
        dimsValLabel.stringValue = "—"
        datesValLabel.stringValue = "创建 \(current.formattedCreatedDate)  ·  修改 \(current.formattedDate)"
        ownerGroupValLabel.stringValue = ownerGroupDisplayText ?? ""
        origValLabel.stringValue = resolvedOriginalText ?? ""
        pathValLabel.stringValue = current.url.path
        hashBtn.isEnabled = !current.isDirectory && isLocalEditable
    }

    private func updateImmediateMultiHeaderAndInfo() {
        multiTitleLabel.stringValue = "已选 \(entries.count) 个项目"
        let dirCount = entries.filter { $0.isDirectory && !$0.isPackage }.count
        let fileCount = entries.count - dirCount
        multiSubtitleLabel.stringValue = "\(dirCount) 个文件夹 · \(fileCount) 个文件"

        let hasDir = entries.contains { $0.isDirectory && !$0.isRemote }
        let immediateFileBytes = entries.compactMap { (!$0.isDirectory) ? $0.fileSize : nil }.reduce(0, +)
        let initialSizeText =
            hasDir
            ? "正在统计总大小…"
            : "\(FileSizeFormatter.formatSystem(immediateFileBytes)) (\(immediateFileBytes) 字节)"
        multiSizeValLabel.stringValue = initialSizeText

        let parents = Set(entries.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        multiPathValLabel.stringValue = parents.count == 1 ? (parents.first ?? "—") : "多个位置 (\(parents.count) 个目录)"

        let kindSet = Set(entries.map(\.localizedKind))
        multiKindValLabel.stringValue = kindSet.count == 1 ? (kindSet.first ?? "项目") : "\(kindSet.count) 种类型"
    }

    private func permissionCapabilities(
        localTargets: [FileEntry],
        remoteTargets: [FileEntry]
    ) -> (isLocalEditable: Bool, isRemoteEditable: Bool, canEdit: Bool, canApplyEnclosed: Bool) {
        let isLocalPermissionEditable = !localTargets.isEmpty && remoteTargets.isEmpty
        let isRemotePermissionEditable: Bool
        let supportsRemoteRecursive: Bool
        if entries.count == 1, let single = entries.first {
            let remoteScheme = single.url.scheme?.lowercased() ?? ""
            isRemotePermissionEditable =
                single.isRemote
                && !single.isArchiveMember
                && (remotePermissionContext != nil || remoteScheme == "sftp" || remoteScheme == "ftp" || remoteScheme == "ftps")
            supportsRemoteRecursive = remotePermissionContext?.supportsRecursiveChmod ?? (remoteScheme == "sftp")
        } else {
            isRemotePermissionEditable = !remoteTargets.isEmpty && remoteTargets.count == entries.count && remotePermissionContext != nil
            supportsRemoteRecursive = remotePermissionContext?.supportsRecursiveChmod == true
        }
        let canEditPermissions = isLocalPermissionEditable || isRemotePermissionEditable
        let canApplyEnclosed =
            (isLocalPermissionEditable && localTargets.contains(where: { $0.isEffectiveFolder }))
            || (isRemotePermissionEditable && supportsRemoteRecursive && remoteTargets.contains(where: { $0.isEffectiveFolder && !$0.isSymlink }))
        return (isLocalPermissionEditable, isRemotePermissionEditable, canEditPermissions, canApplyEnclosed)
    }

    private func updateImmediateMetadataControls() {
        let localTargets = localEditableEntries
        let remoteTargets = remoteEditableCandidateEntries
        let isLocalEditable = !localTargets.isEmpty

        // Tags (in-memory on FileEntry)
        refreshTagUI()

        // Comments (populated from background snapshot for local targets)
        commentField.stringValue = ""
        commentField.placeholderString = "输入文件备注（将保存至系统文件简介，可用于搜索）"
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
            openWithPopUp.setItems(["不适用"], selectedIndex: 0)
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
                self.startMultiDirectorySizeTask(localURLs: localURLs, count: totalCount, generation: generation)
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
            self.multiSizeValLabel.stringValue = "\(str) (\(total) 字节 · 共 \(count) 项)"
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
                    self.sizeValLabel.stringValue = "\(str) · 共 \(stats.itemCount) 个子项目"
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

        return MetadataSnapshot(
            generation: input.generation,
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
            openWith: openWith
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
                    return "\(name)（默认）"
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
                idx == 0 ? "\(name)（默认）" : name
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
                let metrics = Self.computeWindowMetrics(
                    for: entries,
                    isInspectorMode: isInspectorMode,
                    resolvedOriginalText: resolvedOriginalText
                )
                applyWindowMetrics(metrics)
                layoutPersistentViews()
                rebuildKeyViewLoop()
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
                    commentField.placeholderString = "输入文件备注（将保存至系统文件简介，可用于搜索）"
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
    }

    private func applyOpenWithSnapshot(_ openWith: OpenWithSnapshot) {
        cachedCommonContentTypeIdentifier = openWith.commonContentTypeIdentifier
        openWithAppURLs = []
        openWithAppDisplayNames = []
        selectedOpenWithAppURL = nil
        hasMixedOpenWithOption = false

        switch openWith.mode {
        case .notApplicable:
            openWithPopUp.setItems(["不适用"], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
        case .noApps:
            openWithPopUp.setItems(["无可用应用"], selectedIndex: 0)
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
            datesValLabel,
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
        statusHintLabel.textColor = theme.inkTertiary
        for divider in sectionDividers {
            divider.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        }
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        nameField.applyTheme()
        commentField.applyTheme()
        permOctalField.applyTheme()
        openWithPopUp.applyTheme()
        infoCard.needsDisplay = true
        multiInfoCard.needsDisplay = true
        metaCard.needsDisplay = true
        lockedCheck.needsDisplay = true
        hideExtensionCheck.needsDisplay = true
        saveCommentBtn.needsDisplay = true
        changeAllBtn.needsDisplay = true
        applyEnclosedBtn.needsDisplay = true
        applyPermBtn.needsDisplay = true
        clearTagBtn.needsDisplay = true
        copyPathBtn.needsDisplay = true
        copyAllBtn.needsDisplay = true
        hashBtn.needsDisplay = true
        closeBtn.needsDisplay = true
        for row in permChecks {
            for chip in row {
                chip.applyTheme()
            }
        }
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
        infoCard.contentContainer.subviews.forEach { $0.needsDisplay = true }
        multiInfoCard.contentContainer.subviews.forEach { $0.needsDisplay = true }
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

    public func setCommentForTesting(_ text: String) {
        commentField.stringValue = text
    }

    public func triggerSaveCommentForTesting() {
        saveComment()
    }

    public func triggerHideExtensionForTesting(_ hidden: Bool) {
        hideExtensionCheck.isChecked = hidden
        applyHiddenExtension(hidden)
    }

    public func triggerLockForTesting(_ locked: Bool) {
        lockedCheck.isChecked = locked
        applyLockState(locked)
    }

    public func triggerApplyTagForTesting(_ tagName: String) {
        guard let pair = tagDotButtons.first(where: { $0.name == tagName }) else { return }
        applyTag(pair.button)
    }

    public func triggerClearTagForTesting() {
        clearTag()
    }

    public func waitForPendingOperationsForTesting() async {
        while true {
            let currentMetadata = metadataTask
            let currentDirSize = dirSizeTask
            let currentWrites = Array(pendingWriteTasks.values)
            if currentMetadata == nil && currentDirSize == nil && currentWrites.isEmpty {
                break
            }
            if let currentMetadata {
                await currentMetadata.value
            }
            if let currentDirSize {
                await currentDirSize.value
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
                statusHintLabel.stringValue = GotooL10n.text(
                    "remotePerm.error.invalidOctalInput",
                    defaultValue: "Enter a valid 3-digit or 4-digit octal mode (e.g. 0755)."
                )
                statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
            statusHintLabel.stringValue = GotooL10n.text("fileInfo.status.applyingPermissions", defaultValue: "Updating remote permissions…")
            statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

            trackWriteTask { [weak self] in
                let result = await remoteCtx.onApplyPermissions(mode, false)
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
                        if targetCount > 1 {
                            self.statusHintLabel.stringValue = String(
                                format: GotooL10n.text("fileInfo.status.permissionsUpdatedBatch", defaultValue: "Updated permissions for %d items: %@"),
                                targetCount,
                                formattedMode
                            )
                        } else {
                            self.statusHintLabel.stringValue = String(
                                format: GotooL10n.text("fileInfo.status.permissionsUpdated", defaultValue: "Updated permissions: %@"),
                                formattedMode
                            )
                        }
                        self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                    }
                    self.onMetadataChanged?()
                case .failure(let err):
                    if isSameSelection {
                        self.statusHintLabel.stringValue = err.inlineSummary
                        self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.applyingLocalPermissions",
            defaultValue: "Applying permissions…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
                    if localURLs.count > 1 {
                        self.statusHintLabel.stringValue = String(
                            format: GotooL10n.text("fileInfo.status.permissionsUpdatedBatch", defaultValue: "Updated permissions for %d items: %@"),
                            localURLs.count,
                            formattedMode
                        )
                    } else {
                        self.statusHintLabel.stringValue = "已更新权限：\(formattedMode)"
                    }
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
                }
            }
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
        let folderURLs = localFolders.map(\.url)
        let confirmMessage: String
        if isRemoteRecursive {
            if remoteFolders.count == 1, let singleFolder = remoteFolders.first {
                confirmMessage = "确定要将权限 \(formattedMode) 应用到「\(singleFolder.name)」内的所有项目吗？符号链接将被自动跳过。"
            } else {
                confirmMessage = String(
                    format: GotooL10n.text(
                        "fileInfo.permissions.confirmRecursiveBatch",
                        defaultValue: "Apply permissions %@ to all enclosed items in %d folders? Symbolic links will be skipped."
                    ),
                    formattedMode,
                    remoteFolders.count
                )
            }
        } else if localFolders.count == 1, let singleFolder = localFolders.first {
            confirmMessage = "确定要将权限 \(formattedMode) 应用到「\(singleFolder.name)」内的所有项目吗？符号链接将被自动跳过。"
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
                title: "应用权限到包含的项目",
                message: confirmMessage,
                confirmTitle: "应用",
                cancelTitle: "取消",
                style: .warning
            )
            guard confirmed else { return }
            let wasApplyPermEnabled = self.applyPermBtn.isEnabled
            if self.selectionGeneration == generation {
                self.isWritingPermissions = true
                self.applyPermBtn.isEnabled = false
                self.applyEnclosedBtn.isEnabled = false
                self.statusHintLabel.stringValue = "正在递归应用权限…"
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
            }

            let result: OpResult
            if isRemoteRecursive, let remoteCtx {
                result = await remoteCtx.onApplyPermissions(mode, true)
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
                switch result {
                case .success:
                    self.statusHintLabel.stringValue = "已递归应用权限：\(formattedMode)"
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                case .failure(let err):
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
        statusHintLabel.stringValue = "已选择打开方式：\(appName)"
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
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
                title: "更改全部打开方式",
                message: "确定要将所有「\(kindName)」文稿的默认打开方式更改为「\(appName)」吗？",
                confirmTitle: "全部更改",
                cancelTitle: "取消",
                style: .informational
            )
            guard confirmed else { return }
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType)
                guard self.selectionGeneration == generation else { return }
                self.scheduleBackgroundLoads(debounced: false)
                self.statusHintLabel.stringValue = "已将全部「\(kindName)」更改为使用「\(appName)」打开"
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            } catch {
                guard self.selectionGeneration == generation else { return }
                self.statusHintLabel.stringValue = UserFacingErrorMapper.map(error).inlineSummary
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.updatingHiddenExtension",
            defaultValue: "Updating extension visibility…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
                    if hideExtURLs.count > 1 {
                        self.statusHintLabel.stringValue =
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
                        self.statusHintLabel.stringValue = hidden ? "已隐藏扩展名" : "已显示扩展名"
                    }
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.hideExtensionCheck.isChecked = !hidden
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
                }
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
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.savingComment",
            defaultValue: "Saving Finder comment…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
                    if localURLs.count > 1 {
                        self.statusHintLabel.stringValue = String(
                            format: GotooL10n.text("fileInfo.status.commentSavedBatch", defaultValue: "Saved Finder comment for %d items"),
                            localURLs.count
                        )
                    } else {
                        self.statusHintLabel.stringValue = "已保存访达备注"
                    }
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
        statusHintLabel.stringValue =
            locked
            ? GotooL10n.text("fileInfo.status.lockingItems", defaultValue: "Locking items…")
            : GotooL10n.text("fileInfo.status.unlockingItems", defaultValue: "Unlocking items…")
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
                    self.statusHintLabel.stringValue =
                        locked
                        ? (entryCountAtStart > 1 ? "已锁定全部 \(localURLs.count) 个项目" : "已锁定文件")
                        : (entryCountAtStart > 1 ? "已解锁全部 \(localURLs.count) 个项目" : "已解除锁定")
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                }
                self.onMetadataChanged?()
            case .failure(let err):
                if isSameSelection {
                    self.lockedCheck.isChecked = !locked
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
            case .on: pair.button.setAccessibilityValue("已选")
            case .mixed: pair.button.setAccessibilityValue("部分已选")
            case .off: pair.button.setAccessibilityValue("未选")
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
            statusHintLabel.stringValue = "部分标签写入失败（成功 \(report.affectedCount) 项）：\(report.failures.first ?? "")"
            statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
            return
        }
        switch report.action {
        case .added(let name):
            statusHintLabel.stringValue = entries.count > 1 ? "已为 \(report.affectedCount) 项添加标签「\(name)」" : "已添加标签「\(name)」"
        case .removed(let name):
            statusHintLabel.stringValue = entries.count > 1 ? "已从 \(report.affectedCount) 项移除标签「\(name)」" : "已移除标签「\(name)」"
        case .updated:
            statusHintLabel.stringValue = entries.count > 1 ? "已更新 \(report.affectedCount) 项标签" : "已更新标签"
        case .cleared:
            statusHintLabel.stringValue = entries.count > 1 ? "已清除 \(report.affectedCount) 项标签" : "已清除标签"
        }
        statusHintLabel.textColor = AppState.shared.resolvedTheme.success
    }

    @objc private func applyTag(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let generation = selectionGeneration
        let skipped = entries.count - localURLs.count
        isWritingTags = true
        setTagControlsEnabled(false)
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.updatingTags",
            defaultValue: "Updating tags…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.updatingTags",
            defaultValue: "Updating tags…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
        statusHintLabel.stringValue = GotooL10n.text(
            "fileInfo.status.clearingTags",
            defaultValue: "Clearing tags…"
        )
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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
        statusHintLabel.stringValue = "已复制文件路径"
        statusHintLabel.textColor = AppState.shared.resolvedTheme.success
    }

    @objc private func copyAllPaths() {
        guard !entries.isEmpty else { return }
        let joined = entries.map(\.url.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(joined, forType: .string)
        statusHintLabel.stringValue = "已复制 \(entries.count) 条路径"
        statusHintLabel.textColor = AppState.shared.resolvedTheme.success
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
                : "\(trimmed) 简介"
        }
        window?.makeFirstResponder(nil)
    }

    private func circleImage(color: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: size - 2, height: size - 2)).fill()
            return true
        }
    }
}

// MARK: - 2. 传输文件冲突解决窗口

public enum ConflictDecision: Sendable {
    case overwrite
    case resume
    case keepBoth
    case skip
    case merge
    case cancel
}

@MainActor
public final class ConflictResolutionWindowController: GotooAccessibleWindowController, GotooThemeable {

    private var decision: ConflictDecision = .skip
    private var didFinish = false
    private let applyAllCheck = GotooCheckBox(title: "应用于其余冲突项目", isChecked: false)
    private var headerLabel: NSTextField?
    private var conflictCards: [(card: BackgroundView, isNewer: Bool)] = []
    private var badgeLabels: [(label: NSTextField, isNewer: Bool)] = []
    private var primaryLabels: [NSTextField] = []
    private var secondaryLabels: [NSTextField] = []
    private var actionButtons: [GotooPillButton] = []

    public static func presentSheet(
        in hostWindow: NSWindow?,
        source: URL,
        existing: URL,
        remainingCount: Int
    ) async -> (decision: ConflictDecision, applyToAll: Bool) {
        let srcEntry = FileService.makeEntry(for: source)
        let dstEntry = FileService.makeEntry(for: existing)
        return await presentSheet(
            in: hostWindow,
            sourceEntry: srcEntry,
            existingEntry: dstEntry,
            remainingCount: remainingCount,
            allowMerge: srcEntry.isDirectory && dstEntry.isDirectory
        )
    }

    public static func presentSheet(
        in hostWindow: NSWindow?,
        sourceEntry: FileEntry,
        existingEntry: FileEntry,
        remainingCount: Int,
        allowMerge: Bool? = nil,
        allowResume: Bool = false
    ) async -> (decision: ConflictDecision, applyToAll: Bool) {
        let canMerge = allowMerge ?? (sourceEntry.isDirectory && existingEntry.isDirectory)
        let canResume = allowResume && !sourceEntry.isDirectory && !existingEntry.isDirectory
        let ctrl = ConflictResolutionWindowController(
            sourceEntry: sourceEntry,
            existingEntry: existingEntry,
            remainingCount: remainingCount,
            allowMerge: canMerge,
            allowResume: canResume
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
        allowResume: Bool = false
    ) {
        let srcEntry = FileService.makeEntry(for: source)
        let dstEntry = FileService.makeEntry(for: existing)
        self.init(
            sourceEntry: srcEntry,
            existingEntry: dstEntry,
            remainingCount: remainingCount,
            allowMerge: allowMerge ?? (srcEntry.isDirectory && dstEntry.isDirectory),
            allowResume: allowResume && !srcEntry.isDirectory && !dstEntry.isDirectory
        )
    }

    private init(sourceEntry: FileEntry, existingEntry: FileEntry, remainingCount: Int, allowMerge: Bool, allowResume: Bool) {
        let canResume = allowResume && !allowMerge && !sourceEntry.isDirectory && !existingEntry.isDirectory
        let width: CGFloat = (allowMerge || canResume) ? 560 : 500
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 270),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title = "存在同名项目"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI(
            sourceEntry: sourceEntry,
            existingEntry: existingEntry,
            remainingCount: remainingCount,
            allowMerge: allowMerge,
            allowResume: canResume
        )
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
        headerLabel?.textColor = theme.inkPrimary
        for item in conflictCards {
            item.card.backgroundColor = theme.surfaceRaised
            item.card.borderColor = item.isNewer ? theme.accent : theme.hairline
        }
        for item in badgeLabels {
            item.label.textColor = item.isNewer ? theme.accent : theme.inkSecondary
        }
        for label in primaryLabels {
            label.textColor = theme.inkPrimary
        }
        for label in secondaryLabels {
            label.textColor = theme.inkSecondary
        }
        applyAllCheck.needsDisplay = true
        for button in actionButtons {
            button.needsDisplay = true
        }
    }

    private func buildUI(sourceEntry: FileEntry, existingEntry: FileEntry, remainingCount: Int, allowMerge: Bool, allowResume: Bool) {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let header = NSTextField(labelWithString: "目标目录已存在「\(existingEntry.name)」，请选择处理方式：")
        header.font = DesignTokens.fontTitle(13.5)
        header.textColor = theme.inkPrimary
        header.lineBreakMode = .byTruncatingMiddle
        header.frame = NSRect(x: 20, y: 230, width: W - 40, height: 20)
        headerLabel = header
        content.addSubview(header)

        let srcNewer = (sourceEntry.modificationDate ?? .distantPast) > (existingEntry.modificationDate ?? .distantPast)
        let cardW = floor((W - 56) / 2)

        func makeCard(title: String, entry: FileEntry, highlightNewer: Bool, x: CGFloat) {
            let card = BackgroundView(frame: NSRect(x: x, y: 86, width: cardW, height: 128))
            card.cornerRadius = DesignTokens.radiusPanel
            card.borderWidth = highlightNewer ? 1.0 : 0.5
            card.backgroundColor = theme.surfaceRaised
            card.borderColor = highlightNewer ? theme.accent : theme.hairline
            conflictCards.append((card, highlightNewer))

            let badge = highlightNewer ? "\(title) · 较新" : title
            let tl = NSTextField(labelWithString: badge)
            tl.font = DesignTokens.fontMicro(10.5)
            tl.textColor = highlightNewer ? theme.accent : theme.inkSecondary
            tl.frame = NSRect(x: 12, y: 104, width: cardW - 24, height: 14)
            badgeLabels.append((tl, highlightNewer))
            card.addSubview(tl)

            let icon = NSImageView(frame: NSRect(x: 12, y: 52, width: 40, height: 40))
            icon.image = ThumbnailService.shared.immediateIcon(for: entry, size: 40)
            card.addSubview(icon)

            let nl = NSTextField(labelWithString: entry.name)
            nl.font = DesignTokens.fontMedium(12)
            nl.textColor = theme.inkPrimary
            nl.lineBreakMode = .byTruncatingMiddle
            nl.frame = NSRect(x: 60, y: 74, width: cardW - 72, height: 16)
            primaryLabels.append(nl)
            card.addSubview(nl)

            let ml = NSTextField(labelWithString: "大小：\(entry.formattedSize)\n修改：\(entry.formattedDate)")
            ml.font = DesignTokens.fontMonoDigits(10.5)
            ml.textColor = theme.inkSecondary
            ml.maximumNumberOfLines = 2
            ml.frame = NSRect(x: 12, y: 12, width: cardW - 24, height: 34)
            secondaryLabels.append(ml)
            card.addSubview(ml)

            content.addSubview(card)
        }

        makeCard(title: "源文件", entry: sourceEntry, highlightNewer: srcNewer, x: 20)
        makeCard(title: "已有目标", entry: existingEntry, highlightNewer: !srcNewer, x: 36 + cardW)

        applyAllCheck.title = remainingCount > 0 ? "对全部 \(remainingCount + 1) 个冲突应用相同操作" : "全部应用相同操作"
        applyAllCheck.isHidden = remainingCount <= 0
        applyAllCheck.frame = NSRect(x: 20, y: 54, width: W - 40, height: 20)
        content.addSubview(applyAllCheck)

        let cancelTitle = "取消"
        let skipTitle = "跳过"
        let keepBothTitle = "保留两者"
        let overwriteTitle = "覆盖已有"
        let buttons: [(String, Selector, CGFloat, CGFloat, GotooPillButton.Style, String)]
        if allowMerge || allowResume {
            let primaryAction: (String, Selector) =
                allowMerge
                ? ("合并", #selector(actMerge))
                : (GotooL10n.text("conflict.action.resume", defaultValue: "Resume"), #selector(actResume))
            buttons = [
                (cancelTitle, #selector(actCancel), 20, 74, .neutral, "\u{1b}"),
                (skipTitle, #selector(actSkip), 160, 76, .neutral, ""),
                (keepBothTitle, #selector(actKeepBoth), 244, 88, .neutral, ""),
                (primaryAction.0, primaryAction.1, 340, 88, .accent, "\r"),
                (overwriteTitle, #selector(actOverwrite), 436, 104, .destructive, ""),
            ]
        } else {
            buttons = [
                (cancelTitle, #selector(actCancel), 20, 88, .neutral, "\u{1b}"),
                (skipTitle, #selector(actSkip), 202, 88, .neutral, ""),
                (keepBothTitle, #selector(actKeepBoth), 292, 88, .accent, "\r"),
                (overwriteTitle, #selector(actOverwrite), 392, 88, .destructive, ""),
            ]
        }
        for (title, sel, x, width, style, keyEq) in buttons {
            let b = GotooPillButton(title: title, style: style)
            b.target = self
            b.action = sel
            if !keyEq.isEmpty { b.keyEquivalent = keyEq }
            b.frame = NSRect(x: x, y: 14, width: width, height: 28)
            actionButtons.append(b)
            content.addSubview(b)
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
    private var baseContentHeight: CGFloat = 420

    public var onFinished: ((Int, [String]) -> Void)?
    public var onBatchFinished: ((MediaConversionBatchResult) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let skippedNoteLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // Image section
    private let imageCard = GotooCardView(frame: .zero)
    private let imageSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let formatPopUp = GotooPopUpButton(frame: .zero)
    private let qualityTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let qualitySlider = NSSlider(value: 85, minValue: 10, maxValue: 100, target: nil, action: nil)
    private let qualityValueLabel = NSTextField.gotooOpticallyCenteredLabel("85%", alignment: .right)
    private let qualityHintLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .right)
    private let resizeSwitch = GotooToggleSwitch(isOn: false)
    private let maxDimLbl = NSTextField.gotooOpticallyCenteredLabel("")
    private let maxDimField = GotooCapsuleTextField(frame: .zero)
    private let stripMetadataSwitch = GotooToggleSwitch(isOn: true)
    private let stripMetadataDescLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // PDF section
    private let pdfCard = GotooCardView(frame: .zero)
    private let pdfSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let pdfModeSegmented = GotooSegmentedPill(frame: .zero)
    private let pdfPresetPopUp = GotooPopUpButton(frame: .zero)
    private let includeImagesInPDFSwitch = GotooToggleSwitch(isOn: true)
    private let includeImagesInPDFLbl = NSTextField.gotooOpticallyCenteredLabel("")

    // Video section
    private let videoCard = GotooCardView(frame: .zero)
    private let videoSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
    private let videoPresetPopUp = GotooPopUpButton(frame: .zero)
    private let gifHintLabel = NSTextField.gotooOpticallyCenteredLabel("")

    // Destination section
    private let destinationCard = GotooCardView(frame: .zero)
    private let destinationSectionTitle = NSTextField.gotooOpticallyCenteredLabel("")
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
    private var appliedFailureSectionHeight: CGFloat = 0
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
    private var appliedExtraFooterHeight: CGFloat = 0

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
        progressText.textColor = theme.inkTertiary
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
        progressText.font = DesignTokens.fontSmall(11.5)
        failureHeaderLabel.font = DesignTokens.fontMedium(12)
        for label in failureRowLabels {
            label.font = DesignTokens.fontSmall(11.5)
        }
        for btn in [copyErrorsBtn, closeFailureBtn] {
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

        let width = content.bounds.width
        let footerBottom: CGFloat = 14
        let footerTop: CGFloat = 8
        let baseFooterHeight: CGFloat = 50
        let barHeight = operationBar.preferredHeight()
        let footerHeight = footerBottom + barHeight + footerTop
        let extraFooter = max(0, footerHeight - baseFooterHeight)

        let failureCardH = layoutFailureCard(width: width - 32)
        let failureSectionTotal: CGFloat = failureCardH > 0 ? (failureCardH + 10) : 0

        let previousExtra = appliedExtraFooterHeight + appliedFailureSectionHeight
        let targetExtra = extraFooter + failureSectionTotal
        if abs(targetExtra - previousExtra) > 0.5 {
            let delta = targetExtra - previousExtra
            let fixedBottomViews: Set<ObjectIdentifier> = [
                ObjectIdentifier(footerDivider),
                ObjectIdentifier(progressText),
                ObjectIdentifier(operationBar),
                ObjectIdentifier(cancelBtn),
                ObjectIdentifier(convertBtn),
                ObjectIdentifier(failureCard),
            ]
            for subview in content.subviews where !fixedBottomViews.contains(ObjectIdentifier(subview)) {
                subview.frame.origin.y += delta
            }
            win.setContentSize(NSSize(width: width, height: baseContentHeight + targetExtra))
            appliedExtraFooterHeight = extraFooter
            appliedFailureSectionHeight = failureSectionTotal
        }

        if failureCardH > 0 {
            failureCard.frame = NSRect(x: 16, y: footerHeight + 10, width: width - 32, height: failureCardH)
        }

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: DesignTokens.strokeHairline)
        let convertWidth = max(86, ceil(convertBtn.intrinsicContentSize.width))
        let cancelWidth = max(80, ceil(cancelBtn.intrinsicContentSize.width))
        convertBtn.frame = NSRect(x: width - 16 - convertWidth, y: footerBottom, width: convertWidth, height: barHeight)
        cancelBtn.frame = NSRect(x: convertBtn.frame.minX - 8 - cancelWidth, y: footerBottom, width: cancelWidth, height: barHeight)
        operationBar.frame = NSRect(
            x: 16,
            y: footerBottom,
            width: max(120, convertBtn.frame.minX - 10 - 16),
            height: barHeight
        )
        let progressHeight = DesignTokens.scaledDimension(16)
        progressText.frame = NSRect(
            x: 18,
            y: footerBottom + floor((barHeight - progressHeight) / 2),
            width: max(80, cancelBtn.frame.minX - 10 - 18),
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

        let W: CGFloat = 488
        let cardGap: CGFloat = 10
        let footerH: CGFloat = 54
        let headerH: CGFloat = skippedCount > 0 ? 52 : 34
        let imageCardH: CGFloat = showsImageSection ? 174 : 0
        let pdfCardH: CGFloat = showsPDFSection ? (showsIncludeImagesRow ? 132 : 100) : 0
        let videoCardH: CGFloat = showsVideoSection ? 92 : 0
        let destCardH: CGFloat = 106

        var visibleCardHeights: [CGFloat] = []
        if imageCardH > 0 { visibleCardHeights.append(imageCardH) }
        if pdfCardH > 0 { visibleCardHeights.append(pdfCardH) }
        if videoCardH > 0 { visibleCardHeights.append(videoCardH) }
        visibleCardHeights.append(destCardH)

        let totalCardsH = visibleCardHeights.reduce(0, +) + CGFloat(max(0, visibleCardHeights.count - 1)) * cardGap
        let totalH = footerH + 14 + totalCardsH + 12 + headerH
        baseContentHeight = totalH
        win.setContentSize(NSSize(width: W, height: totalH))

        var cursorY = totalH - 14

        // Header summary
        cursorY -= 18
        summaryLabel.stringValue = buildSummaryText()
        summaryLabel.font = DesignTokens.fontMedium(12.5)
        summaryLabel.textColor = theme.inkPrimary
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.frame = NSRect(x: 20, y: cursorY, width: W - 40, height: 18)
        content.addSubview(summaryLabel)

        if skippedCount > 0 {
            cursorY -= 18
            skippedNoteLabel.stringValue = String(
                format: GotooL10n.text(
                    "convert.summary.skipped",
                    defaultValue: "%lld remote or unsupported item(s) will be skipped."
                ),
                Int64(skippedCount)
            )
            skippedNoteLabel.font = DesignTokens.fontSmall(11)
            skippedNoteLabel.textColor = theme.inkTertiary
            skippedNoteLabel.frame = NSRect(x: 20, y: cursorY, width: W - 40, height: 16)
            content.addSubview(skippedNoteLabel)
        }

        cursorY -= 12

        func addSectionHeader(_ label: NSTextField, title: String, topY: CGFloat) {
            label.stringValue = title
            label.font = DesignTokens.fontSection(11.5)
            label.textColor = theme.inkPrimary
            label.frame = NSRect(x: 28, y: topY - 22, width: W - 56, height: 16)
            sectionTitleLabels.append(label)
            content.addSubview(label)
        }

        func addRowLabel(_ label: NSTextField, title: String, y: CGFloat, width: CGFloat = 96) {
            label.stringValue = title
            label.font = DesignTokens.fontSmall(11.5)
            label.textColor = theme.inkSecondary
            label.alignment = .left
            label.frame = NSRect(x: 28, y: y, width: width, height: 22)
            formSecondaryLabels.append(label)
            content.addSubview(label)
        }

        // 1. Images Section
        if showsImageSection {
            let cardY = cursorY - imageCardH
            imageCard.showsShadow = false
            imageCard.frame = NSRect(x: 16, y: cardY, width: W - 32, height: imageCardH)
            allCards.append(imageCard)
            content.addSubview(imageCard)

            addSectionHeader(
                imageSectionTitle,
                title: GotooL10n.text("convert.section.images", defaultValue: "Images"),
                topY: cursorY
            )

            let fmtY = cursorY - 54
            let fmtLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(fmtLbl, title: GotooL10n.text("convert.images.format", defaultValue: "Format"), y: fmtY + 2)
            formatPopUp.setCases(ImageOutputFormat.allCases, selected: .jpeg, title: \.rawValue)
            formatPopUp.onSelect = { [weak self] _, _ in self?.formatChanged() }
            formatPopUp.frame = NSRect(x: 130, y: fmtY, width: W - 158, height: 26)
            GotooAccessibilityHelpers.associateLabel(fmtLbl, with: formatPopUp)
            content.addSubview(formatPopUp)

            let qualY = fmtY - 34
            qualityTitleLabel.stringValue = GotooL10n.text("convert.images.quality", defaultValue: "Quality")
            qualityTitleLabel.font = DesignTokens.fontSmall(11.5)
            qualityTitleLabel.textColor = theme.inkSecondary
            qualityTitleLabel.frame = NSRect(x: 28, y: qualY + 1, width: 96, height: 20)
            content.addSubview(qualityTitleLabel)

            qualitySlider.cell = ConvertSliderCell()
            qualitySlider.minValue = 10
            qualitySlider.maxValue = 100
            qualitySlider.doubleValue = 85
            qualitySlider.trackFillColor = theme.accent
            qualitySlider.target = self
            qualitySlider.action = #selector(sliderChanged)
            qualitySlider.frame = NSRect(x: 130, y: qualY + 1, width: W - 216, height: 20)
            GotooAccessibilityHelpers.associateLabel(qualityTitleLabel, with: qualitySlider)
            content.addSubview(qualitySlider)

            qualityValueLabel.font = DesignTokens.fontMonoDigits(11.5)
            qualityValueLabel.textColor = theme.inkPrimary
            qualityValueLabel.frame = NSRect(x: W - 82, y: qualY + 1, width: 54, height: 20)
            content.addSubview(qualityValueLabel)

            qualityHintLabel.stringValue = GotooL10n.text("convert.images.lossless", defaultValue: "Lossless")
            qualityHintLabel.font = DesignTokens.fontSmall(10.5)
            qualityHintLabel.textColor = theme.inkTertiary
            qualityHintLabel.frame = NSRect(x: W - 110, y: qualY + 1, width: 82, height: 20)
            content.addSubview(qualityHintLabel)

            let resizeY = qualY - 36
            let resizeLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(resizeLbl, title: GotooL10n.text("convert.images.resize", defaultValue: "Max Size"), y: resizeY + 2)
            resizeSwitch.frame = NSRect(x: 130, y: resizeY + 3, width: 34, height: 19)
            resizeSwitch.onToggle = { [weak self] on in
                self?.maxDimField.isEnabled = on
                let theme = AppState.shared.resolvedTheme
                self?.maxDimLbl.textColor = on ? theme.inkPrimary : theme.inkTertiary
                self?.rebuildKeyViewLoop()
            }
            GotooAccessibilityHelpers.associateLabel(resizeLbl, with: resizeSwitch)
            content.addSubview(resizeSwitch)

            maxDimLbl.stringValue = GotooL10n.text("convert.images.maxDimensionPx", defaultValue: "Longest edge (px)")
            maxDimLbl.font = DesignTokens.fontSmall(11.5)
            maxDimLbl.textColor = theme.inkTertiary
            maxDimLbl.frame = NSRect(x: 172, y: resizeY + 2, width: 120, height: 22)
            content.addSubview(maxDimLbl)

            maxDimField.stringValue = "1920"
            maxDimField.font = DesignTokens.fontMonoDigits(12)
            maxDimField.isEnabled = false
            maxDimField.frame = NSRect(x: W - 116, y: resizeY, width: 88, height: 25)
            maxDimField.onSubmit = { [weak self] _ in self?.startConvert() }
            GotooAccessibilityHelpers.associateLabel(maxDimLbl, with: maxDimField)
            content.addSubview(maxDimField)

            let stripY = resizeY - 34
            let stripLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(stripLbl, title: GotooL10n.text("convert.images.privacy", defaultValue: "Privacy"), y: stripY + 1)
            stripMetadataSwitch.frame = NSRect(x: 130, y: stripY + 2, width: 34, height: 19)
            stripMetadataSwitch.onToggle = { [weak self] on in
                let theme = AppState.shared.resolvedTheme
                self?.stripMetadataDescLabel.textColor = on ? theme.inkPrimary : theme.inkTertiary
            }
            GotooAccessibilityHelpers.associateLabel(stripLbl, with: stripMetadataSwitch)
            content.addSubview(stripMetadataSwitch)

            stripMetadataDescLabel.stringValue = GotooL10n.text(
                "convert.images.stripMetadata",
                defaultValue: "Remove EXIF, GPS & camera metadata"
            )
            stripMetadataDescLabel.font = DesignTokens.fontSmall(11.5)
            stripMetadataDescLabel.textColor = theme.inkPrimary
            stripMetadataDescLabel.frame = NSRect(x: 172, y: stripY + 1, width: W - 200, height: 22)
            content.addSubview(stripMetadataDescLabel)

            cursorY = cardY - cardGap
        }

        // 2. PDF Section
        if showsPDFSection {
            let cardY = cursorY - pdfCardH
            pdfCard.showsShadow = false
            pdfCard.frame = NSRect(x: 16, y: cardY, width: W - 32, height: pdfCardH)
            allCards.append(pdfCard)
            content.addSubview(pdfCard)

            addSectionHeader(
                pdfSectionTitle,
                title: GotooL10n.text("convert.section.pdf", defaultValue: "PDF Documents"),
                topY: cursorY
            )

            let modeY = cursorY - 54
            let modeLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(modeLbl, title: GotooL10n.text("convert.pdf.action", defaultValue: "Action"), y: modeY + 2)
            pdfModeSegmented.configure(titles: PDFConversionMode.allCases.map(\.localizedTitle))
            pdfModeSegmented.selectedIndex = pdfEntries.count > 1 ? 1 : 0
            pdfModeSegmented.onSelect = { [weak self] _ in self?.pdfModeChanged() }
            pdfModeSegmented.frame = NSRect(x: 130, y: modeY, width: W - 158, height: 26)
            GotooAccessibilityHelpers.associateLabel(modeLbl, with: pdfModeSegmented)
            content.addSubview(pdfModeSegmented)

            let presetY = modeY - 34
            let presetLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(presetLbl, title: GotooL10n.text("convert.pdf.compression", defaultValue: "Compression"), y: presetY + 2)
            pdfPresetPopUp.setCases(PDFShrinkPreset.allCases, selected: .medium, title: \.localizedTitle)
            pdfPresetPopUp.frame = NSRect(x: 130, y: presetY, width: W - 158, height: 26)
            GotooAccessibilityHelpers.associateLabel(presetLbl, with: pdfPresetPopUp)
            content.addSubview(pdfPresetPopUp)

            if showsIncludeImagesRow {
                let incY = presetY - 32
                let incLbl = NSTextField.gotooOpticallyCenteredLabel("")
                addRowLabel(incLbl, title: GotooL10n.text("convert.pdf.mergeImages", defaultValue: "Merge"), y: incY + 1)
                includeImagesInPDFSwitch.frame = NSRect(x: 130, y: incY + 2, width: 34, height: 19)
                includeImagesInPDFSwitch.onToggle = { [weak self] _ in self?.pdfModeChanged() }
                GotooAccessibilityHelpers.associateLabel(incLbl, with: includeImagesInPDFSwitch)
                content.addSubview(includeImagesInPDFSwitch)

                includeImagesInPDFLbl.stringValue = GotooL10n.text(
                    "convert.pdf.includeImages",
                    defaultValue: "Include selected images in combined PDF"
                )
                includeImagesInPDFLbl.font = DesignTokens.fontSmall(11.5)
                includeImagesInPDFLbl.frame = NSRect(x: 172, y: incY + 1, width: W - 200, height: 22)
                content.addSubview(includeImagesInPDFLbl)
            }

            cursorY = cardY - cardGap
        }

        // 3. Video Section
        if showsVideoSection {
            let cardY = cursorY - videoCardH
            videoCard.showsShadow = false
            videoCard.frame = NSRect(x: 16, y: cardY, width: W - 32, height: videoCardH)
            allCards.append(videoCard)
            content.addSubview(videoCard)

            addSectionHeader(
                videoSectionTitle,
                title: GotooL10n.text("convert.section.video", defaultValue: "Videos"),
                topY: cursorY
            )

            let presetY = cursorY - 54
            let videoLbl = NSTextField.gotooOpticallyCenteredLabel("")
            addRowLabel(videoLbl, title: GotooL10n.text("convert.video.preset", defaultValue: "Output"), y: presetY + 2)
            videoPresetPopUp.setCases(VideoConversionPreset.allCases, selected: .mp41080p, title: \.localizedTitle)
            videoPresetPopUp.onSelect = { [weak self] _, _ in self?.videoPresetChanged() }
            videoPresetPopUp.frame = NSRect(x: 130, y: presetY, width: W - 158, height: 26)
            GotooAccessibilityHelpers.associateLabel(videoLbl, with: videoPresetPopUp)
            content.addSubview(videoPresetPopUp)

            gifHintLabel.stringValue = GotooL10n.text(
                "convert.video.gifHint",
                defaultValue: "Animated GIF caps at 10 fps and 640 px max width (up to 60s)."
            )
            gifHintLabel.font = DesignTokens.fontSmall(10.5)
            gifHintLabel.textColor = theme.inkTertiary
            gifHintLabel.frame = NSRect(x: 28, y: cardY + 10, width: W - 56, height: 18)
            content.addSubview(gifHintLabel)

            cursorY = cardY - cardGap
        }

        // 4. Destination Section
        let destCardY = cursorY - destCardH
        destinationCard.showsShadow = false
        destinationCard.frame = NSRect(x: 16, y: destCardY, width: W - 32, height: destCardH)
        allCards.append(destinationCard)
        content.addSubview(destinationCard)

        addSectionHeader(
            destinationSectionTitle,
            title: GotooL10n.text("convert.section.destination", defaultValue: "Destination"),
            topY: cursorY
        )

        let destY = cursorY - 54
        let destLbl = NSTextField.gotooOpticallyCenteredLabel("")
        addRowLabel(destLbl, title: GotooL10n.text("convert.destination.saveTo", defaultValue: "Save To"), y: destY + 2)
        destinationPopUp.setCases(ConversionDestinationMode.allCases, selected: .nextToOriginals, title: \.localizedTitle)
        destinationPopUp.onSelect = { [weak self] _, _ in self?.destinationChanged() }
        destinationPopUp.frame = NSRect(x: 130, y: destY, width: W - 158, height: 26)
        GotooAccessibilityHelpers.associateLabel(destLbl, with: destinationPopUp)
        content.addSubview(destinationPopUp)

        noteLabel.font = DesignTokens.fontSmall(11)
        noteLabel.textColor = theme.inkTertiary
        noteLabel.frame = NSRect(x: 28, y: destCardY + 10, width: W - 56, height: 32)
        content.addSubview(noteLabel)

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
        footerDivider.frame = NSRect(x: 0, y: footerH - 2, width: W, height: DesignTokens.strokeHairline)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        progressText.font = DesignTokens.fontSmall(11.5)
        progressText.textColor = theme.inkTertiary
        progressText.frame = NSRect(x: 18, y: 16, width: W - 216, height: 22)
        content.addSubview(progressText)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.frame = NSRect(x: 16, y: 13, width: W - 128, height: 28)
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveConversion()
        }
        content.addSubview(operationBar)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 13, width: 80, height: 28)
        content.addSubview(cancelBtn)

        convertBtn.keyEquivalent = "\r"
        convertBtn.target = self
        convertBtn.action = #selector(startConvert)
        convertBtn.isEnabled = !convertibleEntries.isEmpty
        convertBtn.frame = NSRect(x: W - 102, y: 13, width: 86, height: 28)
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

    public func currentOptions() -> MediaConversionOptions {
        MediaConversionOptions(
            imageFormat: selectedImageFormat,
            imageQuality: qualitySlider.doubleValue / 100.0,
            imageMaxDimension: resizeSwitch.isOn ? max(16, Int(maxDimField.stringValue) ?? 1920) : nil,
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

    internal func startConvertForTesting() {
        startConvert()
    }

    @objc private func startConvert() {
        guard !convertibleEntries.isEmpty, !isConverting else { return }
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
                let doneMsg = String(
                    format: GotooL10n.text(
                        "convertImage.status.completed",
                        defaultValue: "Converted %d of %d items"
                    ),
                    outcome.processedCount,
                    total
                )
                self.operationBar.stop(hide: true, finalStatus: doneMsg, priority: .medium)
                self.window?.close()
            } else {
                let doneMsg = String(
                    format: GotooL10n.text(
                        "convertImage.status.completedWithFailures",
                        defaultValue: "Converted %d items (%d failed)"
                    ),
                    outcome.processedCount,
                    resolvedFailures.count
                )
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

@MainActor
private final class ConvertSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let theme = AppState.shared.resolvedTheme
        let barRect = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
        let trackRadius = barRect.height / 2
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: trackRadius, yRadius: trackRadius)
        let trackColor = isEnabled ? theme.sliderTrack : theme.sliderTrackDisabled
        trackColor.setFill()
        trackPath.fill()

        let denom = max(1e-6, maxValue - minValue)
        let fraction = max(0, min(1, CGFloat((doubleValue - minValue) / denom)))
        if fraction > 0.01 {
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: max(4, barRect.width * fraction), height: 4)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackRadius, yRadius: trackRadius)
            let fillColor = isEnabled ? theme.accent : theme.inkTertiary.withAlphaComponent(0.35)
            fillColor.setFill()
            fillPath.fill()
        }
    }

    override func drawKnob(_ knobRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let side = min(knobRect.width, knobRect.height) - 3
        let circle = NSRect(
            x: knobRect.midX - side / 2,
            y: knobRect.midY - side / 2,
            width: side,
            height: side
        )
        let path = NSBezierPath(ovalIn: circle)
        if !isEnabled {
            theme.sliderKnobFillDisabled.setFill()
            path.fill()
            theme.sliderKnobStroke.setStroke()
            path.lineWidth = 1.0
            path.stroke()
        } else {
            theme.sliderKnobFill.setFill()
            path.fill()
            theme.sliderKnobStroke.setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }
    }
}
