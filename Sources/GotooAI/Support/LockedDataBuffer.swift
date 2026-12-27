import Foundation

package final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false

    package init() {}

    package func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }

    package func finishOnce() -> Bool {
        lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
    }

    package func snapshot() -> Data {
        lock.withLock { data }
    }
}
