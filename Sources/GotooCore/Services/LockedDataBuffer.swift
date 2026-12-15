import Foundation

internal final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }

    func finishOnce() -> Bool {
        lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
    }

    func snapshot() -> Data {
        lock.withLock { data }
    }
}
