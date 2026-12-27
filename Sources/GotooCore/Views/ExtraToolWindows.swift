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
    public var displayedSizeText: String { sizeValLabel.stringValue }
    public var displayedStatusHintText: String { statusHintLabel.stringValue }

    public var onRenamed: ((FileEntry, String) -> Void)?
    public var onMetadataChanged: (() -> Void)?
    public var onCalculateHash: ((FileEntry) -> Void)?

    private let iconView = NSImageView()
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let multiTitleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(labelWithString: "")

    private let infoCard = GotooCardView(frame: .zero)
    private let metaCard = GotooCardView(frame: .zero)
    private let sizeValLabel = NSTextField(labelWithString: "—")
    private let dimsValLabel = NSTextField(labelWithString: "—")
    private let origValLabel = NSTextField(labelWithString: "")
    private let ownerGroupValLabel = NSTextField(labelWithString: "")
    private let pathValLabel = NSTextField(labelWithString: "")
    private let datesValLabel = NSTextField(labelWithString: "")

    private let commentField = GotooCapsuleTextField(frame: .zero)
    private let saveCommentBtn = GotooPillButton(title: "保存备注", style: .neutral)
    private let openWithPopUp = GotooPopUpButton(frame: .zero)
    private let changeAllBtn = GotooPillButton(title: "全部更改…", style: .neutral)
    private var openWithAppURLs: [URL] = []
    private var selectedOpenWithAppURL: URL?
    private var hasMixedOpenWithOption = false
    private let applyEnclosedBtn = GotooPillButton(title: "应用到包含项…", style: .neutral)
    private let applyPermBtn = GotooPillButton(title: "应用权限", style: .neutral)
    private let permOctalField = GotooCapsuleTextField(frame: .zero)
    private var currentSpecialBits: Int = 0
    private var isUpdatingOctalField = false
    private var isMixedPermissionsDisplay = false
    private let clearTagBtn = GotooPillButton(title: "清除标签", style: .neutral)
    private var tagDotButtons: [(button: GotooHoverButton, name: String, color: NSColor)] = []
    private let tagTokenField = FinderTagTokenField(frame: .zero)
    private var previousCommonTags: [String] = []
    private let lockedCheck = GotooCheckBox(title: "已锁定 (防止修改与删除)", isChecked: false)
    private let hideExtensionCheck = GotooCheckBox(title: "隐藏扩展名", isChecked: false)

    public var tagSelectionStatesForTesting: [String: FileService.FinderTagSelectionState] {
        var result: [String: FileService.FinderTagSelectionState] = [:]
        for pair in tagDotButtons {
            result[pair.name] = pair.button.tagSelectionState
        }
        return result
    }
    private var permChecks: [[GotooPillButton]] = []
    private let permCodeLabel = NSTextField(labelWithString: "")
    private let statusHintLabel = NSTextField(labelWithString: "")
    private var resolvedOriginalText: String?
    private var ownerGroupDisplayText: String?
    private var secondaryLabels: [NSTextField] = []
    private var tertiaryLabels: [NSTextField] = []
    private var sectionDividers: [HairlineView] = []
    private let footerDivider = HairlineView(frame: .zero)
    nonisolated(unsafe) private var dirSizeTask: Task<Void, Never>?

    private var localEditableEntries: [FileEntry] {
        entries.filter { !$0.isRemote && !$0.isArchiveMember && $0.url.isFileURL }
    }

    private var remoteEditableCandidateEntries: [FileEntry] {
        entries.filter { $0.isRemote && !$0.isArchiveMember }
    }

    deinit {
        dirSizeTask?.cancel()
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
            safeEntries =
                entries.isEmpty
                ? [FileService.makeEntry(for: FileManager.default.homeDirectoryForCurrentUser)]
                : entries
        }
        self.entries = safeEntries
        self.remotePermissionContext = remotePermissionContext
        self.isInspectorMode = isInspectorMode

        let metrics = Self.computeWindowMetrics(for: safeEntries, isInspectorMode: isInspectorMode)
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
        registerForThemeUpdates()
        rebuildContentForCurrentEntries()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private struct WindowMetrics {
        let originalText: String?
        let ownerGroupText: String?
        let height: CGFloat
        let title: String
    }

    private static func computeWindowMetrics(for entries: [FileEntry], isInspectorMode: Bool) -> WindowMetrics {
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
                origText = FileService.resolveOriginalURL(for: primary.url)?.path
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
        selectionGeneration &+= 1

        if isInspectorMode {
            self.entries = newEntries
        } else {
            self.entries =
                newEntries.isEmpty
                ? [FileService.makeEntry(for: FileManager.default.homeDirectoryForCurrentUser)]
                : newEntries
        }
        self.remotePermissionContext = newRemoteContext

        let metrics = Self.computeWindowMetrics(for: self.entries, isInspectorMode: isInspectorMode)
        self.resolvedOriginalText = metrics.originalText
        self.ownerGroupDisplayText = metrics.ownerGroupText

        if let win = window {
            let oldFrame = win.frame
            let targetSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 472, height: metrics.height)).size
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - targetSize.height)
            win.setFrame(NSRect(origin: newOrigin, size: targetSize), display: false)
            win.title = metrics.title
        }

        rebuildContentForCurrentEntries()
    }

    private func rebuildContentForCurrentEntries() {
        if let content = window?.contentView {
            for subview in content.subviews {
                subview.removeFromSuperview()
            }
        }
        for subview in infoCard.contentContainer.subviews {
            subview.removeFromSuperview()
        }
        secondaryLabels.removeAll()
        tertiaryLabels.removeAll()
        sectionDividers.removeAll()
        tagDotButtons.removeAll()
        permChecks.removeAll()
        statusHintLabel.stringValue = ""
        sizeValLabel.stringValue = "—"
        dimsValLabel.stringValue = "—"
        origValLabel.stringValue = ""
        ownerGroupValLabel.stringValue = ""
        pathValLabel.stringValue = ""
        datesValLabel.stringValue = ""

        if entries.isEmpty {
            buildEmptyInspectorUI()
            applyTheme()
        } else if entries.count > 1 {
            buildMultiUI()
            applyTheme()
            loadMultiDetailsAsync()
        } else {
            buildUI()
            applyTheme()
            loadDetailsAsync()
        }
        rebuildKeyViewLoop()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        if entries.isEmpty {
            iconView.contentTintColor = theme.inkTertiary
            emptyTitleLabel.textColor = theme.inkPrimary
            emptySubtitleLabel.textColor = theme.inkSecondary
        } else if isMultiSelectionMode {
            iconView.contentTintColor = theme.accent
            multiTitleLabel.textColor = theme.inkPrimary
            subtitleLabel.textColor = theme.inkSecondary
        } else {
            iconView.contentTintColor = nil
            subtitleLabel.textColor = theme.inkTertiary
        }
        for label in [sizeValLabel, dimsValLabel, origValLabel, ownerGroupValLabel, pathValLabel, datesValLabel] {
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
        metaCard.needsDisplay = true
        lockedCheck.needsDisplay = true
        hideExtensionCheck.needsDisplay = true
        saveCommentBtn.needsDisplay = true
        changeAllBtn.needsDisplay = true
        applyEnclosedBtn.needsDisplay = true
        applyPermBtn.needsDisplay = true
        clearTagBtn.needsDisplay = true
        for row in permChecks {
            for chip in row {
                chip.applyTheme()
            }
        }
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
        infoCard.contentContainer.subviews.forEach { $0.needsDisplay = true }
    }

    private func buildEmptyInspectorUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let H = content.bounds.height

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
        lockedCheck.isChecked = false
        lockedCheck.isEnabled = false
        hideExtensionCheck.isChecked = false
        hideExtensionCheck.isEnabled = false
        tagTokenField.setTags([])
        tagTokenField.isEnabled = false
        clearTagBtn.isEnabled = false

        iconView.imageScaling = .scaleProportionallyUpOrDown
        let emptyImg = NSImage(
            systemSymbolName: "info.circle",
            accessibilityDescription: GotooL10n.text("fileInfo.inspector.emptyTitle", defaultValue: "No Selection")
        )
        emptyImg?.isTemplate = true
        iconView.image = emptyImg
        iconView.contentTintColor = theme.inkTertiary
        iconView.frame = NSRect(x: (W - 42) / 2, y: H - 108, width: 42, height: 42)
        content.addSubview(iconView)

        emptyTitleLabel.stringValue = GotooL10n.text("fileInfo.inspector.emptyTitle", defaultValue: "No Selection")
        emptyTitleLabel.font = DesignTokens.fontTitle(14.5)
        emptyTitleLabel.alignment = .center
        emptyTitleLabel.textColor = theme.inkPrimary
        emptyTitleLabel.frame = NSRect(x: 24, y: H - 140, width: W - 48, height: 22)
        content.addSubview(emptyTitleLabel)

        emptySubtitleLabel.stringValue = GotooL10n.text(
            "fileInfo.inspector.emptySubtitle",
            defaultValue: "Select one or more items to inspect and edit metadata."
        )
        emptySubtitleLabel.font = DesignTokens.fontSmall(12)
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.textColor = theme.inkSecondary
        emptySubtitleLabel.lineBreakMode = .byWordWrapping
        emptySubtitleLabel.maximumNumberOfLines = 2
        emptySubtitleLabel.frame = NSRect(x: 32, y: H - 182, width: W - 64, height: 36)
        content.addSubview(emptySubtitleLabel)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        statusHintLabel.font = DesignTokens.fontSmall(11)
        statusHintLabel.textColor = theme.inkTertiary
        statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 126, height: 16)
        content.addSubview(statusHintLabel)

        let closeBtn = GotooPillButton(title: "关闭", style: .neutral)
        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        closeBtn.keyEquivalent = "\r"
        closeBtn.frame = NSRect(x: W - 96, y: 14, width: 80, height: 28)
        content.addSubview(closeBtn)
        win.initialFirstResponder = closeBtn
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView, !entries.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        var y = content.bounds.height - 68

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = nil
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 48)
        iconView.frame = NSRect(x: 20, y: y, width: 48, height: 48)
        content.addSubview(iconView)

        let isLocalEditable = !entry.isRemote && !entry.isArchiveMember && entry.url.isFileURL

        nameField.stringValue = entry.name
        nameField.font = DesignTokens.fontTitle(14.5)
        nameField.isEditable = isLocalEditable
        nameField.showsBorderOnlyWhenFocused = true
        nameField.setAccessibilityLabel("文件名称")
        nameField.onSubmit = { [weak self] _ in self?.commitRename() }
        nameField.frame = NSRect(x: 78, y: y + 21, width: W - 98, height: 27)
        content.addSubview(nameField)

        subtitleLabel.stringValue = "\(entry.localizedKind) · \(entry.formattedSize)"
        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        subtitleLabel.textColor = theme.inkTertiary
        subtitleLabel.frame = NSRect(x: 78, y: y + 2, width: W - 98, height: 16)
        content.addSubview(subtitleLabel)

        // 基本信息卡片（统一左对齐键列，非图片文件自动隐藏「尺寸」行；替身/符号链接显示「原身」行）
        let extraRows = (entry.isImage ? 1 : 0) + (resolvedOriginalText != nil ? 1 : 0) + (ownerGroupDisplayText != nil ? 1 : 0)
        let infoCardH: CGFloat = 102 + CGFloat(extraRows) * 28
        y -= (infoCardH + 14)
        infoCard.showsShadow = false
        infoCard.frame = NSRect(x: 16, y: y, width: W - 32, height: infoCardH)
        content.addSubview(infoCard)

        func addCardRow(_ key: String, _ valLabel: NSTextField, rowY: CGFloat, text: String, trailingInset: CGFloat = 14) {
            let kl = NSTextField(labelWithString: key)
            kl.font = DesignTokens.fontSmall(11.5)
            kl.textColor = theme.inkTertiary
            kl.alignment = .left
            kl.frame = NSRect(x: 12, y: rowY, width: 46, height: 16)
            tertiaryLabels.append(kl)
            infoCard.contentContainer.addSubview(kl)

            valLabel.stringValue = text
            valLabel.font = DesignTokens.fontMonoDigits(11.5)
            valLabel.textColor = theme.inkPrimary
            valLabel.lineBreakMode = .byTruncatingMiddle
            valLabel.isSelectable = true
            valLabel.frame = NSRect(x: 64, y: rowY, width: infoCard.bounds.width - 64 - trailingInset, height: 16)
            infoCard.contentContainer.addSubview(valLabel)
        }

        let sizeText: String
        if entry.isDirectory {
            sizeText = entry.isRemote ? "—" : "正在计算目录大小…"
        } else if (entry.fileSize ?? 0) < 1000 {
            sizeText = entry.formattedSize
        } else {
            sizeText = "\(entry.formattedSize) (\(entry.fileSize ?? 0) 字节)"
        }
        var rowY: CGFloat = infoCardH - 30
        addCardRow("大小", sizeValLabel, rowY: rowY, text: sizeText)
        rowY -= 27
        if entry.isImage {
            addCardRow("尺寸", dimsValLabel, rowY: rowY, text: "—")
            rowY -= 27
        }
        addCardRow("日期", datesValLabel, rowY: rowY, text: "创建 \(entry.formattedCreatedDate)  ·  修改 \(entry.formattedDate)")
        rowY -= 28
        if let ownerGroupText = ownerGroupDisplayText {
            addCardRow(
                GotooL10n.text("fileInfo.ownerGroup", defaultValue: "Owner"),
                ownerGroupValLabel,
                rowY: rowY,
                text: ownerGroupText
            )
            rowY -= 28
        }
        if let origText = resolvedOriginalText {
            addCardRow("原身", origValLabel, rowY: rowY, text: origText)
            rowY -= 28
        }
        addCardRow("位置", pathValLabel, rowY: rowY, text: entry.url.path, trailingInset: 72)

        let copyPathBtn = GotooPillButton(title: "复制", symbol: "doc.on.doc", style: .ghost)
        copyPathBtn.controlSize = .mini
        copyPathBtn.font = DesignTokens.fontMicro(10)
        copyPathBtn.horizontalPadding = 7
        copyPathBtn.verticalPadding = 2
        copyPathBtn.target = self
        copyPathBtn.action = #selector(copyPath)
        copyPathBtn.frame = NSRect(x: infoCard.bounds.width - 66, y: rowY - 2, width: 54, height: 20)
        infoCard.contentContainer.addSubview(copyPathBtn)

        buildMetadataSections(in: content, width: W, cardTopY: y, isMulti: false)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        // 底部操作条
        statusHintLabel.font = DesignTokens.fontSmall(11)
        statusHintLabel.textColor = theme.inkTertiary
        statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 220, height: 16)
        content.addSubview(statusHintLabel)

        let hashBtn = GotooPillButton(title: "计算哈希…", style: .neutral)
        hashBtn.target = self
        hashBtn.action = #selector(openHash)
        hashBtn.isEnabled = !entry.isDirectory && isLocalEditable
        hashBtn.frame = NSRect(x: W - 202, y: 14, width: 96, height: 28)
        content.addSubview(hashBtn)

        let closeBtn = GotooPillButton(title: "关闭", style: .neutral)
        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        closeBtn.keyEquivalent = "\r"
        closeBtn.frame = NSRect(x: W - 96, y: 14, width: 80, height: 28)
        content.addSubview(closeBtn)
        win.initialFirstResponder = closeBtn
    }

    private func buildMultiUI() {
        guard let win = window, let content = win.contentView, !entries.isEmpty else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        var y = content.bounds.height - 68

        iconView.imageScaling = .scaleProportionallyUpOrDown
        let stackImg =
            NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "多项简介")
            ?? NSWorkspace.shared.icon(for: .folder)
        stackImg.isTemplate = true
        iconView.image = stackImg
        iconView.contentTintColor = theme.accent
        iconView.frame = NSRect(x: 20, y: y, width: 48, height: 48)
        content.addSubview(iconView)

        multiTitleLabel.stringValue = "已选 \(entries.count) 个项目"
        multiTitleLabel.font = DesignTokens.fontTitle(15)
        multiTitleLabel.textColor = theme.inkPrimary
        multiTitleLabel.frame = NSRect(x: 78, y: y + 23, width: W - 98, height: 22)
        content.addSubview(multiTitleLabel)

        let dirCount = entries.filter { $0.isDirectory && !$0.isPackage }.count
        let fileCount = entries.count - dirCount
        subtitleLabel.stringValue = "\(dirCount) 个文件夹 · \(fileCount) 个文件"
        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        subtitleLabel.textColor = theme.inkSecondary
        subtitleLabel.frame = NSRect(x: 78, y: y + 3, width: W - 98, height: 16)
        content.addSubview(subtitleLabel)

        let infoCardH: CGFloat = 104
        y -= (infoCardH + 14)
        infoCard.showsShadow = false
        infoCard.frame = NSRect(x: 16, y: y, width: W - 32, height: infoCardH)
        content.addSubview(infoCard)

        func addMultiRow(_ key: String, _ valLabel: NSTextField, rowY: CGFloat, text: String, trailingInset: CGFloat = 14) {
            let kl = NSTextField(labelWithString: key)
            kl.font = DesignTokens.fontSmall(11.5)
            kl.textColor = theme.inkTertiary
            kl.frame = NSRect(x: 12, y: rowY, width: 48, height: 16)
            tertiaryLabels.append(kl)
            infoCard.contentContainer.addSubview(kl)

            valLabel.stringValue = text
            valLabel.font = DesignTokens.fontMonoDigits(11.5)
            valLabel.textColor = theme.inkPrimary
            valLabel.lineBreakMode = .byTruncatingMiddle
            valLabel.isSelectable = true
            valLabel.frame = NSRect(x: 66, y: rowY, width: infoCard.bounds.width - 66 - trailingInset, height: 16)
            infoCard.contentContainer.addSubview(valLabel)
        }

        let hasDir = entries.contains { $0.isDirectory && !$0.isRemote }
        let immediateFileBytes = entries.compactMap { (!$0.isDirectory) ? $0.fileSize : nil }.reduce(0, +)
        let initialSizeText =
            hasDir
            ? "正在统计总大小…"
            : "\(FileSizeFormatter.formatSystem(immediateFileBytes)) (\(immediateFileBytes) 字节)"
        var rowY = infoCardH - 30
        addMultiRow("总大小", sizeValLabel, rowY: rowY, text: initialSizeText)

        rowY -= 28
        let parents = Set(entries.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let parentDisplay = parents.count == 1 ? (parents.first ?? "—") : "多个位置 (\(parents.count) 个目录)"
        addMultiRow("位置", pathValLabel, rowY: rowY, text: parentDisplay, trailingInset: 86)

        let copyAllBtn = GotooPillButton(title: "复制路径", symbol: "doc.on.doc", style: .ghost)
        copyAllBtn.controlSize = .mini
        copyAllBtn.font = DesignTokens.fontMicro(10)
        copyAllBtn.horizontalPadding = 7
        copyAllBtn.verticalPadding = 2
        copyAllBtn.target = self
        copyAllBtn.action = #selector(copyAllPaths)
        copyAllBtn.frame = NSRect(x: infoCard.bounds.width - 82, y: rowY - 2, width: 70, height: 20)
        infoCard.contentContainer.addSubview(copyAllBtn)

        rowY -= 28
        let kindSet = Set(entries.map(\.localizedKind))
        let kindSummary = kindSet.count == 1 ? (kindSet.first ?? "项目") : "\(kindSet.count) 种类型"
        addMultiRow("种类", dimsValLabel, rowY: rowY, text: kindSummary)

        buildMetadataSections(in: content, width: W, cardTopY: y, isMulti: true)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        statusHintLabel.font = DesignTokens.fontSmall(11)
        statusHintLabel.textColor = theme.inkTertiary
        statusHintLabel.frame = NSRect(x: 18, y: 18, width: W - 126, height: 16)
        content.addSubview(statusHintLabel)

        let closeBtn = GotooPillButton(title: "关闭", style: .neutral)
        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        closeBtn.keyEquivalent = "\r"
        closeBtn.frame = NSRect(x: W - 96, y: 14, width: 80, height: 28)
        content.addSubview(closeBtn)
        win.initialFirstResponder = closeBtn
    }

    private func buildMetadataSections(in content: NSView, width W: CGFloat, cardTopY: CGFloat, isMulti: Bool) {
        let theme = AppState.shared.resolvedTheme
        let localTargets = localEditableEntries
        let remoteTargets = remoteEditableCandidateEntries
        let isLocalEditable = !localTargets.isEmpty

        // 下半部元数据卡片（标签 + 访达备注 + 打开方式 + POSIX 权限 + 锁定/隐藏扩展名）
        let metaCardBottom: CGFloat = 58
        let metaCardTop = cardTopY - 12
        metaCard.showsShadow = false
        metaCard.frame = NSRect(x: 16, y: metaCardBottom, width: W - 32, height: metaCardTop - metaCardBottom)
        content.addSubview(metaCard)

        var y = cardTopY

        // Finder 标签区
        y -= 44
        let tagTitle = NSTextField(labelWithString: isMulti ? "批量标签" : "标签")
        tagTitle.font = DesignTokens.fontSmall(12)
        tagTitle.textColor = theme.inkSecondary
        let tagTitleW: CGFloat = isMulti ? 58 : 44
        let tagStartX: CGFloat = isMulti ? 90 : 76
        tagTitle.frame = NSRect(x: 28, y: y + 4, width: tagTitleW, height: 16)
        secondaryLabels.append(tagTitle)
        content.addSubview(tagTitle)

        tagDotButtons.removeAll()
        var tx = tagStartX
        for pair in FileService.standardTagPalette {
            let dot = GotooHoverButton(title: "", target: self, action: #selector(applyTag(_:)))
            dot.isBordered = false
            let tip = isMulti ? "批量标记为「\(pair.name)」" : "标记为「\(pair.name)」"
            dot.toolTip = tip
            dot.setAccessibilityLabel(tip)
            dot.identifier = NSUserInterfaceItemIdentifier(pair.name)
            dot.image = circleImage(color: pair.color, size: 15)
            dot.tagRingColor = pair.color
            dot.isEnabled = isLocalEditable
            dot.frame = NSRect(x: tx, y: y + 2, width: 22, height: 22)
            content.addSubview(dot)
            tagDotButtons.append((dot, pair.name, pair.color))
            tx += 24
        }
        clearTagBtn.controlSize = .small
        clearTagBtn.target = self
        clearTagBtn.action = #selector(clearTag)
        clearTagBtn.frame = NSRect(x: W - 104, y: y, width: 76, height: 24)
        content.addSubview(clearTagBtn)

        y -= 32
        tagTokenField.frame = NSRect(x: tagStartX, y: y + 2, width: W - tagStartX - 28, height: 24)
        tagTokenField.onCommitTags = { [weak self] newTags in
            self?.commitTokenFieldTags(newTags)
        }
        content.addSubview(tagTokenField)
        refreshTagUI()

        let div1 = HairlineView(frame: NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5))
        div1.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        sectionDividers.append(div1)
        content.addSubview(div1)

        // Finder 备注区
        y -= 64
        let cmtTitle = NSTextField(labelWithString: "访达备注")
        cmtTitle.font = DesignTokens.fontSmall(11.5)
        cmtTitle.textColor = theme.inkSecondary
        cmtTitle.frame = NSRect(x: 28, y: y + 34, width: W - 136, height: 16)
        secondaryLabels.append(cmtTitle)
        content.addSubview(cmtTitle)

        if isLocalEditable {
            let comments = localTargets.map { FileService.readFinderComment(for: $0.url) }
            let distinctComments = Set(comments)
            if distinctComments.count == 1 {
                commentField.stringValue = distinctComments.first ?? ""
                commentField.placeholderString = "输入文件备注（将保存至系统文件简介，可用于搜索）"
            } else {
                commentField.stringValue = ""
                commentField.placeholderString = GotooL10n.text(
                    "fileInfo.comment.mixedPlaceholder",
                    defaultValue: "Multiple Values — enter comment to apply to all"
                )
            }
        } else {
            commentField.stringValue = ""
            commentField.placeholderString = "输入文件备注（将保存至系统文件简介，可用于搜索）"
        }
        commentField.font = DesignTokens.fontSmall(12)
        commentField.isEnabled = isLocalEditable
        commentField.onSubmit = { [weak self] _ in
            self?.saveComment()
            self?.window?.makeFirstResponder(nil)
        }
        commentField.frame = NSRect(x: 28, y: y + 2, width: W - 140, height: 26)
        GotooAccessibilityHelpers.associateLabel(cmtTitle, with: commentField)
        content.addSubview(commentField)

        saveCommentBtn.controlSize = .small
        saveCommentBtn.target = self
        saveCommentBtn.action = #selector(saveComment)
        saveCommentBtn.isEnabled = isLocalEditable
        saveCommentBtn.frame = NSRect(x: W - 104, y: y + 3, width: 76, height: 24)
        content.addSubview(saveCommentBtn)

        let div2 = HairlineView(frame: NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5))
        div2.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        sectionDividers.append(div2)
        content.addSubview(div2)

        // 打开方式区
        y -= 64
        let openWithTitle = NSTextField(labelWithString: "打开方式")
        openWithTitle.font = DesignTokens.fontSmall(11.5)
        openWithTitle.textColor = theme.inkSecondary
        openWithTitle.frame = NSRect(x: 28, y: y + 34, width: W - 136, height: 16)
        secondaryLabels.append(openWithTitle)
        content.addSubview(openWithTitle)

        openWithPopUp.frame = NSRect(x: 28, y: y + 2, width: W - 140, height: 26)
        openWithPopUp.onSelect = { [weak self] idx, _ in
            self?.handleOpenWithSelection(index: idx)
        }
        GotooAccessibilityHelpers.associateLabel(openWithTitle, with: openWithPopUp)
        content.addSubview(openWithPopUp)

        changeAllBtn.controlSize = .small
        changeAllBtn.target = self
        changeAllBtn.action = #selector(changeAllOpenWith)
        changeAllBtn.frame = NSRect(x: W - 104, y: y + 3, width: 76, height: 24)
        content.addSubview(changeAllBtn)
        populateOpenWithControls(isLocalEditable: isLocalEditable)

        let divOpenWith = HairlineView(frame: NSRect(x: 28, y: y - 9, width: W - 56, height: 0.5))
        divOpenWith.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        sectionDividers.append(divOpenWith)
        content.addSubview(divOpenWith)

        // 读写权限矩阵区
        y -= 124
        let permTitle = NSTextField(labelWithString: "读写权限")
        permTitle.font = DesignTokens.fontSmall(11.5)
        permTitle.textColor = theme.inkSecondary
        permTitle.frame = NSRect(x: 28, y: y + 92, width: 56, height: 16)
        secondaryLabels.append(permTitle)
        content.addSubview(permTitle)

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

        let rawModes: [Int]
        if isLocalPermissionEditable {
            rawModes = localTargets.compactMap { FileService.readPOSIXPermissions(for: $0.url) }
        } else if isRemotePermissionEditable {
            rawModes = remoteTargets.compactMap(\.posixPermissions)
        } else {
            rawModes = []
        }
        let distinctModes = Set(rawModes.map { $0 & 0o7777 })
        let chipInitialMode: Int
        if distinctModes.count == 1, let uniformMode = distinctModes.first {
            isMixedPermissionsDisplay = false
            currentSpecialBits = uniformMode & 0o7000
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(uniformMode)
            permOctalField.stringValue = String(format: "%04o", uniformMode & 0o7777)
            permOctalField.placeholderString = "0755"
            chipInitialMode = uniformMode
        } else if distinctModes.count > 1 {
            isMixedPermissionsDisplay = true
            currentSpecialBits = 0
            permCodeLabel.stringValue = GotooL10n.text("fileInfo.permissions.mixed", defaultValue: "Mixed Permissions")
            permOctalField.stringValue = ""
            permOctalField.placeholderString = GotooL10n.text("fileInfo.permissions.mixedOctalPlaceholder", defaultValue: "Mixed")
            chipInitialMode = distinctModes.reduce(0o777) { $0 & ($1 & 0o777) }
        } else {
            isMixedPermissionsDisplay = false
            let fallbackMode = 0o644
            currentSpecialBits = fallbackMode & 0o7000
            permCodeLabel.stringValue = FileService.formatPOSIXPermissions(fallbackMode)
            permOctalField.stringValue = String(format: "%04o", fallbackMode & 0o7777)
            permOctalField.placeholderString = "0755"
            chipInitialMode = fallbackMode
        }

        permCodeLabel.font = DesignTokens.fontMonoDigits(11.5)
        permCodeLabel.textColor = theme.inkSecondary
        permCodeLabel.frame = NSRect(x: 88, y: y + 92, width: 122, height: 16)
        content.addSubview(permCodeLabel)

        applyEnclosedBtn.controlSize = .small
        applyEnclosedBtn.target = self
        applyEnclosedBtn.action = #selector(applyPermissionsToEnclosedItems)
        applyEnclosedBtn.isEnabled = canApplyEnclosed
        applyEnclosedBtn.frame = NSRect(x: 214, y: y + 88, width: 146, height: 24)
        content.addSubview(applyEnclosedBtn)

        applyPermBtn.controlSize = .small
        applyPermBtn.target = self
        applyPermBtn.action = #selector(applyPermissions)
        applyPermBtn.isEnabled = canEditPermissions
        applyPermBtn.frame = NSRect(x: W - 104, y: y + 88, width: 76, height: 24)
        content.addSubview(applyPermBtn)

        let roles = [("所有者", 6), ("群组", 3), ("其他人", 0)]
        let bits = [("读 (r)", 4), ("写 (w)", 2), ("执行 (x)", 1)]
        permChecks = []
        for (rIdx, role) in roles.enumerated() {
            let rowY = y + CGFloat(2 - rIdx) * 28 + 6
            let rl = NSTextField(labelWithString: role.0)
            rl.font = DesignTokens.fontSmall(11.5)
            rl.textColor = theme.inkSecondary
            rl.frame = NSRect(x: 32, y: rowY + 3, width: 64, height: 16)
            secondaryLabels.append(rl)
            content.addSubview(rl)

            var rowChecks: [GotooPillButton] = []
            for (bIdx, bit) in bits.enumerated() {
                let chip = GotooPillButton(title: bit.0, style: .neutral, isToggleable: true)
                chip.controlSize = .small
                chip.font = DesignTokens.fontSmall(11)
                let triad = (chipInitialMode >> role.1) & 0b111
                chip.isToggledOn = (triad & bit.1) != 0
                chip.isEnabled = canEditPermissions
                chip.target = self
                chip.action = #selector(permCheckToggled(_:))
                chip.frame = NSRect(x: 104 + CGFloat(bIdx) * 86, y: rowY, width: 76, height: 22)
                content.addSubview(chip)
                rowChecks.append(chip)
            }
            permChecks.append(rowChecks)
        }

        let octalLabel = NSTextField(labelWithString: GotooL10n.text("fileInfo.octalMode", defaultValue: "Octal"))
        octalLabel.font = DesignTokens.fontSmall(11)
        octalLabel.textColor = theme.inkSecondary
        octalLabel.frame = NSRect(x: 364, y: y + 65, width: 80, height: 16)
        secondaryLabels.append(octalLabel)
        content.addSubview(octalLabel)

        permOctalField.font = DesignTokens.fontMonoDigits(12)
        permOctalField.isEnabled = canEditPermissions
        permOctalField.isEditable = canEditPermissions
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
        permOctalField.frame = NSRect(x: 364, y: y + 34, width: 80, height: 24)
        GotooAccessibilityHelpers.associateLabel(octalLabel, with: permOctalField)
        content.addSubview(permOctalField)

        let div3 = HairlineView(frame: NSRect(x: 28, y: y - 4, width: W - 56, height: 0.5))
        div3.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        sectionDividers.append(div3)
        content.addSubview(div3)

        let allLocked = isLocalEditable && localTargets.allSatisfy { FileService.isLocked(at: $0.url) }
        lockedCheck.isChecked = allLocked
        lockedCheck.isEnabled = isLocalEditable
        lockedCheck.onToggle = { [weak self] checked in
            self?.applyLockState(checked)
        }
        lockedCheck.frame = NSRect(x: 28, y: y - 34, width: 224, height: 22)
        content.addSubview(lockedCheck)

        let hideExtTargets = localTargets.filter { (!$0.isDirectory || $0.isPackage) && !$0.fileExtension.isEmpty }
        let canHideExtension = !hideExtTargets.isEmpty
        let allHiddenExt =
            canHideExtension
            && hideExtTargets.allSatisfy {
                ((try? $0.url.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension) ?? $0.hasHiddenExtension)
            }
        hideExtensionCheck.isChecked = allHiddenExt
        hideExtensionCheck.isEnabled = canHideExtension
        hideExtensionCheck.onToggle = { [weak self] checked in
            self?.applyHiddenExtension(checked)
        }
        hideExtensionCheck.frame = NSRect(x: 260, y: y - 34, width: W - 288, height: 22)
        content.addSubview(hideExtensionCheck)
    }

    private func loadMultiDetailsAsync() {
        let localURLs = localEditableEntries.map(\.url)
        let count = entries.count
        let generation = selectionGeneration
        dirSizeTask?.cancel()
        dirSizeTask = Task { @MainActor [weak self] in
            let total = await Task.detached(priority: .utility) {
                FileService.totalByteSize(of: localURLs)
            }.value
            guard let self, !Task.isCancelled, self.selectionGeneration == generation else { return }
            let str = FileSizeFormatter.formatSystem(total)
            self.sizeValLabel.stringValue = "\(str) (\(total) 字节 · 共 \(count) 项)"
        }
    }

    private func loadDetailsAsync() {
        guard let currentEntry = entries.first else { return }
        let targetURL = currentEntry.url
        let generation = selectionGeneration
        if currentEntry.isImage && !currentEntry.isRemote, let meta = ImageToolsService.metadata(for: targetURL) {
            dimsValLabel.stringValue = meta.formattedSummary
        }
        ThumbnailService.shared.thumbnail(for: currentEntry, size: 96) { [weak self] img in
            guard let self, self.selectionGeneration == generation else { return }
            self.iconView.image = img
        }
        if currentEntry.isDirectory && !currentEntry.isRemote {
            dirSizeTask?.cancel()
            dirSizeTask = Task { @MainActor [weak self] in
                let stats = await DirectorySizeCache.shared.size(for: targetURL)
                guard let self, !Task.isCancelled, self.selectionGeneration == generation, let activeEntry = self.entries.first else { return }
                if let stats {
                    let str = FileSizeFormatter.formatSystem(stats.bytes)
                    self.sizeValLabel.stringValue = "\(str) · 共 \(stats.itemCount) 个子项目"
                    self.subtitleLabel.stringValue = "\(activeEntry.localizedKind) · \(str)"
                } else {
                    self.sizeValLabel.stringValue = "—"
                }
            }
        }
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
            let formattedMode = FileService.formatPOSIXPermissions(mode)
            let wasApplyEnclosedEnabled = applyEnclosedBtn.isEnabled
            let targetCount = remoteTargets.count
            applyPermBtn.isEnabled = false
            applyEnclosedBtn.isEnabled = false
            statusHintLabel.stringValue = GotooL10n.text("fileInfo.status.applyingPermissions", defaultValue: "Updating remote permissions…")
            statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

            Task { @MainActor [weak self] in
                let result = await remoteCtx.onApplyPermissions(mode, false)
                guard let self else { return }
                self.applyPermBtn.isEnabled = true
                self.applyEnclosedBtn.isEnabled = wasApplyEnclosedEnabled
                switch result {
                case .success:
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
                    self.onMetadataChanged?()
                case .failure(let err):
                    self.statusHintLabel.stringValue = err.inlineSummary
                    self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
                }
            }
            return
        }

        let localURLs = localTargets.map(\.url)
        guard !localURLs.isEmpty else { return }
        let result: OpResult =
            localURLs.count == 1
            ? FileService.setPOSIXPermissions(mode, for: localURLs[0])
            : FileService.setPOSIXPermissions(mode, for: localURLs)
        switch result {
        case .success:
            isMixedPermissionsDisplay = false
            let formattedMode = FileService.formatPOSIXPermissions(mode)
            permCodeLabel.stringValue = formattedMode
            isUpdatingOctalField = true
            permOctalField.stringValue = String(format: "%04o", mode & 0o7777)
            isUpdatingOctalField = false
            if localURLs.count > 1 {
                statusHintLabel.stringValue = String(
                    format: GotooL10n.text("fileInfo.status.permissionsUpdatedBatch", defaultValue: "Updated permissions for %d items: %@"),
                    localURLs.count,
                    formattedMode
                )
            } else {
                statusHintLabel.stringValue = "已更新权限：\(formattedMode)"
            }
            statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            onMetadataChanged?()
        case .failure(let err):
            statusHintLabel.stringValue = err.inlineSummary
            statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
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
            self.applyPermBtn.isEnabled = false
            self.applyEnclosedBtn.isEnabled = false
            self.statusHintLabel.stringValue = "正在递归应用权限…"
            self.statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary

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

            self.applyPermBtn.isEnabled = wasApplyPermEnabled
            self.applyEnclosedBtn.isEnabled = true
            switch result {
            case .success:
                self.statusHintLabel.stringValue = "已递归应用权限：\(formattedMode)"
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
                self.onMetadataChanged?()
            case .failure(let err):
                self.statusHintLabel.stringValue = err.inlineSummary
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
                self.onMetadataChanged?()
            }
        }
    }

    private func contentType(for item: FileEntry) -> UTType? {
        if let contentType = try? item.url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return contentType
        }
        if !item.fileExtension.isEmpty {
            return UTType(filenameExtension: item.fileExtension)
        }
        return nil
    }

    private func commonContentTypeForSelection() -> UTType? {
        guard !entries.isEmpty else { return nil }
        guard !entries.contains(where: { $0.isEffectiveFolder }) else { return nil }
        let eligibleFiles = localEditableEntries.filter { !$0.isEffectiveFolder }
        guard !eligibleFiles.isEmpty else { return nil }
        let types = eligibleFiles.compactMap { contentType(for: $0) }
        guard types.count == eligibleFiles.count else { return nil }
        let distinctTypes = Set(types)
        return distinctTypes.count == 1 ? distinctTypes.first : nil
    }

    private func displayAppName(for appURL: URL) -> String {
        let raw = FileManager.default.displayName(atPath: appURL.path)
        if raw.lowercased().hasSuffix(".app") {
            return String(raw.dropLast(4))
        }
        return raw
    }

    private func populateOpenWithControls(isLocalEditable: Bool) {
        openWithAppURLs = []
        selectedOpenWithAppURL = nil
        hasMixedOpenWithOption = false

        let eligibleFiles = localEditableEntries.filter { !$0.isEffectiveFolder }
        let includesFolder = entries.contains { $0.isEffectiveFolder }

        guard isLocalEditable && !eligibleFiles.isEmpty else {
            openWithPopUp.setItems(["不适用"], selectedIndex: 0)
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
            return
        }

        if entries.count == 1, let single = eligibleFiles.first {
            let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: single.url)?.standardizedFileURL
            let candidates = NSWorkspace.shared.urlsForApplications(toOpen: single.url)
            var seenPaths: Set<String> = []
            var uniqueApps: [URL] = []

            if let defaultAppURL {
                seenPaths.insert(defaultAppURL.path)
                uniqueApps.append(defaultAppURL)
            }
            let sortedOthers =
                candidates
                .map(\.standardizedFileURL)
                .filter { seenPaths.insert($0.path).inserted }
                .sorted { displayAppName(for: $0).localizedStandardCompare(displayAppName(for: $1)) == .orderedAscending }
            uniqueApps.append(contentsOf: sortedOthers)

            guard !uniqueApps.isEmpty else {
                openWithPopUp.setItems(["无可用应用"], selectedIndex: 0)
                openWithPopUp.isEnabled = false
                changeAllBtn.isEnabled = false
                return
            }

            openWithAppURLs = uniqueApps
            selectedOpenWithAppURL = uniqueApps.first
            let titles = uniqueApps.enumerated().map { idx, appURL -> String in
                let name = displayAppName(for: appURL)
                if idx == 0, defaultAppURL != nil {
                    return "\(name)（默认）"
                }
                return name
            }
            openWithPopUp.setItems(titles, selectedIndex: 0)
            openWithPopUp.isEnabled = true
            changeAllBtn.isEnabled = commonContentTypeForSelection() != nil
            return
        }

        // Multi-selection: compute shared default app and common candidate apps across eligible local files
        let defaultApps = eligibleFiles.map { NSWorkspace.shared.urlForApplication(toOpen: $0.url)?.standardizedFileURL }
        let distinctDefaultPaths = Set(defaultApps.compactMap { $0?.path })
        let sharedDefaultAppURL: URL? =
            (distinctDefaultPaths.count == 1 && defaultApps.allSatisfy { $0 != nil }) ? defaultApps[0] : nil

        var commonPathSet: Set<String>?
        var pathToURL: [String: URL] = [:]
        for item in eligibleFiles {
            let itemApps = NSWorkspace.shared.urlsForApplications(toOpen: item.url).map(\.standardizedFileURL)
            var currentPaths: Set<String> = []
            for appURL in itemApps {
                currentPaths.insert(appURL.path)
                pathToURL[appURL.path] = appURL
            }
            if let existing = commonPathSet {
                commonPathSet = existing.intersection(currentPaths)
            } else {
                commonPathSet = currentPaths
            }
        }

        var seenPaths: Set<String> = []
        var uniqueApps: [URL] = []
        if let sharedDefaultAppURL {
            seenPaths.insert(sharedDefaultAppURL.path)
            uniqueApps.append(sharedDefaultAppURL)
        }
        let sortedCommon =
            (commonPathSet ?? [])
            .compactMap { pathToURL[$0] }
            .filter { seenPaths.insert($0.path).inserted }
            .sorted { displayAppName(for: $0).localizedStandardCompare(displayAppName(for: $1)) == .orderedAscending }
        uniqueApps.append(contentsOf: sortedCommon)

        guard !uniqueApps.isEmpty else {
            openWithPopUp.setItems(
                [GotooL10n.text("fileInfo.openWith.mixedUnavailable", defaultValue: "Multiple Types")],
                selectedIndex: 0
            )
            openWithPopUp.isEnabled = false
            changeAllBtn.isEnabled = false
            return
        }

        let uniformType = commonContentTypeForSelection()
        if uniformType != nil && !includesFolder && sharedDefaultAppURL != nil {
            openWithAppURLs = uniqueApps
            selectedOpenWithAppURL = uniqueApps.first
            let titles = uniqueApps.enumerated().map { idx, appURL -> String in
                let name = displayAppName(for: appURL)
                if idx == 0 {
                    return "\(name)（默认）"
                }
                return name
            }
            openWithPopUp.setItems(titles, selectedIndex: 0)
            openWithPopUp.isEnabled = true
            changeAllBtn.isEnabled = true
        } else {
            hasMixedOpenWithOption = true
            openWithAppURLs = uniqueApps
            selectedOpenWithAppURL = nil
            let mixedTitle = GotooL10n.text("fileInfo.openWith.mixedPlaceholder", defaultValue: "Multiple Values")
            let titles = [mixedTitle] + uniqueApps.map { displayAppName(for: $0) }
            openWithPopUp.setItems(titles, selectedIndex: 0)
            openWithPopUp.isEnabled = true
            changeAllBtn.isEnabled = false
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
        changeAllBtn.isEnabled = commonContentTypeForSelection() != nil
        statusHintLabel.stringValue = "已选择打开方式：\(displayAppName(for: appURL))"
        statusHintLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
    }

    @objc private func changeAllOpenWith() {
        guard let appURL = selectedOpenWithAppURL,
            let contentType = commonContentTypeForSelection(),
            let primary = localEditableEntries.first
        else {
            return
        }
        let appName = displayAppName(for: appURL)
        let kindName = primary.localizedKind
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
                self.populateOpenWithControls(isLocalEditable: !self.localEditableEntries.isEmpty)
                self.statusHintLabel.stringValue = "已将全部「\(kindName)」更改为使用「\(appName)」打开"
                self.statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            } catch {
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
        let result: OpResult =
            hideExtURLs.count == 1
            ? FileService.setHiddenExtension(hidden, for: hideExtURLs[0])
            : FileService.setHiddenExtension(hidden, for: hideExtURLs)
        switch result {
        case .success:
            refreshLocalEntriesFromDisk()
            if hideExtURLs.count > 1 {
                statusHintLabel.stringValue =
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
                statusHintLabel.stringValue = hidden ? "已隐藏扩展名" : "已显示扩展名"
            }
            statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            onMetadataChanged?()
        case .failure(let err):
            hideExtensionCheck.isChecked = !hidden
            statusHintLabel.stringValue = err.inlineSummary
            statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    @objc private func saveComment() {
        let localURLs = localEditableEntries.map(\.url)
        guard !localURLs.isEmpty else { return }
        let commentText = commentField.stringValue
        let result: OpResult =
            localURLs.count == 1
            ? FileService.writeFinderComment(commentText, for: localURLs[0])
            : FileService.writeFinderComment(commentText, for: localURLs)
        switch result {
        case .success:
            if localURLs.count > 1 {
                statusHintLabel.stringValue = String(
                    format: GotooL10n.text("fileInfo.status.commentSavedBatch", defaultValue: "Saved Finder comment for %d items"),
                    localURLs.count
                )
            } else {
                statusHintLabel.stringValue = "已保存访达备注"
            }
            statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            onMetadataChanged?()
        case .failure(let err):
            statusHintLabel.stringValue = err.inlineSummary
            statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    private func applyLockState(_ locked: Bool) {
        let localURLs = localEditableEntries.map(\.url)
        guard !localURLs.isEmpty else { return }
        switch FileService.setLocked(locked, for: localURLs) {
        case .success:
            statusHintLabel.stringValue =
                locked
                ? (entries.count > 1 ? "已锁定全部 \(localURLs.count) 个项目" : "已锁定文件")
                : (entries.count > 1 ? "已解锁全部 \(localURLs.count) 个项目" : "已解除锁定")
            statusHintLabel.textColor = AppState.shared.resolvedTheme.success
            onMetadataChanged?()
        case .failure(let err):
            statusHintLabel.stringValue = err.inlineSummary
            statusHintLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    private func refreshLocalEntriesFromDisk() {
        entries = entries.map { item in
            guard !item.isRemote && !item.isArchiveMember && item.url.isFileURL else { return item }
            return FileService.makeEntry(for: item.url)
        }
    }

    private func refreshTagUI() {
        let localEntries = localEditableEntries
        let hasLocal = !localEntries.isEmpty
        for pair in tagDotButtons {
            let state = hasLocal ? FileService.tagState(for: pair.name, in: localEntries) : .off
            pair.button.isEnabled = hasLocal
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
        tagTokenField.isEnabled = hasLocal
        tagTokenField.setTags(common)
        clearTagBtn.isEnabled = hasLocal && localEntries.contains { !$0.tagNames.isEmpty }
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
        let skipped = entries.count - localURLs.count
        let report = FileService.toggleFinderTag(name, for: localURLs, skippedExternalCount: skipped)
        if case .added(let addedName) = report.action {
            AppState.shared.recordUsedTags([addedName])
        }
        refreshLocalEntriesFromDisk()
        refreshTagUI()
        reportTagOperation(report)
        onMetadataChanged?()
    }

    private func commitTokenFieldTags(_ newTags: [String]) {
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let skipped = entries.count - localURLs.count
        let report = FileService.applyTokenFieldChanges(
            previousCommonTags: previousCommonTags,
            newTags: newTags,
            to: localURLs,
            skippedExternalCount: skipped
        )
        AppState.shared.recordUsedTags(newTags)
        refreshLocalEntriesFromDisk()
        refreshTagUI()
        reportTagOperation(report)
        onMetadataChanged?()
    }

    @objc private func clearTag() {
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else { return }
        let skipped = entries.count - localURLs.count
        let report = FileService.clearFinderTags(for: localURLs, skippedExternalCount: skipped)
        refreshLocalEntriesFromDisk()
        refreshTagUI()
        reportTagOperation(report)
        onMetadataChanged?()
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, self.selectionGeneration == generation, FileManager.default.fileExists(atPath: newURL.path) else { return }
                let updated = FileService.makeEntry(for: newURL)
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

// MARK: - 3. 图像格式转换与缩放窗口

@MainActor
public final class ConvertImageWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let entries: [FileEntry]
    public var onFinished: ((Int, [String]) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    private let formCard = GotooCardView(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "")
    private let formatPopUp = GotooPopUpButton(frame: .zero)
    private let qualityTitleLabel = NSTextField(labelWithString: "压缩质量")
    private let qualitySlider = NSSlider(value: 88, minValue: 10, maxValue: 100, target: nil, action: nil)
    private let qualityValueLabel = NSTextField(labelWithString: "88%")
    private let qualityHintLabel = NSTextField(labelWithString: "无损格式")
    private let resizeSwitch = GotooToggleSwitch(isOn: false)
    private let maxDimLbl = NSTextField(labelWithString: "最大边长 (px)")
    private let maxDimField = GotooCapsuleTextField(frame: .zero)
    private let progressText = NSTextField(labelWithString: "")
    private let operationBar = ToolOperationBar(frame: .zero)
    private let convertBtn = GotooPillButton(title: "开始转换", style: .accent)
    private let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private let footerDivider = HairlineView(frame: .zero)
    private let noteLabel = NSTextField(wrappingLabelWithString: "转换后的文件将保存在原目录并自动避免重名覆盖。")
    private var formSecondaryLabels: [NSTextField] = []
    private var convertTask: Task<Void, Never>?
    private var convertCancelToken: ToolOperationCancelToken?
    private var convertGeneration: UInt64 = 0
    private var isConverting = false
    private var appliedExtraFooterHeight: CGFloat = 0

    public init(entries: [FileEntry]) {
        self.entries = entries.filter { $0.isImage && !$0.isRemote }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "图像格式转换与缩放"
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
        for label in formSecondaryLabels {
            label.textColor = theme.inkSecondary
        }
        qualityTitleLabel.textColor = selectedFormat.supportsQuality ? theme.inkSecondary : theme.inkTertiary
        qualityValueLabel.textColor = theme.inkPrimary
        qualityHintLabel.textColor = theme.inkTertiary
        maxDimLbl.textColor = resizeSwitch.isOn ? theme.inkPrimary : theme.inkTertiary
        noteLabel.textColor = theme.inkTertiary
        progressText.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        qualitySlider.trackFillColor = theme.accent
        qualitySlider.needsDisplay = true
        maxDimField.applyTheme()
        formCard.needsDisplay = true
        formatPopUp.needsDisplay = true
        resizeSwitch.needsDisplay = true
        cancelBtn.needsDisplay = true
        convertBtn.needsDisplay = true
        operationBar.applyTheme()
        applyTextScale()
    }

    public func applyTextScale() {
        operationBar.applyTextScale()
        progressText.font = DesignTokens.fontSmall(11.5)
        guard let win = window, let content = win.contentView else { return }

        let width = content.bounds.width
        let footerBottom: CGFloat = 14
        let footerTop: CGFloat = 8
        let baseFooterHeight: CGFloat = 50
        let barHeight = operationBar.preferredHeight()
        let footerHeight = footerBottom + barHeight + footerTop
        let extraFooter = max(0, footerHeight - baseFooterHeight)

        if abs(extraFooter - appliedExtraFooterHeight) > 0.5 {
            let delta = extraFooter - appliedExtraFooterHeight
            let footerViews: Set<ObjectIdentifier> = [
                ObjectIdentifier(footerDivider),
                ObjectIdentifier(progressText),
                ObjectIdentifier(operationBar),
                ObjectIdentifier(cancelBtn),
                ObjectIdentifier(convertBtn),
            ]
            for subview in content.subviews where !footerViews.contains(ObjectIdentifier(subview)) {
                subview.frame.origin.y += delta
            }
            win.setContentSize(NSSize(width: width, height: 300 + extraFooter))
            appliedExtraFooterHeight = extraFooter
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

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        var dimSuffix = ""
        if let first = entries.first, let meta = ImageToolsService.metadata(for: first.url) {
            dimSuffix = " · \(meta.formattedSummary)"
        }
        summaryLabel.stringValue = "已选择 \(entries.count) 张图片\(dimSuffix)"
        summaryLabel.font = DesignTokens.fontMedium(12.5)
        summaryLabel.textColor = theme.inkPrimary
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.frame = NSRect(x: 20, y: 260, width: W - 40, height: 18)
        content.addSubview(summaryLabel)

        formCard.showsShadow = false
        formCard.frame = NSRect(x: 16, y: 58, width: W - 32, height: 190)
        content.addSubview(formCard)

        func addLabel(_ label: NSTextField, y: CGFloat) {
            label.font = DesignTokens.fontSmall(11.5)
            label.textColor = theme.inkSecondary
            label.alignment = .left
            label.frame = NSRect(x: 28, y: y + 3, width: 72, height: 16)
            content.addSubview(label)
        }

        let fmtLbl = NSTextField(labelWithString: "输出格式")
        addLabel(fmtLbl, y: 210)
        formSecondaryLabels.append(fmtLbl)
        formatPopUp.setCases(ImageOutputFormat.allCases, selected: .png, title: \.rawValue)
        formatPopUp.onSelect = { [weak self] _, _ in self?.formatChanged() }
        formatPopUp.frame = NSRect(x: 108, y: 205, width: W - 136, height: 26)
        GotooAccessibilityHelpers.associateLabel(fmtLbl, with: formatPopUp)
        content.addSubview(formatPopUp)

        addLabel(qualityTitleLabel, y: 170)
        qualitySlider.cell = ConvertSliderCell()
        qualitySlider.minValue = 10
        qualitySlider.maxValue = 100
        qualitySlider.doubleValue = 88
        qualitySlider.trackFillColor = theme.accent
        qualitySlider.target = self
        qualitySlider.action = #selector(sliderChanged)
        qualitySlider.frame = NSRect(x: 108, y: 168, width: W - 196, height: 20)
        content.addSubview(qualitySlider)

        qualityValueLabel.font = DesignTokens.fontMonoDigits(11.5)
        qualityValueLabel.alignment = .right
        qualityValueLabel.textColor = theme.inkPrimary
        qualityValueLabel.frame = NSRect(x: W - 82, y: 170, width: 54, height: 16)
        content.addSubview(qualityValueLabel)

        qualityHintLabel.font = DesignTokens.fontSmall(10.5)
        qualityHintLabel.alignment = .right
        qualityHintLabel.textColor = theme.inkTertiary
        qualityHintLabel.frame = NSRect(x: W - 110, y: 170, width: 82, height: 16)
        content.addSubview(qualityHintLabel)

        let resizeLbl = NSTextField(labelWithString: "限制尺寸")
        addLabel(resizeLbl, y: 131)
        formSecondaryLabels.append(resizeLbl)
        resizeSwitch.frame = NSRect(x: 108, y: 131, width: 34, height: 19)
        resizeSwitch.onToggle = { [weak self] on in
            self?.maxDimField.isEnabled = on
            let theme = AppState.shared.resolvedTheme
            self?.maxDimLbl.textColor = on ? theme.inkPrimary : theme.inkTertiary
            self?.rebuildKeyViewLoop()
        }
        content.addSubview(resizeSwitch)

        maxDimLbl.font = DesignTokens.fontSmall(11.5)
        maxDimLbl.textColor = theme.inkTertiary
        maxDimLbl.frame = NSRect(x: 152, y: 132, width: 92, height: 16)
        content.addSubview(maxDimLbl)

        maxDimField.stringValue = "1920"
        maxDimField.font = DesignTokens.fontMonoDigits(12)
        maxDimField.isEnabled = false
        maxDimField.frame = NSRect(x: W - 116, y: 128, width: 88, height: 25)
        maxDimField.onSubmit = { [weak self] _ in self?.startConvert() }
        GotooAccessibilityHelpers.associateLabel(maxDimLbl, with: maxDimField)
        content.addSubview(maxDimField)

        noteLabel.font = DesignTokens.fontSmall(11)
        noteLabel.textColor = theme.inkTertiary
        noteLabel.frame = NSRect(x: 28, y: 74, width: W - 56, height: 32)
        content.addSubview(noteLabel)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        progressText.font = DesignTokens.fontSmall(11.5)
        progressText.textColor = theme.inkTertiary
        progressText.frame = NSRect(x: 18, y: 20, width: W - 210, height: 16)
        content.addSubview(progressText)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.frame = NSRect(x: 16, y: 14, width: W - 128, height: 28)
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveConversion()
        }
        content.addSubview(operationBar)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 14, width: 80, height: 28)
        content.addSubview(cancelBtn)

        convertBtn.keyEquivalent = "\r"
        convertBtn.target = self
        convertBtn.action = #selector(startConvert)
        convertBtn.frame = NSRect(x: W - 102, y: 14, width: 86, height: 28)
        content.addSubview(convertBtn)

        formatChanged()
    }

    @objc private func formatChanged() {
        let theme = AppState.shared.resolvedTheme
        let fmt = selectedFormat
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

    private var selectedFormat: ImageOutputFormat {
        formatPopUp.selectedCase(from: ImageOutputFormat.allCases) ?? .png
    }

    public func windowWillClose(_ notification: Notification) {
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
        convertBtn.isEnabled = true
        progressText.isHidden = false
    }

    public func cancelActiveConversion() {
        guard isConverting || convertTask != nil else { return }
        convertCancelToken?.cancel()
        convertTask?.cancel()
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }

    @objc private func startConvert() {
        guard !entries.isEmpty, !isConverting else { return }
        let fmt = selectedFormat
        let quality = qualitySlider.doubleValue / 100.0
        let maxDim: Int? = resizeSwitch.isOn ? max(16, Int(maxDimField.stringValue) ?? 1920) : nil
        let targets = entries
        let total = targets.count

        stopConversionTask()
        let generation = convertGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        convertCancelToken = token
        isConverting = true
        convertBtn.isEnabled = false
        cancelBtn.isHidden = true
        progressText.isHidden = true
        operationBar.startDeterminate(status: "0 / \(total)", fraction: 0.0)

        convertTask = Task { @MainActor [weak self] in
            let outcome: (okCount: Int, failures: [String], cancelled: Bool) = await BlockingIOExecutor.run(qos: .userInitiated) {
                var okCount = 0
                var failures: [String] = []
                var wasCancelled = false
                for (index, entry) in targets.enumerated() {
                    if token.isCancelled || Task.isCancelled {
                        wasCancelled = true
                        break
                    }
                    let stem = entry.url.deletingPathExtension().lastPathComponent
                    let dir = entry.url.deletingLastPathComponent()
                    let outURL = FileService.uniqueTarget(dir, "\(stem).\(fmt.fileExtension)")
                    switch ImageToolsService.convertImage(at: entry.url, to: outURL, format: fmt, maxDimension: maxDim, quality: quality) {
                    case .success:
                        okCount += 1
                    case .failure(let err):
                        failures.append(err.message)
                    }
                    let completed = index + 1
                    let snapshot = ToolOperationProgress.determinate(
                        completed: Int64(completed),
                        total: Int64(total),
                        message: "\(completed) / \(total)"
                    )
                    throttler.emit(snapshot) { progress in
                        guard let self, !token.isCancelled, self.convertGeneration == generation else { return }
                        self.operationBar.update(progress: progress)
                    }
                }
                return (okCount, failures, wasCancelled || token.isCancelled || Task.isCancelled)
            }
            guard let self, self.convertGeneration == generation else { return }
            self.convertTask = nil
            self.convertCancelToken = nil
            self.isConverting = false
            self.cancelBtn.isHidden = false
            self.convertBtn.isEnabled = true
            self.progressText.isHidden = false
            if outcome.cancelled {
                let cancelMsg = "已取消（已完成 \(outcome.okCount) / \(total) 张）"
                self.progressText.stringValue = cancelMsg
                self.operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
                return
            }
            let doneMsg: String
            let donePriority: NSAccessibilityPriorityLevel
            if outcome.failures.isEmpty {
                doneMsg = String(
                    format: GotooL10n.text(
                        "convertImage.status.completed",
                        defaultValue: "Converted %d of %d images"
                    ),
                    outcome.okCount,
                    total
                )
                donePriority = .medium
            } else {
                doneMsg = String(
                    format: GotooL10n.text(
                        "convertImage.status.completedWithFailures",
                        defaultValue: "Converted %d images (%d failed)"
                    ),
                    outcome.okCount,
                    outcome.failures.count
                )
                donePriority = .high
            }
            self.operationBar.stop(hide: true, finalStatus: doneMsg, priority: donePriority)
            self.onFinished?(outcome.okCount, outcome.failures)
            self.window?.close()
        }
    }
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
