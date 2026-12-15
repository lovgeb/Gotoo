import CoreSpotlight
import Foundation
import GotooAI
import UniformTypeIdentifiers

/// 系统生态集成桥：
/// 1. 导出 Gotoo 活动工作区上下文供 MCP Agent 只读感知；
/// 2. 监听外部 MCP Agent 投递的待审计划目录并唤起 Ghost-Diff；
/// 3. 将工作区与高质量索引摘要同步至 macOS CoreSpotlight。
@MainActor
public final class SystemIntegrationService {

    public static let shared = SystemIntegrationService()

    private let plansWatcher = DirectoryWatcher()
    private var publishDebounceWork: DispatchWorkItem?
    public var onIncomingExternalPlan: ((AIActionPlan) -> Void)?

    private init() {}

    public func publishWorkspaceContext(
        activeDirectory: URL?,
        selection: [FileEntry],
        stash: [FileEntry],
        openDirectories: [URL]
    ) {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            updatedAt: Date(),
            activeDirectory: activeDirectory?.path ?? "",
            selectedPaths: selection.map { $0.url.path },
            stashPaths: stash.map { $0.url.path },
            openDirectories: openDirectories.map(\.path)
        )
        publishDebounceWork?.cancel()
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .utility).async {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted]
                enc.dateEncodingStrategy = .iso8601
                if let data = try? enc.encode(snap) {
                    try? FileManager.default.createDirectory(
                        at: MCPServerBridge.defaultSupportDirectory,
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: MCPServerBridge.defaultContextURL, options: .atomic)
                }
            }
        }
        publishDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    public func startWatchingPendingMCPPlans() {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        plansWatcher.onChange = { [weak self] in
            self?.consumePendingPlans()
        }
        plansWatcher.watch(url: dir)
        consumePendingPlans()
    }

    public func consumePendingPlans() {
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var sawIncompleteRecentFile = false
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: file),
                let plan = try? decoder.decode(AIActionPlan.self, from: data)
            {
                try? fm.removeItem(at: file)
                onIncomingExternalPlan?(plan)
            } else {
                // 若文件在 2 秒内刚修改，可能外部进程仍在写入，延迟重试而不直接误删
                let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(mod) < 2.0 {
                    sawIncompleteRecentFile = true
                } else {
                    try? fm.removeItem(at: file)
                }
            }
        }
        if sawIncompleteRecentFile {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.consumePendingPlans()
            }
        }
    }

    public func indexWorkspacesInSpotlight(_ workspaces: [SavedWorkspace]) {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let items: [CSSearchableItem] = workspaces.map { ws in
            let attrs = CSSearchableItemAttributeSet(contentType: UTType.folder)
            attrs.title = "Gotoo 工作区 · \(ws.name)"
            attrs.contentDescription = "包含 \(ws.tabs.count) 个标签页的 Gotoo 多窗格工作区"
            attrs.keywords = ["Gotoo", "Workspace", ws.name]
            return CSSearchableItem(
                uniqueIdentifier: "gotoo-workspace-\(ws.id.uuidString)",
                domainIdentifier: "com.gotoo.workspaces",
                attributeSet: attrs
            )
        }
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }

    public static func mcpConfigSnippetJSON() -> String {
        let exePath = Bundle.main.executablePath ?? "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
        let obj: [String: Any] = [
            "mcpServers": [
                "gotoo": [
                    "command": exePath,
                    "args": ["--mcp-stdio"],
                ]
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
            let str = String(data: data, encoding: .utf8)
        {
            return str
        }
        return "{}"
    }
}
