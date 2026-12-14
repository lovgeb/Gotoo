import Foundation
import Testing
@testable import GotooCore

@Suite("LockedDataBuffer Tests")
struct LockedDataBufferTests {

    @Test("Starts empty and accumulates appended chunks in order")
    func sequentialAppendAndSnapshot() {
        let buffer = LockedDataBuffer()
        #expect(buffer.snapshot().isEmpty)

        buffer.append(Data("hello ".utf8))
        let firstSnapshot = buffer.snapshot()
        #expect(firstSnapshot == Data("hello ".utf8))

        buffer.append(Data("world".utf8))
        #expect(buffer.snapshot() == Data("hello world".utf8))
        #expect(firstSnapshot == Data("hello ".utf8))
    }

    @Test("Ignores empty chunks without altering accumulated data")
    func ignoresEmptyChunks() {
        let buffer = LockedDataBuffer()
        buffer.append(Data())
        #expect(buffer.snapshot().isEmpty)

        let payload = Data([0x01, 0x02, 0x03])
        buffer.append(payload)
        buffer.append(Data())
        #expect(buffer.snapshot() == payload)
    }

    @Test("finishOnce is idempotent sequentially")
    func finishOnceIdempotentSequentially() {
        let buffer = LockedDataBuffer()
        #expect(buffer.finishOnce() == true)
        #expect(buffer.finishOnce() == false)
        #expect(buffer.finishOnce() == false)
    }

    @Test("finishOnce returns true exactly once under concurrent calls")
    func finishOnceIdempotentConcurrently() async {
        let buffer = LockedDataBuffer()
        let trueCount = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    buffer.finishOnce()
                }
            }
            var count = 0
            for await didFinish in group where didFinish {
                count += 1
            }
            return count
        }
        #expect(trueCount == 1)
        #expect(buffer.finishOnce() == false)
    }

    @Test("Concurrent append preserves all written bytes")
    func concurrentAppendPreservesAllBytes() async {
        let buffer = LockedDataBuffer()
        let taskCount = 32
        let writesPerTask = 25

        await withTaskGroup(of: Void.self) { group in
            for taskIndex in 0..<taskCount {
                group.addTask {
                    let payload = Data([UInt8(taskIndex)])
                    for _ in 0..<writesPerTask {
                        buffer.append(payload)
                        buffer.append(Data())
                    }
                }
            }
        }

        let result = buffer.snapshot()
        #expect(result.count == taskCount * writesPerTask)

        var byteCounts: [UInt8: Int] = [:]
        for byte in result {
            byteCounts[byte, default: 0] += 1
        }
        for taskIndex in 0..<taskCount {
            #expect(byteCounts[UInt8(taskIndex)] == writesPerTask)
        }
    }

    @Test("Concurrent append via DispatchQueue.concurrentPerform preserves all chunks")
    func dispatchQueueConcurrentAppend() {
        let buffer = LockedDataBuffer()
        let iterations = 64
        let chunkSize = 16

        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            let byte = UInt8(index & 0xFF)
            buffer.append(Data(repeating: byte, count: chunkSize))
        }

        let result = buffer.snapshot()
        #expect(result.count == iterations * chunkSize)

        var byteCounts: [UInt8: Int] = [:]
        for byte in result {
            byteCounts[byte, default: 0] += 1
        }
        for index in 0..<iterations {
            #expect(byteCounts[UInt8(index & 0xFF)] == chunkSize)
        }
    }
}
