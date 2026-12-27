import Foundation
import GotooAI

/// Trigger source for a headless Synclet execution.
public enum SyncletTriggerSource: String, Sendable, Equatable {
    case manual
    case onLaunch
    case scheduledInterval
}

/// Result returned by a headless Synclet execution.
public struct SyncletRunResult: Sendable, Equatable {
    public let presetID: UUID
    public let presetName: String
    public let trigger: SyncletTriggerSource
    public let outcome: SyncletRunOutcome
    public let blockedRemoteDeletePaths: [String]
    public let errors: [String]
    public let didModifyFiles: Bool

    public init(
        presetID: UUID,
        presetName: String,
        trigger: SyncletTriggerSource,
        outcome: SyncletRunOutcome,
        blockedRemoteDeletePaths: [String] = [],
        errors: [String] = [],
        didModifyFiles: Bool = false
    ) {
        self.presetID = presetID
        self.presetName = presetName
        self.trigger = trigger
        self.outcome = outcome
        self.blockedRemoteDeletePaths = blockedRemoteDeletePaths
        self.errors = errors
        self.didModifyFiles = didModifyFiles
    }
}

/// Headless Synclet runner and in-app scheduler.
/// Enforces single-flight execution per preset ID, blocks unattended remote permanent deletions unless explicitly opted in,
/// and cancels active runs cleanly on user request or app termination.
@MainActor
public final class SyncletService {
    public typealias EndpointResolver = @MainActor (SyncEndpointReference) -> (any SyncEndpoint)?
    public typealias ScanOperation =
        @Sendable (
            any SyncEndpoint,
            any SyncEndpoint,
            FolderSyncOptions,
            @escaping @Sendable () -> Bool
        ) async throws -> FolderSyncPlan
    public typealias ExecuteOperation =
        @Sendable (
            FolderSyncPlan,
            any SyncEndpoint,
            any SyncEndpoint,
            TransactionJournal?,
            @escaping @Sendable () -> Bool,
            (@Sendable (FolderSyncProgress) -> Void)?
        ) async -> FolderSyncExecutionResult

    private struct ActiveRun {
        let cancelToken: ToolOperationCancelToken
        let startedAt: Date
        var progressText: String?
        var task: Task<SyncletRunResult, Never>?
    }

    public static let shared = SyncletService()

    public var presetFileURL: URL
    private var explicitAppState: AppState?
    public var appState: AppState {
        get { explicitAppState ?? .shared }
        set { explicitAppState = newValue }
    }
    public var transientServerResolver: ((UUID) -> ServerConnectionConfig?)?
    public var endpointResolver: EndpointResolver?
    public var scanOperation: ScanOperation
    public var executeOperation: ExecuteOperation
    public var nowProvider: () -> Date
    public var tickInterval: Duration
    public var onRunCompleted: (@MainActor (SyncPreset, SyncletRunResult) -> Void)?
    public var onStateChanged: (@MainActor () -> Void)?

    private var activeRuns: [UUID: ActiveRun] = [:]
    private var schedulerTask: Task<Void, Never>?
    private var hasEvaluatedLaunchSchedules = false
    private var lastScheduledTriggerAt: [UUID: Date] = [:]

    public var isSchedulerRunning: Bool {
        schedulerTask != nil
    }

    public var activePresetIDs: Set<UUID> {
        Set(activeRuns.keys)
    }

    public init(
        presetFileURL: URL = SyncPresetStore.defaultFileURL,
        appState: AppState? = nil,
        tickInterval: Duration = .seconds(30),
        nowProvider: @escaping () -> Date = { Date() },
        endpointResolver: EndpointResolver? = nil,
        scanOperation: @escaping ScanOperation = { left, right, options, isCancelled in
            try await FolderSyncService.scanPlan(left: left, right: right, options: options, isCancelled: isCancelled)
        },
        executeOperation: @escaping ExecuteOperation = { plan, left, right, journal, isCancelled, onProgress in
            await FolderSyncService.execute(
                plan: plan,
                left: left,
                right: right,
                journal: journal,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
        }
    ) {
        self.presetFileURL = presetFileURL
        self.explicitAppState = appState
        self.tickInterval = tickInterval
        self.nowProvider = nowProvider
        self.endpointResolver = endpointResolver
        self.scanOperation = scanOperation
        self.executeOperation = executeOperation
    }

    /// Returns all relative paths in `items` that would permanently delete files on a remote endpoint.
    public static func permanentRemoteDeletionPaths(
        in items: [FolderSyncItem],
        left: any SyncEndpoint,
        right: any SyncEndpoint
    ) -> [String] {
        var paths: [String] = []
        for item in items where item.isIncluded {
            switch item.action {
            case .trashLeft where left.deletionBehavior == .permanentDelete:
                paths.append(item.relativePath)
            case .trashRight where right.deletionBehavior == .permanentDelete:
                paths.append(item.relativePath)
            default:
                break
            }
        }
        return paths
    }

    public func isRunning(presetID: UUID) -> Bool {
        activeRuns[presetID] != nil
    }

    public func activeStatusText(for presetID: UUID) -> String? {
        guard let run = activeRuns[presetID] else { return nil }
        return run.progressText ?? GotooL10n.text("synclet.status.syncing", defaultValue: "Syncing…")
    }

    public func loadPresets() -> [SyncPreset] {
        SyncPresetStore.loadAll(from: presetFileURL)
    }

    @discardableResult
    public func setSchedulePaused(_ paused: Bool, presetID: UUID) -> SyncPreset? {
        let updated = SyncPresetStore.update(id: presetID, in: presetFileURL) { preset in
            preset.isSchedulePaused = paused
        }
        if updated != nil {
            notifyStateChanged()
        }
        return updated
    }

    @discardableResult
    public func toggleSchedulePaused(presetID: UUID) -> SyncPreset? {
        let updated = SyncPresetStore.update(id: presetID, in: presetFileURL) { preset in
            preset.isSchedulePaused.toggle()
        }
        if updated != nil {
            notifyStateChanged()
        }
        return updated
    }

    public func deletePreset(id: UUID) {
        cancelRun(presetID: id)
        lastScheduledTriggerAt.removeValue(forKey: id)
        SyncPresetStore.delete(id: id, from: presetFileURL)
        notifyStateChanged()
    }

    public func cancelRun(presetID: UUID) {
        guard let run = activeRuns[presetID] else { return }
        run.cancelToken.cancel()
        run.task?.cancel()
        notifyStateChanged()
    }

    public func cancelAllRuns() {
        for run in activeRuns.values {
            run.cancelToken.cancel()
            run.task?.cancel()
        }
        notifyStateChanged()
    }

    /// Starts the in-app scheduler. Triggers `.onLaunch` presets once and polls due `.interval` presets while open.
    public func startScheduler() {
        guard schedulerTask == nil else { return }
        let launchNow = nowProvider()
        if !hasEvaluatedLaunchSchedules {
            hasEvaluatedLaunchSchedules = true
            _ = evaluateScheduledSynclets(now: launchNow, isLaunch: true)
        }
        schedulerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    try await Task.sleep(for: self.tickInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                _ = self.evaluateScheduledSynclets(now: self.nowProvider(), isLaunch: false)
            }
        }
    }

    /// Stops the in-app scheduler and cancels all active Synclet runs cleanly.
    public func stopScheduler() {
        schedulerTask?.cancel()
        schedulerTask = nil
        cancelAllRuns()
    }

    /// Evaluates which saved presets are due at `now` and triggers them asynchronously.
    /// Returns the preset IDs that were evaluated as due and triggered (including skipped single-flight overlaps).
    @discardableResult
    public func evaluateScheduledSynclets(now: Date? = nil, isLaunch: Bool = false) -> [UUID] {
        let currentNow = now ?? nowProvider()
        let presets = loadPresets()
        var triggeredIDs: [UUID] = []

        for preset in presets where !preset.isSchedulePaused {
            switch preset.schedule {
            case .manual:
                continue
            case .onLaunch:
                guard isLaunch else { continue }
                lastScheduledTriggerAt[preset.id] = currentNow
                triggeredIDs.append(preset.id)
                _ = startRunTask(for: preset, trigger: .onLaunch)
            case .interval(let minutes):
                guard !isLaunch else {
                    if lastScheduledTriggerAt[preset.id] == nil {
                        lastScheduledTriggerAt[preset.id] = preset.lastRunOutcome?.timestamp ?? currentNow
                    }
                    continue
                }
                let intervalSeconds = TimeInterval(max(1, minutes) * 60)
                let referenceDate = lastScheduledTriggerAt[preset.id] ?? preset.lastRunOutcome?.timestamp
                let isDue: Bool
                if let referenceDate {
                    isDue = currentNow.timeIntervalSince(referenceDate) >= intervalSeconds
                } else {
                    isDue = true
                }
                guard isDue else { continue }
                lastScheduledTriggerAt[preset.id] = currentNow
                triggeredIDs.append(preset.id)
                _ = startRunTask(for: preset, trigger: .scheduledInterval)
            }
        }

        return triggeredIDs
    }

    /// Runs a saved Synclet by ID and awaits its result.
    @discardableResult
    public func runSynclet(id: UUID, trigger: SyncletTriggerSource = .manual) async -> SyncletRunResult? {
        guard let preset = loadPresets().first(where: { $0.id == id }) else {
            return nil
        }
        return await runSynclet(preset, trigger: trigger)
    }

    /// Runs a Synclet preset and awaits its result, enforcing single-flight execution per preset ID.
    @discardableResult
    public func runSynclet(_ preset: SyncPreset, trigger: SyncletTriggerSource = .manual) async -> SyncletRunResult {
        if activeRuns[preset.id] != nil {
            let summary = String(
                format: GotooL10n.text(
                    "synclet.outcome.skippedOverlap",
                    defaultValue: "Skipped \"%@\": previous run is still active"
                ),
                preset.name
            )
            let outcome = SyncletRunOutcome(
                status: .skipped,
                timestamp: nowProvider(),
                succeededCount: 0,
                failedCount: 0,
                summary: summary
            )
            let persisted = SyncPresetStore.updateOutcome(id: preset.id, outcome: outcome, in: presetFileURL) ?? preset
            let result = SyncletRunResult(
                presetID: preset.id,
                presetName: preset.name,
                trigger: trigger,
                outcome: outcome
            )
            notifyStateChanged()
            onRunCompleted?(persisted, result)
            return result
        }

        let task = startRunTask(for: preset, trigger: trigger)
        return await task.value
    }

    @discardableResult
    public func startRunTask(for preset: SyncPreset, trigger: SyncletTriggerSource) -> Task<SyncletRunResult, Never> {
        if activeRuns[preset.id] != nil {
            return Task { @MainActor [weak self] in
                guard let self else {
                    return SyncletRunResult(
                        presetID: preset.id,
                        presetName: preset.name,
                        trigger: trigger,
                        outcome: SyncletRunOutcome(
                            status: .skipped,
                            summary: GotooL10n.text("synclet.outcome.skippedGeneric", defaultValue: "Skipped overlapping run")
                        )
                    )
                }
                return await self.runSynclet(preset, trigger: trigger)
            }
        }

        let cancelToken = ToolOperationCancelToken()
        let startedAt = nowProvider()
        activeRuns[preset.id] = ActiveRun(
            cancelToken: cancelToken,
            startedAt: startedAt,
            progressText: GotooL10n.text("synclet.status.scanning", defaultValue: "Scanning…"),
            task: nil
        )
        notifyStateChanged()

        let task = Task { @MainActor [weak self] () -> SyncletRunResult in
            guard let self else {
                return SyncletRunResult(
                    presetID: preset.id,
                    presetName: preset.name,
                    trigger: trigger,
                    outcome: SyncletRunOutcome(
                        status: .cancelled,
                        summary: GotooL10n.text("synclet.outcome.cancelledGeneric", defaultValue: "Synclet cancelled")
                    )
                )
            }
            let result = await self.performHeadlessRun(preset: preset, trigger: trigger, cancelToken: cancelToken)
            self.activeRuns.removeValue(forKey: preset.id)
            let persisted = SyncPresetStore.updateOutcome(id: preset.id, outcome: result.outcome, in: self.presetFileURL) ?? preset
            self.notifyStateChanged()
            self.onRunCompleted?(persisted, result)
            return result
        }
        activeRuns[preset.id]?.task = task
        return task
    }

    private func resolveEndpoint(_ reference: SyncEndpointReference) -> (any SyncEndpoint)? {
        if let endpointResolver {
            return endpointResolver(reference)
        }
        return reference.resolveEndpoint(using: appState, transientServerResolver: transientServerResolver)
    }

    private func performHeadlessRun(
        preset: SyncPreset,
        trigger: SyncletTriggerSource,
        cancelToken: ToolOperationCancelToken
    ) async -> SyncletRunResult {
        guard let left = resolveEndpoint(preset.leftEndpoint),
            let right = resolveEndpoint(preset.rightEndpoint)
        else {
            let summary = String(
                format: GotooL10n.text(
                    "synclet.outcome.endpointUnavailable",
                    defaultValue: "Synclet \"%@\" failed: linked server or cloud account is unavailable"
                ),
                preset.name
            )
            return SyncletRunResult(
                presetID: preset.id,
                presetName: preset.name,
                trigger: trigger,
                outcome: SyncletRunOutcome(
                    status: .failed,
                    timestamp: nowProvider(),
                    succeededCount: 0,
                    failedCount: 1,
                    summary: summary
                ),
                errors: [summary]
            )
        }

        let plan: FolderSyncPlan
        do {
            plan = try await scanOperation(left, right, preset.syncOptions, cancelToken.isCancelledClosure)
        } catch is CancellationError {
            return makeCancelledResult(preset: preset, trigger: trigger, succeeded: 0)
        } catch {
            if cancelToken.isCancelled || Task.isCancelled {
                return makeCancelledResult(preset: preset, trigger: trigger, succeeded: 0)
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let summary = String(
                format: GotooL10n.text(
                    "synclet.outcome.scanFailed",
                    defaultValue: "Synclet \"%1$@\" scan failed: %2$@"
                ),
                preset.name,
                message
            )
            return SyncletRunResult(
                presetID: preset.id,
                presetName: preset.name,
                trigger: trigger,
                outcome: SyncletRunOutcome(
                    status: .failed,
                    timestamp: nowProvider(),
                    succeededCount: 0,
                    failedCount: 1,
                    summary: summary
                ),
                errors: [message]
            )
        }

        if cancelToken.isCancelled || Task.isCancelled {
            return makeCancelledResult(preset: preset, trigger: trigger, succeeded: 0)
        }

        let activeItems = plan.items.filter { $0.isIncluded && $0.action != .skip }
        if activeItems.isEmpty {
            let summary = String(
                format: GotooL10n.text(
                    "synclet.outcome.noChanges",
                    defaultValue: "Synclet \"%@\" up to date (no changes)"
                ),
                preset.name
            )
            return SyncletRunResult(
                presetID: preset.id,
                presetName: preset.name,
                trigger: trigger,
                outcome: SyncletRunOutcome(
                    status: .noChanges,
                    timestamp: nowProvider(),
                    succeededCount: 0,
                    failedCount: 0,
                    summary: summary
                )
            )
        }

        if !preset.allowUnattendedRemoteDelete {
            let blockedPaths = Self.permanentRemoteDeletionPaths(in: activeItems, left: left, right: right)
            if !blockedPaths.isEmpty {
                let summary = String(
                    format: GotooL10n.text(
                        "synclet.outcome.blockedRemoteDelete",
                        defaultValue: "Paused \"%1$@\": %2$d remote permanent deletion(s) require review in Folder Sync Studio"
                    ),
                    preset.name,
                    blockedPaths.count
                )
                return SyncletRunResult(
                    presetID: preset.id,
                    presetName: preset.name,
                    trigger: trigger,
                    outcome: SyncletRunOutcome(
                        status: .blockedRemoteDelete,
                        timestamp: nowProvider(),
                        succeededCount: 0,
                        failedCount: 0,
                        summary: summary
                    ),
                    blockedRemoteDeletePaths: blockedPaths
                )
            }
        }

        activeRuns[preset.id]?.progressText = String(
            format: GotooL10n.text("synclet.status.progress", defaultValue: "0/%d"),
            activeItems.count
        )
        notifyStateChanged()

        let presetID = preset.id
        let throttler = ToolOperationProgressThrottler(minInterval: 0.15)
        let journal = appState.aiCoordinator.journal
        let execResult = await executeOperation(
            plan,
            left,
            right,
            journal,
            cancelToken.isCancelledClosure,
            { [weak self] progress in
                let snapshot = ToolOperationProgress.determinate(
                    completed: Int64(progress.completedCount),
                    total: Int64(progress.totalCount),
                    message: "\(progress.completedCount)/\(progress.totalCount)"
                )
                throttler.emit(snapshot) { [weak self] opProgress in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeRuns[presetID] != nil else { return }
                        self.activeRuns[presetID]?.progressText = opProgress.message
                        self.notifyStateChanged()
                    }
                }
            }
        )

        if execResult.cancelled || cancelToken.isCancelled || Task.isCancelled {
            return makeCancelledResult(preset: preset, trigger: trigger, succeeded: execResult.succeeded)
        }

        if execResult.failed > 0 {
            let summary = String(
                format: GotooL10n.text(
                    "synclet.outcome.partialFailure",
                    defaultValue: "Synclet \"%1$@\": %2$d succeeded, %3$d failed"
                ),
                preset.name,
                execResult.succeeded,
                execResult.failed
            )
            return SyncletRunResult(
                presetID: preset.id,
                presetName: preset.name,
                trigger: trigger,
                outcome: SyncletRunOutcome(
                    status: .failed,
                    timestamp: nowProvider(),
                    succeededCount: execResult.succeeded,
                    failedCount: execResult.failed,
                    summary: summary
                ),
                errors: execResult.errors,
                didModifyFiles: execResult.succeeded > 0
            )
        }

        let summary = String(
            format: GotooL10n.text(
                "synclet.outcome.succeeded",
                defaultValue: "Synclet \"%1$@\" completed: %2$d item(s) synced"
            ),
            preset.name,
            execResult.succeeded
        )
        return SyncletRunResult(
            presetID: preset.id,
            presetName: preset.name,
            trigger: trigger,
            outcome: SyncletRunOutcome(
                status: .succeeded,
                timestamp: nowProvider(),
                succeededCount: execResult.succeeded,
                failedCount: 0,
                summary: summary
            ),
            didModifyFiles: execResult.succeeded > 0
        )
    }

    private func makeCancelledResult(
        preset: SyncPreset,
        trigger: SyncletTriggerSource,
        succeeded: Int
    ) -> SyncletRunResult {
        let summary = String(
            format: GotooL10n.text(
                "synclet.outcome.cancelled",
                defaultValue: "Synclet \"%1$@\" cancelled (%2$d completed)"
            ),
            preset.name,
            succeeded
        )
        return SyncletRunResult(
            presetID: preset.id,
            presetName: preset.name,
            trigger: trigger,
            outcome: SyncletRunOutcome(
                status: .cancelled,
                timestamp: nowProvider(),
                succeededCount: succeeded,
                failedCount: 0,
                summary: summary
            ),
            didModifyFiles: succeeded > 0
        )
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}
