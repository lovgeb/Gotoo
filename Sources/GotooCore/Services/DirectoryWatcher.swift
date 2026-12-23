import Foundation

/// 基于 DispatchSourceFileSystemObject 的轻量目录变更监听，带防抖合并。
@MainActor
public final class DirectoryWatcher {

    private let state = FileSystemWatchRuntime()
    private let queue = DispatchQueue(label: "com.gotoo.directory-watcher", qos: .utility)
    private(set) var watchedURL: URL?

    public var isWatching: Bool { state.hasActiveSource }
    public var onChange: (() -> Void)?

    public init() {}

    deinit {
        state.cancelAndBumpGeneration()
    }

    public func watch(url: URL?) {
        if watchedURL?.standardizedFileURL.path == url?.standardizedFileURL.path, state.hasActiveSource {
            return
        }
        stop()
        guard let url, url.isFileURL else { return }

        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        watchedURL = url
        let targetURL = url
        let targetPath = url.standardizedFileURL.path
        let runtimeState = state
        let watcherQueue = queue
        let token = runtimeState.currentGeneration

        let src = FileSystemWatchRuntime.makeWatchSource(
            descriptor: descriptor,
            targetURL: targetURL,
            runtimeState: runtimeState,
            token: token,
            expectedWatchedPath: targetPath,
            queue: watcherQueue,
            debounceInterval: 0.18,
            rearmDelay: 0.25,
            onRearm: { [weak self] token in
                Task { @MainActor [weak self] in
                    guard let self,
                        self.state.matches(generation: token, watchedPath: targetPath),
                        self.watchedURL?.standardizedFileURL.path == targetPath
                    else { return }
                    self.stop()
                    self.watch(url: targetURL)
                }
            },
            onTrigger: { [weak self] token in
                Task { @MainActor [weak self] in
                    guard let self, self.state.currentGeneration == token else { return }
                    self.onChange?()
                }
            }
        )
        _ = runtimeState.installSource(src, watchedPath: targetPath)
        src.resume()
    }

    public func stop() {
        watchedURL = nil
        state.cancelAndBumpGeneration()
    }
}
