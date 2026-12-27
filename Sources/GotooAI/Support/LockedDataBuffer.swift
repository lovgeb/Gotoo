import Foundation
import os

package final class LockedDataBuffer: Sendable {
    private struct State: Sendable {
        var data = Data()
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    package init() {}

    package func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        state.withLock { $0.data.append(chunk) }
    }

    package func finishOnce() -> Bool {
        state.withLock { state in
            if state.finished { return false }
            state.finished = true
            return true
        }
    }

    package func snapshot() -> Data {
        state.withLock { $0.data }
    }
}
