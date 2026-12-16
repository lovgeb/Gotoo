import Foundation

/// Executes blocking OS and POSIX socket calls on a dedicated concurrent GCD queue
/// outside the Swift Concurrency cooperative thread pool.
public enum BlockingIOExecutor {
    private static let queue = DispatchQueue(
        label: "com.gotoo.blocking-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func run<T: Sendable>(
        qos: DispatchQoS = .userInitiated,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            queue.async(qos: qos) {
                let result = work()
                continuation.resume(returning: result)
            }
        }
    }

    public static func runThrowing<T: Sendable>(
        qos: DispatchQoS = .userInitiated,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: qos) {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
