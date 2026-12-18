import Foundation

/// Shared main-actor query debouncer used by inline and compact popover search fields.
@MainActor
internal final class SearchQueryDebouncer {

    var interval: TimeInterval
    var onFire: ((String, SearchScope) -> Void)?
    private(set) var pending: (query: String, scope: SearchScope)?

    nonisolated(unsafe) private var workItem: DispatchWorkItem?

    init(
        interval: TimeInterval = AppState.isRunningUnitTests ? 0 : 0.25,
        onFire: ((String, SearchScope) -> Void)? = nil
    ) {
        self.interval = interval
        self.onFire = onFire
    }

    deinit {
        workItem?.cancel()
    }

    nonisolated func cancelWorkItem() {
        workItem?.cancel()
    }

    /// Schedules a debounced search dispatch, or fires immediately for empty queries or non-positive intervals.
    /// Returns `true` when dispatch was deferred, or `false` when dispatched immediately.
    @discardableResult
    func schedule(query: String, scope: SearchScope) -> Bool {
        cancel()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || interval <= 0 {
            onFire?(query, scope)
            return false
        }
        pending = (query: query, scope: scope)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.workItem = nil
                let pendingSearch = self.pending ?? (query: query, scope: scope)
                self.pending = nil
                self.onFire?(pendingSearch.query, pendingSearch.scope)
            }
        }
        workItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
        return true
    }

    func cancel() {
        workItem?.cancel()
        workItem = nil
        pending = nil
    }

    func flush() {
        guard let pendingSearch = pending else { return }
        cancel()
        onFire?(pendingSearch.query, pendingSearch.scope)
    }
}
