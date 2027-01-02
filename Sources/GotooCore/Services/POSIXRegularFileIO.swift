import Darwin
import Foundation
import os

internal enum POSIXRegularFileIO {

    enum ReadError: Error, Equatable, Sendable {
        case notFound
        case symlinkLoop
        case notRegularFile
        case exceedsMaxBytes
        case invalidRange
        case posix(Int32)
    }

    struct OpenedRegularFile {
        private let fd: Int32
        let fileSize: Int64

        fileprivate init(fd: Int32, fileSize: Int64) {
            self.fd = fd
            self.fileSize = fileSize
        }

        /// Reads up to `buffer.count` bytes starting at `offset` directly into `buffer`,
        /// retrying on `EINTR` and stopping early on EOF.
        func pread(
            at offset: Int64,
            into buffer: UnsafeMutableRawBufferPointer
        ) throws(ReadError) -> Int {
            guard offset >= 0, offset <= fileSize else {
                throw .invalidRange
            }
            if buffer.isEmpty || offset == fileSize {
                return 0
            }
            guard let base = buffer.baseAddress else {
                return 0
            }

            let targetCount = Int(min(Int64(buffer.count), fileSize - offset))
            guard targetCount > 0 else {
                return 0
            }

            var totalRead = 0
            while totalRead < targetCount {
                let currentOffset = off_t(offset + Int64(totalRead))
                let bytesRead = Darwin.pread(
                    fd,
                    base.advanced(by: totalRead),
                    targetCount - totalRead,
                    currentOffset
                )
                if bytesRead < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw .posix(err)
                }
                if bytesRead == 0 {
                    break
                }
                totalRead += bytesRead
            }
            return totalRead
        }
    }

    private static let openObserversLock = OSAllocatedUnfairLock<[UUID: @Sendable (URL) -> Void]>(initialState: [:])

    internal static func addOpenObserverForTesting(_ observer: @escaping @Sendable (URL) -> Void) -> UUID {
        let id = UUID()
        openObserversLock.withLock { $0[id] = observer }
        return id
    }

    internal static func removeOpenObserverForTesting(_ id: UUID) {
        _ = openObserversLock.withLock { $0.removeValue(forKey: id) }
    }

    private static func openRegularFileNoFollow(at targetURL: URL) throws(ReadError) -> (fd: Int32, fileSize: Int64) {
        let observers: [@Sendable (URL) -> Void]? = openObserversLock.withLock {
            $0.isEmpty ? nil : Array($0.values)
        }
        if let observers {
            for observer in observers {
                observer(targetURL)
            }
        }

        let fd = Darwin.open(targetURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                throw .notFound
            }
            if err == ELOOP {
                throw .symlinkLoop
            }
            throw .posix(err)
        }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw .posix(err)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            throw .notRegularFile
        }
        let fileSize = Int64(st.st_size)
        guard fileSize >= 0 else {
            _ = Darwin.close(fd)
            throw .invalidRange
        }
        return (fd, fileSize)
    }

    static func withOpenedRegularFileNoFollow<T>(
        at targetURL: URL,
        _ body: (OpenedRegularFile) throws -> T
    ) throws -> T {
        let (fd, fileSize) = try openRegularFileNoFollow(at: targetURL)
        defer { _ = Darwin.close(fd) }
        return try body(OpenedRegularFile(fd: fd, fileSize: fileSize))
    }

    static func readRangeNoFollow(
        at targetURL: URL,
        offset: Int64,
        length: Int
    ) throws(ReadError) -> (data: Data, fileSize: Int64) {
        guard offset >= 0, length >= 0 else {
            throw .invalidRange
        }

        let (fd, fileSize) = try openRegularFileNoFollow(at: targetURL)
        defer { _ = Darwin.close(fd) }

        guard offset <= fileSize else {
            throw .invalidRange
        }
        if length == 0 || offset == fileSize {
            return (Data(), fileSize)
        }

        let remaining = fileSize - offset
        let targetCount = Int(min(Int64(length), remaining))
        guard targetCount > 0 else {
            return (Data(), fileSize)
        }

        var buffer = [UInt8](repeating: 0, count: targetCount)
        var totalRead = 0
        while totalRead < targetCount {
            let currentOffset = off_t(offset + Int64(totalRead))
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.pread(fd, base.advanced(by: totalRead), targetCount - totalRead, currentOffset)
            }
            if bytesRead < 0 {
                let err = errno
                if err == EINTR { continue }
                throw .posix(err)
            }
            if bytesRead == 0 {
                break
            }
            totalRead += bytesRead
        }
        return (Data(buffer.prefix(totalRead)), fileSize)
    }

    static func readRegularFileNoFollow(
        at targetURL: URL,
        maxBytes: Int? = nil
    ) throws(ReadError) -> (data: Data, permissions: mode_t) {
        let fd = Darwin.open(targetURL.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                throw .notFound
            }
            if err == ELOOP {
                throw .symlinkLoop
            }
            throw .posix(err)
        }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw .posix(errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw .notRegularFile
        }
        if let maxBytes {
            guard st.st_size >= 0, st.st_size <= Int64(maxBytes) else {
                throw .exceedsMaxBytes
            }
        }

        var data = Data()
        if maxBytes != nil, st.st_size > 0 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.read(fd, base, rawBuffer.count)
            }
            if bytesRead < 0 {
                let err = errno
                if err == EINTR { continue }
                throw .posix(err)
            }
            if bytesRead == 0 {
                break
            }
            if let maxBytes, bytesRead > maxBytes - data.count {
                throw .exceedsMaxBytes
            }
            data.append(contentsOf: buffer.prefix(bytesRead))
        }
        return (data, mode_t(st.st_mode & 0o777))
    }

    static func atomicWriteRegularFile(
        data: Data,
        to targetURL: URL,
        permissions: mode_t,
        tempFilePrefix: String,
        beforeRename: (() throws -> Void)? = nil
    ) throws {
        let dirURL = targetURL.deletingLastPathComponent()
        let tempURL = dirURL.appendingPathComponent(
            "\(tempFilePrefix)\(UUID().uuidString)",
            isDirectory: false
        )
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var didClose = false
        var didRename = false
        defer {
            if !didClose {
                _ = Darwin.close(fd)
            }
            if !didRename {
                _ = Darwin.unlink(tempURL.path)
            }
        }

        guard Darwin.fchmod(fd, permissions) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
                }
                totalWritten += written
            }
        }

        _ = Darwin.fsync(fd)
        guard Darwin.close(fd) == 0 else {
            let err = errno
            didClose = true
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        didClose = true

        try beforeRename?()

        guard Darwin.rename(tempURL.path, targetURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        didRename = true
    }
}
