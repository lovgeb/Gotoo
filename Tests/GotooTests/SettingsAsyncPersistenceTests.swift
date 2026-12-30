import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("SettingsAsyncPersistenceTests", .serialized)
struct SettingsAsyncPersistenceTests {

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        var count: Int {
            lock.withLock { value }
        }

        func increment() {
            lock.withLock { value += 1 }
        }
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("Interactive AppState settings mutations do not block MainActor while SettingsStore.ioQueue is held")
    func interactiveMutationsDoNotBlockWhileIOQueueIsHeld() throws {
        let dir = try makeTempDir("gotoo-settings-nonblocking")
        defer {
            DesignTokens.configureTextScale(1.0)
            DesignTokens.configureFonts(uiFontFamily: "", terminalFontFamily: "")
            try? FileManager.default.removeItem(at: dir)
        }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, initialSettings: UserSettings(), monitorVolumes: false)

        var themeEmits = 0
        var layoutEmits = 0
        let themeObs = state.observe(.theme) { themeEmits += 1 }
        let layoutObs = state.observe(.layout) { layoutEmits += 1 }
        defer {
            state.removeObserver(themeObs)
            state.removeObserver(layoutObs)
        }

        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        var released = false
        defer {
            if !released {
                releaseQueue.signal()
            }
            SettingsStore.flushPendingWrites()
        }

        SettingsStore.enqueueOnIOQueueForTesting {
            queueEntered.signal()
            _ = releaseQueue.wait(timeout: .now() + 5.0)
        }
        #expect(queueEntered.wait(timeout: .now() + 2.0) == .success)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            state.updateSettings { $0.hoverBarMenusEnabled = true }
            state.applyTheme(preset: .nordic, appearance: .dark)
            state.applyDensity(.compact)
            state.applyTextScale(1.4)
            state.applyMotionSpeed(.snappy)
            state.applyUIFontFamily("Helvetica Neue")
            state.applyTerminalFontFamily("Menlo")
            state.toggleShowHiddenFiles()
        }

        // All interactive mutations returned immediately while ioQueue remained blocked
        #expect(elapsed < .milliseconds(500))
        #expect(state.settings.hoverBarMenusEnabled == true)
        #expect(state.settings.themePreset == .nordic)
        #expect(state.settings.appearanceMode == .dark)
        #expect(state.settings.density == .compact)
        #expect(abs(state.settings.textScale - 1.4) < 0.001)
        #expect(abs(DesignTokens.activeTextScale - 1.4) < 0.001)
        #expect(state.settings.motionSpeed == .snappy)
        #expect(state.settings.uiFontFamily == "Helvetica Neue")
        #expect(state.settings.terminalFontFamily == "Menlo")
        #expect(state.settings.showHiddenFiles == true)
        #expect(themeEmits >= 4)
        #expect(layoutEmits >= 1)

        // Unblock ioQueue, flush synchronously, and verify persisted snapshot
        released = true
        releaseQueue.signal()
        #expect(state.flushPendingSettingsSaveSync() == true)

        let persisted = SettingsStore.load(from: settingsURL)
        #expect(persisted.hoverBarMenusEnabled == true)
        #expect(persisted.themePreset == .nordic)
        #expect(persisted.appearanceMode == .dark)
        #expect(persisted.density == .compact)
        #expect(abs(persisted.textScale - 1.4) < 0.001)
        #expect(persisted.motionSpeed == .snappy)
        #expect(persisted.uiFontFamily == "Helvetica Neue")
        #expect(persisted.terminalFontFamily == "Menlo")
        #expect(persisted.showHiddenFiles == true)
    }

    @MainActor
    @Test("Rapid AppState preference bursts collapse into a single persisted disk write after debounce")
    func rapidBurstCoalescesToSinglePersistedWriteAfterDebounce() async throws {
        let dir = try makeTempDir("gotoo-settings-burst")
        defer {
            SettingsStore.setWriteObserverForTesting(nil)
            DesignTokens.configureTextScale(1.0)
            try? FileManager.default.removeItem(at: dir)
        }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let targetKey = settingsURL.standardizedFileURL
        let writeCount = AtomicCounter()
        SettingsStore.setWriteObserverForTesting { url in
            if url.standardizedFileURL == targetKey {
                writeCount.increment()
            }
        }

        let state = AppState(settingsURL: settingsURL, initialSettings: UserSettings(), monitorVolumes: false)

        state.zoomInTextScale()
        state.zoomInTextScale()
        state.zoomInTextScale()
        state.applyTheme(preset: .ivory, appearance: .light)
        state.applyDensity(.spacious)
        state.toggleShowHiddenFiles()
        state.updateSettings { $0.hoverBarMenusEnabled = true }

        // Debounced: no synchronous write has occurred yet
        #expect(writeCount.count == 0)

        try await Task.sleep(for: .milliseconds(350))
        SettingsStore.flushPendingWrites()

        #expect(writeCount.count == 1)
        let persisted = SettingsStore.load(from: settingsURL)
        #expect(abs(persisted.textScale - 1.3) < 0.001)
        #expect(persisted.themePreset == .ivory)
        #expect(persisted.appearanceMode == .light)
        #expect(persisted.density == .spacious)
        #expect(persisted.showHiddenFiles == true)
        #expect(persisted.hoverBarMenusEnabled == true)
    }

    @Test("SettingsStore.saveAsync coalesces pending writes per destination URL")
    func settingsStoreSaveAsyncCoalescesPerDestinationURL() throws {
        let dir = try makeTempDir("gotoo-settings-coalesce")
        defer {
            SettingsStore.setWriteObserverForTesting(nil)
            try? FileManager.default.removeItem(at: dir)
        }

        let urlA = dir.appendingPathComponent("settings-a.json")
        let urlB = dir.appendingPathComponent("settings-b.json")
        let keyA = urlA.standardizedFileURL
        let keyB = urlB.standardizedFileURL
        let writesA = AtomicCounter()
        let writesB = AtomicCounter()
        SettingsStore.setWriteObserverForTesting { url in
            let key = url.standardizedFileURL
            if key == keyA {
                writesA.increment()
            } else if key == keyB {
                writesB.increment()
            }
        }

        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        var released = false
        defer {
            if !released {
                releaseQueue.signal()
            }
            SettingsStore.flushPendingWrites()
        }

        SettingsStore.enqueueOnIOQueueForTesting {
            queueEntered.signal()
            _ = releaseQueue.wait(timeout: .now() + 5.0)
        }
        #expect(queueEntered.wait(timeout: .now() + 2.0) == .success)

        for step in 1...5 {
            var snapshot = UserSettings()
            snapshot.textScale = 1.0 + Double(step) * 0.1
            SettingsStore.saveAsync(snapshot, to: urlA)
        }

        var bFirst = UserSettings()
        bFirst.density = .compact
        SettingsStore.saveAsync(bFirst, to: urlB)

        var bSecond = UserSettings()
        bSecond.density = .spacious
        SettingsStore.saveAsync(bSecond, to: urlB)

        released = true
        releaseQueue.signal()
        SettingsStore.flushPendingWrites()

        #expect(writesA.count == 1)
        #expect(writesB.count == 1)
        #expect(abs(SettingsStore.load(from: urlA).textScale - 1.5) < 0.001)
        #expect(SettingsStore.load(from: urlB).density == .spacious)
    }

    @MainActor
    @Test("AppDelegate.applicationWillTerminate flushes dirty settings synchronously within the debounce window")
    func terminationFlushPersistsDirtySettingsWithinDebounceWindow() async throws {
        let dir = try makeTempDir("gotoo-settings-termination")
        defer {
            SettingsStore.setWriteObserverForTesting(nil)
            DesignTokens.configureTextScale(1.0)
            try? FileManager.default.removeItem(at: dir)
        }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let targetKey = settingsURL.standardizedFileURL
        let writeCount = AtomicCounter()
        SettingsStore.setWriteObserverForTesting { url in
            if url.standardizedFileURL == targetKey {
                writeCount.increment()
            }
        }

        let state = AppState(settingsURL: settingsURL, initialSettings: UserSettings(), monitorVolumes: false)
        let delegate = AppDelegate(state: state)

        var replacement = UserSettings()
        replacement.textScale = 1.7
        replacement.themePreset = .abyssal
        replacement.showHiddenFiles = true
        state.replaceSettings(replacement)

        // Quit immediately before the 250ms debounce window elapses
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let persisted = SettingsStore.load(from: settingsURL)
        #expect(abs(persisted.textScale - 1.7) < 0.001)
        #expect(persisted.themePreset == .abyssal)
        #expect(persisted.showHiddenFiles == true)
        #expect(writeCount.count == 1)

        // Waiting past the original debounce window should not trigger a duplicate write
        try await Task.sleep(for: .milliseconds(320))
        SettingsStore.flushPendingWrites()
        #expect(writeCount.count == 1)

        // Window-scoped child AppState forwards flushPendingSettingsSaveSync() to its sharedParent
        let childState = AppState.makeWindowScoped(parent: state, initialTabs: [])
        defer { childState.detachFromSharedParent() }
        childState.applyDensity(.compact)
        #expect(childState.flushPendingSettingsSaveSync() == true)
        #expect(SettingsStore.load(from: settingsURL).density == .compact)
    }
}
