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
    /// Returns `nil` if the attribute does not exist or cannot be read, or `Data()` for zero-byte attributes.
    public static func read(
        named name: String,
        atPath path: String,
        options: Int32 = XATTR_NOFOLLOW
    ) -> Data? {
        let len = getxattr(path, name, nil, 0, 0, options)
        guard len >= 0 else { return nil }
        if len == 0 {
            return Data()
        }
        var buf = Data(count: len)
        let readLen = buf.withUnsafeMutableBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return getxattr(path, name, base, len, 0, options)
        }
        guard readLen >= 0 else { return nil }
        return buf.prefix(readLen)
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
