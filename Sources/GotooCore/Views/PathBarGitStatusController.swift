import AppKit

/// Shared internal controller managing asynchronous Git repository status loading,
/// popover presentation, and lifecycle teardown for path bar views.
@MainActor
final class PathBarGitStatusController {

    private struct RefreshKey: Equatable {
        let url: URL?
        let isEligible: Bool
    }

    let gitPopoverPresenter = GitStatusPopoverPresenter()

    var service: GitRepositoryStatusService = .shared {
        didSet {
            lastGitRefreshKey = nil
        }
    }

    private(set) var gitStatus: GitRepositoryStatus?
    var onStatusChange: (@MainActor (GitRepositoryStatus?, Bool) -> Void)?

    private var gitStatusTask: Task<Void, Never>?
    private var gitStatusToken: UInt64 = 0
    private var lastGitRefreshKey: RefreshKey?

    static func isLocalGitEligible(
        url: URL?,
        cloudAccountID: UUID? = nil,
        activeServerID: UUID? = nil,
        isExternalOrRemote: Bool = false,
        isReadOnlyArchive: Bool = false
    ) -> Bool {
        guard let url else { return false }
        return cloudAccountID == nil
            && activeServerID == nil
            && !isExternalOrRemote
            && !isReadOnlyArchive
            && url.isFileURL
            && CloudLocationURL.parse(url) == nil
            && RemoteLocationURL.parse(url) == nil
            && !ArchiveLocationURL.isArchiveURL(url)
    }

    @discardableResult
    func setGitStatus(_ status: GitRepositoryStatus?) -> Bool {
        let changed = gitStatus != status
        gitStatus = status
        if status == nil {
            gitPopoverPresenter.close()
        }
        onStatusChange?(status, changed)
        return changed
    }

    func refresh(
        url: URL?,
        cloudAccountID: UUID? = nil,
        activeServerID: UUID? = nil,
        isExternalOrRemote: Bool = false,
        isReadOnlyArchive: Bool = false,
        currentURLProvider: (@MainActor () -> URL?)? = nil
    ) {
        let isLocalEligible = Self.isLocalGitEligible(
            url: url,
            cloudAccountID: cloudAccountID,
            activeServerID: activeServerID,
            isExternalOrRemote: isExternalOrRemote,
            isReadOnlyArchive: isReadOnlyArchive
        )

        let refreshKey = RefreshKey(url: url, isEligible: isLocalEligible)
        guard lastGitRefreshKey != refreshKey else { return }
        lastGitRefreshKey = refreshKey

        gitStatusToken &+= 1
        gitStatusTask?.cancel()
        gitStatusTask = nil

        guard isLocalEligible, let url else {
            setGitStatus(nil)
            return
        }

        if let activeStatus = gitStatus,
            !GitRepositoryStatusService.isURL(url, insideRepositoryRoot: activeStatus.repositoryRoot)
        {
            setGitStatus(nil)
        }

        let token = gitStatusToken
        let targetURL = url
        let activeService = service
        gitStatusTask = Task { @MainActor [weak self] in
            let resolved = await activeService.status(for: targetURL)
            guard let self, !Task.isCancelled, self.gitStatusToken == token else {
                return
            }
            let currentURLMatches = currentURLProvider.map { $0() == targetURL } ?? (self.lastGitRefreshKey?.url == targetURL)
            guard currentURLMatches else { return }
            self.setGitStatus(resolved)
        }
    }

    func togglePopover(
        relativeTo anchor: NSView,
        preferredEdge: NSRectEdge,
        onOpenInTerminal: @escaping (URL) -> Void,
        onCopyBranchName: @escaping (String) -> Void,
        onSelectFile: ((URL) -> Void)? = nil
    ) {
        guard let status = gitStatus else { return }
        gitPopoverPresenter.toggle(
            status: status,
            relativeTo: anchor,
            preferredEdge: preferredEdge,
            onOpenInTerminal: onOpenInTerminal,
            onCopyBranchName: onCopyBranchName,
            onSelectFile: onSelectFile
        )
    }

    func closePopover() {
        gitPopoverPresenter.close()
    }

    func clear() {
        lastGitRefreshKey = nil
        gitStatusToken &+= 1
        gitStatusTask?.cancel()
        gitStatusTask = nil
        setGitStatus(nil)
    }

    func tearDown() {
        lastGitRefreshKey = nil
        gitStatusToken &+= 1
        gitStatusTask?.cancel()
        gitStatusTask = nil
        gitPopoverPresenter.close()
    }

    func waitForPendingStatusForTesting() async {
        await gitStatusTask?.value
    }
}
