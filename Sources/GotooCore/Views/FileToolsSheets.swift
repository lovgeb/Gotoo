import AppKit
import GotooAI

// MARK: - 1. 哈希计算与对比窗口 (⌥⌘H)

@MainActor
public final class FileHashWindowController: NSWindowController {

    private let fileURL: URL
    private var result: FileHashResult?

    private let resultCard = GotooCardView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "正在计算哈希…")
    private var valueFields: [(String, GotooCapsuleTextField)] = []
    private let compareField = GotooCapsuleTextField(frame: .zero)
    private let matchBadge = GotooStatusBadge(frame: .zero)

    public init(url: URL) {
        self.fileURL = url
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 386),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "文件哈希值 · \(url.lastPathComponent)"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI()
        computeAsync()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let H = content.bounds.height

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkSecondary
        statusLabel.frame = NSRect(x: 16, y: H - 32, width: W - 144, height: 16)
        content.addSubview(statusLabel)

        let copyAllBtn = GotooPillButton(title: "复制全部报告", symbol: "doc.on.doc", style: .accent)
        copyAllBtn.controlSize = .small
        copyAllBtn.target = self
        copyAllBtn.action = #selector(copyAllHashes)
        copyAllBtn.frame = NSRect(x: W - 126, y: H - 35, width: 110, height: 22)
        content.addSubview(copyAllBtn)

        resultCard.frame = NSRect(x: 16, y: 16, width: W - 32, height: H - 62)
        content.addSubview(resultCard)

        let algos = ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512", "CRC32"]
        var y = H - 88
        for (idx, algo) in algos.enumerated() {
            let lbl = NSTextField(labelWithString: algo)
            lbl.font = DesignTokens.fontSmall(11.5)
            lbl.textColor = theme.inkSecondary
            lbl.alignment = .right
            lbl.frame = NSRect(x: 20, y: y + 4, width: 64, height: 16)
            content.addSubview(lbl)

            let tf = GotooCapsuleTextField(frame: NSRect(x: 90, y: y, width: W - 182, height: 25))
            tf.isEditable = false
            tf.isTextSelectable = true
            tf.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
            tf.lineBreakMode = .byTruncatingMiddle
            content.addSubview(tf)
            valueFields.append((algo, tf))

            let copyBtn = GotooPillButton(title: "复制", style: .neutral)
            copyBtn.controlSize = .small
            copyBtn.tag = idx
            copyBtn.target = self
            copyBtn.action = #selector(copyHash(_:))
            copyBtn.frame = NSRect(x: W - 84, y: y, width: 56, height: 25)
            content.addSubview(copyBtn)
            y -= 34
        }

        let cmpDivider = HairlineView(frame: NSRect(x: 28, y: 104, width: W - 56, height: 0.5))
        cmpDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(cmpDivider)

        let cmpLbl = NSTextField(labelWithString: "校验比对")
        cmpLbl.font = DesignTokens.fontSmall(11.5)
        cmpLbl.textColor = theme.inkSecondary
        cmpLbl.alignment = .right
        cmpLbl.frame = NSRect(x: 20, y: 70, width: 64, height: 16)
        content.addSubview(cmpLbl)

        compareField.placeholderString = "粘贴期望的 MD5 / SHA / CRC32 进行自动比对"
        compareField.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        compareField.lineBreakMode = .byTruncatingMiddle
        compareField.frame = NSRect(x: 90, y: 66, width: W - 182, height: 25)
        compareField.onTextChanged = { [weak self] _ in
            self?.evaluateComparison()
        }
        content.addSubview(compareField)

        matchBadge.frame = NSRect(x: 90, y: 34, width: 156, height: 18)
        content.addSubview(matchBadge)
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }

    public func setCompareText(_ text: String) {
        compareField.stringValue = text
        evaluateComparison()
    }

    private func computeAsync() {
        let url = fileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = FileService.computeHashes(for: url)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch res {
                case .success(let h):
                    self.result = h
                    let sz = h.byteCount < 1000 ? "\(h.byteCount) B" : ByteCountFormatter.string(fromByteCount: h.byteCount, countStyle: .file)
                    self.statusLabel.stringValue = "大小：\(sz) · 6 项算法已完成"
                    let map = [h.md5, h.sha1, h.sha256, h.sha384, h.sha512, h.crc32]
                    for (i, pair) in self.valueFields.enumerated() {
                        pair.1.stringValue = map[safe: i] ?? ""
                    }
                    self.evaluateComparison()
                case .failure(let err):
                    self.statusLabel.stringValue = "计算失败：\(err.message)"
                    self.statusLabel.textColor = AppState.shared.resolvedTheme.danger
                }
            }
        }
    }

    private func evaluateComparison() {
        let theme = AppState.shared.resolvedTheme
        let needle = compareField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let r = result else {
            matchBadge.configure(text: "", tint: theme.inkSecondary)
            return
        }
        if let matched = r.matchingAlgorithm(for: needle) {
            matchBadge.configure(text: "✓ 匹配 \(matched)", tint: theme.success)
        } else {
            matchBadge.configure(text: "✕ 不匹配", tint: theme.danger)
        }
    }

    @objc private func copyAllHashes() {
        guard let h = result else { return }
        let txt = """
        文件: \(h.fileName)
        大小: \(h.byteCount) 字节
        MD5: \(h.md5)
        SHA-1: \(h.sha1)
        SHA-256: \(h.sha256)
        SHA-384: \(h.sha384)
        SHA-512: \(h.sha512)
        CRC32: \(h.crc32)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(txt, forType: .string)
        AppState.shared.setStatus("已复制全部 6 项哈希报告", severity: .success)
    }

    @objc private func copyHash(_ sender: NSButton) {
        guard let text = valueFields[safe: sender.tag]?.1.stringValue, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AppState.shared.setStatus("已复制 \(valueFields[sender.tag].0) 哈希值", severity: .success)
    }
}

// MARK: - 2. 按条件选择窗口 (⌥⌘F)

@MainActor
public final class MatchSelectWindowController: NSWindowController {

    public var onApplySelection: ((SearchQuery) -> Void)?
    private let formCard = GotooCardView(frame: .zero)
    private let queryField = GotooCapsuleTextField(frame: .zero)
    private let kindPopUp = GotooPopUpButton(frame: .zero)

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 210),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "按条件选择 (Match & Select)"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: 138)
        content.addSubview(formCard)

        let hint = NSTextField(labelWithString: "支持语法：ext:swift  -排除词  /正则/  size:>1MB  modified:7d")
        hint.font = DesignTokens.fontSmall(11)
        hint.textColor = theme.inkSecondary
        hint.frame = NSRect(x: 28, y: 164, width: W - 56, height: 16)
        content.addSubview(hint)

        queryField.placeholderString = "例如：ext:png -thumb 或 /report_\\d+/"
        queryField.font = DesignTokens.fontBody(13)
        queryField.frame = NSRect(x: 28, y: 120, width: W - 56, height: 28)
        queryField.onSubmit = { [weak self] _ in self?.apply() }
        content.addSubview(queryField)

        let kindLbl = NSTextField(labelWithString: "快捷类型")
        kindLbl.font = DesignTokens.fontSmall(11.5)
        kindLbl.textColor = theme.inkSecondary
        kindLbl.frame = NSRect(x: 28, y: 80, width: 60, height: 16)
        content.addSubview(kindLbl)

        kindPopUp.setItems(["不限", "仅文件夹 (kind:folder)", "图片 (kind:image)", "视频 (kind:video)", "代码 (kind:code)", "压缩包 (kind:archive)"], selectedIndex: 0)
        kindPopUp.frame = NSRect(x: 92, y: 74, width: 224, height: 26)
        content.addSubview(kindPopUp)

        let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 196, y: 14, width: 82, height: 28)
        content.addSubview(cancelBtn)

        let okBtn = GotooPillButton(title: "选中匹配项", style: .accent)
        okBtn.target = self
        okBtn.action = #selector(apply)
        okBtn.keyEquivalent = "\r"
        okBtn.frame = NSRect(x: W - 106, y: 14, width: 90, height: 28)
        content.addSubview(okBtn)
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }

    @objc private func apply() {
        var parts = [queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)]
        switch kindPopUp.indexOfSelectedItem {
        case 1: parts.append("kind:folder")
        case 2: parts.append("kind:image")
        case 3: parts.append("kind:video")
        case 4: parts.append("kind:code")
        case 5: parts.append("kind:archive")
        default: break
        }
        let raw = parts.filter { !$0.isEmpty }.joined(separator: " ")
        onApplySelection?(SearchQuery(rawQuery: raw))
        window?.close()
    }
}

// MARK: - 3. 双窗格同步选择窗口

@MainActor
public final class SyncSelectWindowController: NSWindowController {
    public var onSelectCriterion: ((SyncCompareCriterion) -> Void)?
    private let formCard = GotooCardView(frame: .zero)
    private let criterionPopUp = GotooPopUpButton(frame: .zero)

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 392, height: 164),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "双窗格同步选择"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: 92)
        content.addSubview(formCard)

        let desc = NSTextField(labelWithString: "对比前两个窗格中的文件与文件夹并自动选中差异项：")
        desc.font = DesignTokens.fontSmall(11.5)
        desc.textColor = theme.inkSecondary
        desc.frame = NSRect(x: 28, y: 116, width: W - 56, height: 16)
        content.addSubview(desc)

        criterionPopUp.setItems(SyncCompareCriterion.allCases.map(\.rawValue), selectedIndex: 0)
        criterionPopUp.frame = NSRect(x: 28, y: 72, width: W - 56, height: 28)
        content.addSubview(criterionPopUp)

        let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 14, width: 82, height: 28)
        content.addSubview(cancelBtn)

        let applyBtn = GotooPillButton(title: "执行对比", style: .accent)
        applyBtn.target = self
        applyBtn.action = #selector(apply)
        applyBtn.keyEquivalent = "\r"
        applyBtn.frame = NSRect(x: W - 100, y: 14, width: 84, height: 28)
        content.addSubview(applyBtn)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }
    @objc private func apply() {
        if let title = criterionPopUp.titleOfSelectedItem,
           let crit = SyncCompareCriterion(rawValue: title) {
            onSelectCriterion?(crit)
        }
        window?.close()
    }
}

// MARK: - 4. 压缩选项窗口

@MainActor
public final class CompressOptionsWindowController: NSWindowController {
    public var onConfirm: ((_ name: String, _ format: ArchiveFormat, _ excludes: [String], _ password: String?) -> Void)?

    private let formCard = GotooCardView(frame: .zero)
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let formatPopUp = GotooPopUpButton(frame: .zero)
    private let ignoreMetaCheck = GotooCheckBox(title: "忽略 .DS_Store / __MACOSX / .git", isChecked: true)
    private let passwordField = GotooCapsuleTextField(secure: true, frame: .zero)

    public init(defaultName: String) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 432, height: 248),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "压缩归档选项"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: 176)
        content.addSubview(formCard)

        nameField.stringValue = defaultName
        nameField.frame = NSRect(x: 106, y: 188, width: W - 134, height: 26)
        formatPopUp.setItems(ArchiveFormat.allCases.map(\.rawValue), selectedIndex: 0)
        formatPopUp.frame = NSRect(x: 106, y: 150, width: 184, height: 26)
        ignoreMetaCheck.frame = NSRect(x: 106, y: 114, width: 280, height: 20)
        passwordField.placeholderString = "可选密码（仅 ZIP 支持）"
        passwordField.frame = NSRect(x: 106, y: 72, width: 224, height: 26)
        passwordField.onSubmit = { [weak self] _ in self?.confirm() }

        for (title, y) in [("归档名称", 193), ("格式", 155), ("密码", 77)] as [(String, CGFloat)] {
            let l = NSTextField(labelWithString: title)
            l.font = DesignTokens.fontSmall(11.5)
            l.textColor = theme.inkSecondary
            l.alignment = .right
            l.frame = NSRect(x: 24, y: y, width: 74, height: 16)
            content.addSubview(l)
        }
        for v: NSView in [nameField, formatPopUp, ignoreMetaCheck, passwordField] { content.addSubview(v) }

        let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 14, width: 82, height: 28)
        let okBtn = GotooPillButton(title: "开始压缩", style: .accent)
        okBtn.target = self
        okBtn.action = #selector(confirm)
        okBtn.keyEquivalent = "\r"
        okBtn.frame = NSRect(x: W - 100, y: 14, width: 84, height: 28)
        content.addSubview(cancelBtn)
        content.addSubview(okBtn)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }
    @objc private func confirm() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let fmt = ArchiveFormat(rawValue: formatPopUp.titleOfSelectedItem ?? "") ?? .zip
        let excludes = ignoreMetaCheck.isChecked ? [".DS_Store", "__MACOSX", "*/.DS_Store", ".git", "*/.git/*"] : []
        let pwd = passwordField.stringValue.isEmpty ? nil : passwordField.stringValue
        onConfirm?(name.isEmpty ? "GotooArchive" : name, fmt, excludes, pwd)
        window?.close()
    }
}

// MARK: - 5. 连接远程服务器窗口 (⇧⌘K)

@MainActor
public final class ConnectServerWindowController: NSWindowController, NSWindowDelegate {

    public var onConnect: ((ServerConnectionConfig, String?) -> Void)?
    public var onUserDidMove: (() -> Void)?

    private let formCard = GotooCardView(frame: .zero)
    private let savedPopUp = GotooPopUpButton(frame: .zero)
    private let deleteServerBtn = GotooPillButton(title: "删除", style: .destructive)
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let kindPopUp = GotooPopUpButton(frame: .zero)
    private let hostField = GotooCapsuleTextField(frame: .zero)
    private let portField = GotooCapsuleTextField(frame: .zero)
    private let userField = GotooCapsuleTextField(frame: .zero)
    private let passField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let pathField = GotooCapsuleTextField(frame: .zero)
    private let tlsCheck = GotooCheckBox(title: "使用 TLS / HTTPS", isChecked: true)

    private let sshKeyLabel = NSTextField(labelWithString: "SSH 私钥")
    private let sshKeyPopUp = GotooPopUpButton(frame: .zero)
    private let sshPermLabel = NSTextField(labelWithString: "")
    private let sshFixPermBtn = GotooPillButton(title: "修复为 0600", style: .accent)

    private var savedServers: [ServerConnectionConfig] = []
    private var editingServerID: UUID?
    private var sshCandidates: [NetworkService.SSHIdentityCandidate] = []
    private var selectedSSHKeyPath: String?

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 468),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "连接服务器"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        reloadSaved()
        reloadSSHKeys(selecting: nil)
        updateProtocolControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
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
        let H = content.bounds.height

        let headerTitle = NSTextField(labelWithString: "连接远程服务器")
        headerTitle.font = DesignTokens.fontTitle(15)
        headerTitle.textColor = theme.inkPrimary
        headerTitle.frame = NSRect(x: 20, y: H - 30, width: W - 40, height: 20)
        headerTitle.autoresizingMask = [.width, .minYMargin]
        content.addSubview(headerTitle)

        let headerSub = NSTextField(labelWithString: "支持 WebDAV / SFTP / SMB / FTP，密码与密钥仅存系统钥匙串")
        headerSub.font = DesignTokens.fontSmall(11)
        headerSub.textColor = theme.inkTertiary
        headerSub.frame = NSRect(x: 20, y: H - 48, width: W - 40, height: 15)
        headerSub.autoresizingMask = [.width, .minYMargin]
        content.addSubview(headerSub)

        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: H - 112)
        formCard.autoresizingMask = [.width, .height]
        content.addSubview(formCard)

        savedPopUp.onSelect = { [weak self] _, _ in self?.pickSaved() }
        deleteServerBtn.controlSize = .small
        deleteServerBtn.target = self
        deleteServerBtn.action = #selector(deleteSaved)
        deleteServerBtn.isEnabled = false

        kindPopUp.setItems(ServerProtocolKind.allCases.map(\.rawValue), selectedIndex: 0)
        kindPopUp.onSelect = { [weak self] _, _ in self?.kindChanged() }

        sshKeyPopUp.onSelect = { [weak self] _, _ in self?.sshKeyChanged() }

        sshPermLabel.font = DesignTokens.fontSmall(10.5)
        sshPermLabel.textColor = theme.inkSecondary
        sshFixPermBtn.controlSize = .mini
        sshFixPermBtn.font = DesignTokens.fontMicro(10)
        sshFixPermBtn.target = self
        sshFixPermBtn.action = #selector(fixSSHPermissions)
        sshFixPermBtn.isHidden = true

        nameField.placeholderString = "例如：生产服务器"
        hostField.placeholderString = "files.example.com"
        portField.stringValue = "443"
        userField.placeholderString = "例如：root 或 ubuntu"
        passField.placeholderString = "可选（使用 SSH 私钥时留空）"
        pathField.stringValue = "/"
        pathField.placeholderString = "例如：/ 或 /srv/data"

        let savedDivider = HairlineView(frame: NSRect(x: 28, y: 348, width: W - 56, height: 0.5))
        savedDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        savedDivider.autoresizingMask = [.width, .minYMargin]
        content.addSubview(savedDivider)

        let rows: [(String, NSView, CGFloat, CGFloat)] = [
            ("已存配置", savedPopUp, 364, W - 208),
            ("连接名称", nameField, 312, W - 138),
            ("协议", kindPopUp, 276, 178),
            ("主机地址", hostField, 240, W - 246),
            ("用户名", userField, 204, W - 138),
            ("密码", passField, 168, W - 138),
            ("根路径", pathField, 132, W - 138),
        ]
        for (title, control, y, w) in rows {
            let l = NSTextField(labelWithString: title)
            l.font = DesignTokens.fontSmall(11.5)
            l.textColor = theme.inkSecondary
            l.alignment = .right
            l.frame = NSRect(x: 24, y: y + 4, width: 76, height: 16)
            l.autoresizingMask = [.minYMargin]
            content.addSubview(l)

            control.frame = NSRect(x: 108, y: y, width: w, height: 26)
            control.autoresizingMask = [.minYMargin]
            content.addSubview(control)
        }

        let portLbl = NSTextField(labelWithString: "端口")
        portLbl.font = DesignTokens.fontSmall(11.5)
        portLbl.textColor = theme.inkSecondary
        portLbl.alignment = .right
        portLbl.frame = NSRect(x: W - 132, y: 244, width: 32, height: 16)
        portLbl.autoresizingMask = [.minYMargin]
        content.addSubview(portLbl)

        portField.frame = NSRect(x: W - 94, y: 240, width: 64, height: 26)
        portField.autoresizingMask = [.minYMargin]
        content.addSubview(portField)

        deleteServerBtn.frame = NSRect(x: W - 92, y: 365, width: 62, height: 24)
        deleteServerBtn.autoresizingMask = [.minYMargin]
        content.addSubview(deleteServerBtn)

        tlsCheck.frame = NSRect(x: 298, y: 279, width: 168, height: 20)
        tlsCheck.autoresizingMask = [.minYMargin]
        content.addSubview(tlsCheck)

        sshKeyLabel.font = DesignTokens.fontSmall(11.5)
        sshKeyLabel.textColor = theme.inkSecondary
        sshKeyLabel.alignment = .right
        sshKeyLabel.frame = NSRect(x: 24, y: 100, width: 76, height: 16)
        sshKeyLabel.autoresizingMask = [.minYMargin]
        content.addSubview(sshKeyLabel)
        sshKeyPopUp.frame = NSRect(x: 108, y: 96, width: W - 138, height: 26)
        sshKeyPopUp.autoresizingMask = [.minYMargin]
        content.addSubview(sshKeyPopUp)

        sshPermLabel.frame = NSRect(x: 110, y: 70, width: W - 234, height: 15)
        sshPermLabel.autoresizingMask = [.minYMargin]
        sshFixPermBtn.frame = NSRect(x: W - 118, y: 67, width: 88, height: 21)
        sshFixPermBtn.autoresizingMask = [.minYMargin]
        content.addSubview(sshPermLabel)
        content.addSubview(sshFixPermBtn)

        let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 14, width: 82, height: 28)
        let connectBtn = GotooPillButton(title: "连接", style: .accent)
        connectBtn.target = self
        connectBtn.action = #selector(connect)
        connectBtn.keyEquivalent = "\r"
        connectBtn.frame = NSRect(x: W - 100, y: 14, width: 84, height: 28)
        content.addSubview(cancelBtn)
        content.addSubview(connectBtn)
    }

    public func selectProtocol(_ kind: ServerProtocolKind) {
        kindPopUp.selectItem(withTitle: kind.rawValue)
        kindChanged()
    }

    private func reloadSaved() {
        savedServers = AppState.shared.settings.savedServers
        var titles = ["新建服务器配置"]
        for s in savedServers {
            titles.append("\(s.name) (\(s.kind.rawValue))")
        }
        savedPopUp.setItems(titles, selectedIndex: 0)
        deleteServerBtn.isEnabled = false
    }

    private func reloadSSHKeys(selecting path: String?) {
        sshCandidates = NetworkService.discoverSSHIdentityFiles()
        selectedSSHKeyPath = path
        var titles = ["不使用私钥（密码 / ssh-agent）"]
        for cand in sshCandidates {
            let permStr = cand.posixPermissions.map { String(format: "%04o", $0) } ?? "—"
            let badge = cand.isPermissionsSecure ? "安全" : "权限过宽"
            titles.append("~/.ssh/\(cand.name)  [\(permStr) · \(badge)]")
        }
        if let path, !path.isEmpty, !sshCandidates.contains(where: { $0.path == path }) {
            let name = URL(fileURLWithPath: path).lastPathComponent
            titles.append("自定义：\(name) (\(path))")
            sshCandidates.append(NetworkService.SSHIdentityCandidate(
                path: path,
                name: name,
                posixPermissions: FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)),
                isPermissionsSecure: ((FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)) ?? 0o644) & 0o077) == 0
            ))
        }
        titles.append("浏览其他私钥文件…")

        let selIdx: Int
        if let path, let idx = sshCandidates.firstIndex(where: { $0.path == path }) {
            selIdx = idx + 1
        } else {
            selIdx = 0
        }
        sshKeyPopUp.setItems(titles, selectedIndex: selIdx)
        updateSSHPermissionBadge()
    }

    private func updateSSHPermissionBadge() {
        let theme = AppState.shared.resolvedTheme
        guard let keyPath = selectedSSHKeyPath, !keyPath.isEmpty else {
            sshPermLabel.stringValue = "可选从 ~/.ssh/ 选择 id_ed25519 / id_rsa 等私钥"
            sshPermLabel.textColor = theme.inkTertiary
            sshFixPermBtn.isHidden = true
            return
        }
        let perm = FileService.readPOSIXPermissions(for: URL(fileURLWithPath: keyPath))
        let permStr = perm.map { String(format: "%04o", $0) } ?? "未知"
        let secure = perm.map { ($0 & 0o077) == 0 } ?? false
        if secure {
            sshPermLabel.stringValue = "✓ 私钥权限 \(permStr) 符合 OpenSSH 安全规范"
            sshPermLabel.textColor = theme.success
            sshFixPermBtn.isHidden = true
        } else {
            sshPermLabel.stringValue = "⚠ 权限 \(permStr) 过宽，OpenSSH 将拒绝连接"
            sshPermLabel.textColor = theme.warning
            sshFixPermBtn.isHidden = false
        }
    }

    private func updateProtocolControls() {
        let k = ServerProtocolKind(rawValue: kindPopUp.titleOfSelectedItem ?? "") ?? .webdav
        tlsCheck.isHidden = (k != .webdav)
        let isSFTP = (k == .sftp)
        sshKeyLabel.isHidden = !isSFTP
        sshKeyPopUp.isHidden = !isSFTP
        sshPermLabel.isHidden = !isSFTP
        sshFixPermBtn.isHidden = !isSFTP || (selectedSSHKeyPath == nil) || (sshCandidates.first(where: { $0.path == selectedSSHKeyPath })?.isPermissionsSecure ?? true)
        if isSFTP {
            updateSSHPermissionBadge()
        }
    }

    @objc private func pickSaved() {
        let idx = savedPopUp.indexOfSelectedItem - 1
        guard idx >= 0, let cfg = savedServers[safe: idx] else {
            editingServerID = nil
            deleteServerBtn.isEnabled = false
            return
        }
        editingServerID = cfg.id
        deleteServerBtn.isEnabled = true
        nameField.stringValue = cfg.name
        kindPopUp.selectItem(withTitle: cfg.kind.rawValue)
        hostField.stringValue = cfg.host
        portField.stringValue = "\(cfg.port)"
        userField.stringValue = cfg.username
        pathField.stringValue = cfg.basePath
        tlsCheck.isChecked = cfg.useTLS
        passField.stringValue = KeychainHelper.loadPassword(account: cfg.id.uuidString) ?? ""
        reloadSSHKeys(selecting: cfg.sshIdentityFile)
        updateProtocolControls()
    }

    @objc private func deleteSaved() {
        guard let id = editingServerID else { return }
        AppState.shared.deleteServer(id: id)
        editingServerID = nil
        nameField.stringValue = ""
        hostField.stringValue = ""
        userField.stringValue = ""
        passField.stringValue = ""
        pathField.stringValue = "/"
        reloadSaved()
    }

    @objc private func kindChanged() {
        let k = ServerProtocolKind(rawValue: kindPopUp.titleOfSelectedItem ?? "") ?? .webdav
        portField.stringValue = "\(k.defaultPort)"
        updateProtocolControls()
    }

    @objc private func sshKeyChanged() {
        let idx = sshKeyPopUp.indexOfSelectedItem
        if idx == sshKeyPopUp.items.count - 1 {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.showsHiddenFiles = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
            if panel.runModal() == .OK, let url = panel.url {
                reloadSSHKeys(selecting: url.path)
            } else {
                reloadSSHKeys(selecting: selectedSSHKeyPath)
            }
            return
        }
        let candIdx = idx - 1
        selectedSSHKeyPath = (candIdx >= 0) ? sshCandidates[safe: candIdx]?.path : nil
        updateSSHPermissionBadge()
    }

    @objc private func fixSSHPermissions() {
        guard let path = selectedSSHKeyPath else { return }
        switch NetworkService.fixSSHKeyPermissions(path: path) {
        case .success:
            reloadSSHKeys(selecting: path)
        case .failure(let err):
            sshPermLabel.stringValue = err.message
            sshPermLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }

    @objc private func connect() {
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        let kind = ServerProtocolKind(rawValue: kindPopUp.titleOfSelectedItem ?? "") ?? .webdav
        let port = Int(portField.stringValue) ?? kind.defaultPort
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = ServerConnectionConfig(
            id: editingServerID ?? UUID(),
            name: name.isEmpty ? host : name,
            kind: kind,
            host: host,
            port: port,
            username: userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            basePath: pathField.stringValue.isEmpty ? "/" : pathField.stringValue,
            useTLS: tlsCheck.isChecked,
            sshIdentityFile: kind == .sftp ? selectedSSHKeyPath : nil
        )
        let pwd = passField.stringValue.isEmpty ? nil : passField.stringValue
        AppState.shared.saveServer(cfg, password: pwd)
        onConnect?(cfg, pwd)
        window?.close()
    }
}
