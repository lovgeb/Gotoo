import Darwin
import Foundation

/// Stateless POSIX extended attribute (`xattr`) helper shared by `GotooAI` and `GotooCore`.
public enum POSIXExtendedAttributes {
    /// Captures the immediate `errno` returned by a failed `setxattr` or `removexattr` call.
    public struct Failure: Error, Equatable, Sendable, CustomStringConvertible {
        public let code: Int32

        public init(code: Int32) {
            self.code = code
        }

        public var description: String {
            String(cString: strerror(code))
        }
    }

    /// Default upper bound (1 MiB) on the raw NUL-delimited buffer allocated by `list(atPath:options:maxBytes:)`.
    public static let defaultMaxListBytes: Int = 1024 * 1024

    /// Lists all extended attribute names on a path using a two-pass `listxattr` query.
    ///
    /// Uses `XATTR_NOFOLLOW` by default so symbolic links are inspected directly without following targets.
    /// Retries up to 3 times if the attribute list grows concurrently between passes (`ERANGE`).
    /// Returns an empty array if no attributes exist, the attribute list exceeds `maxBytes`, or the path cannot be queried.
    public static func list(
        atPath path: String,
        options: Int32 = XATTR_NOFOLLOW,
        maxBytes: Int = defaultMaxListBytes
    ) -> [String] {
        guard maxBytes > 0 else { return [] }
        for _ in 0..<3 {
            let len = listxattr(path, nil, 0, options)
            guard len >= 0 else { return [] }
            if len == 0 {
                return []
            }
            guard len <= maxBytes else { return [] }
            var buf = [CChar](repeating: 0, count: len)
            let readLen = buf.withUnsafeMutableBufferPointer { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return listxattr(path, base, len, options)
            }
            if readLen >= 0 {
                return parseAttributeNameList(buf.prefix(readLen))
            }
            guard errno == ERANGE else { return [] }
        }
        return []
    }

    private static func parseAttributeNameList(_ buffer: ArraySlice<CChar>) -> [String] {
        var names: [String] = []
        var currentBytes: [UInt8] = []
        currentBytes.reserveCapacity(64)

        for ch in buffer {
            if ch == 0 {
                if !currentBytes.isEmpty {
                    names.append(String(decoding: currentBytes, as: UTF8.self))
                    currentBytes.removeAll(keepingCapacity: true)
                }
            } else {
                currentBytes.append(UInt8(bitPattern: ch))
            }
        }
        if !currentBytes.isEmpty {
            names.append(String(decoding: currentBytes, as: UTF8.self))
        }
        return names
    }

    /// Queries the byte length of an extended attribute, returning a negative value if absent or inaccessible.
    public static func size(
        named name: String,
        atPath path: String,
        options: Int32 = XATTR_NOFOLLOW
    ) -> Int {
        getxattr(path, name, nil, 0, 0, options)
    }

    /// Reads an extended attribute value using a two-pass `getxattr` query.
    ///
    /// Returns `nil` if the attribute does not exist, exceeds `maxBytes`, or cannot be read, or `Data()` for zero-byte attributes.
    /// Retries up to 3 times if the attribute grows concurrently between passes (`ERANGE`).
    public static func read(
        named name: String,
        atPath path: String,
        options: Int32 = XATTR_NOFOLLOW,
        maxBytes: Int? = nil
    ) -> Data? {
        if let maxBytes, maxBytes < 0 {
            return nil
        }
        for _ in 0..<3 {
            let len = getxattr(path, name, nil, 0, 0, options)
            guard len >= 0 else { return nil }
            if len == 0 {
                return Data()
            }
            if let maxBytes, len > maxBytes {
                return nil
            }
            var buf = Data(count: len)
            let readLen = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return getxattr(path, name, base, len, 0, options)
            }
            if readLen >= 0 {
                return buf.prefix(readLen)
            }
            guard errno == ERANGE else { return nil }
        }
        return nil
    }

    /// Writes raw bytes to an extended attribute, capturing `errno` immediately on failure.
    public static func write(
        _ data: Data,
        named name: String,
        atPath path: String,
        options: Int32 = XATTR_NOFOLLOW
    ) -> Result<Void, Failure> {
        let rc: Int32 = data.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                return setxattr(path, name, base, ptr.count, 0, options)
            }
            var emptyByte: UInt8 = 0
            return setxattr(path, name, &emptyByte, 0, 0, options)
        }
        if rc == 0 {
            return .success(())
        }
        let code = errno
        return .failure(Failure(code: code))
    }

    /// Removes an extended attribute, capturing `errno` immediately on failure.
    ///
    /// When `ignoreMissing` is `true`, `ENOATTR` is treated as `.success(())`.
    public static func remove(
        named name: String,
        atPath path: String,
        ignoreMissing: Bool = true,
        options: Int32 = XATTR_NOFOLLOW
    ) -> Result<Void, Failure> {
        let rc = removexattr(path, name, options)
        if rc == 0 {
            return .success(())
        }
        let code = errno
        if ignoreMissing && code == ENOATTR {
            return .success(())
        }
        return .failure(Failure(code: code))
    }
}
