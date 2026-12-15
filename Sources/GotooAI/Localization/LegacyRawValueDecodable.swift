import Foundation

/// Protocol for persisted `String, Codable` enums whose canonical `rawValue` is a stable ASCII key
/// while remaining 100% backward-compatible with legacy Simplified Chinese `rawValue` strings
/// written by earlier releases (e.g. commit `3aad5ce`).
public protocol LegacyRawValueDecodable: RawRepresentable, Codable, Sendable where RawValue == String {
    static var legacyRawValues: [String: Self] { get }
}

extension LegacyRawValueDecodable {
    /// Initializes an enum case from either its canonical ASCII `rawValue` or a legacy persisted string.
    public init?(persistedValue: String) {
        if let canonical = Self(rawValue: persistedValue) {
            self = canonical
            return
        }
        if let legacy = Self.legacyRawValues[persistedValue] {
            self = legacy
            return
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(persistedValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Cannot initialize \(Self.self) from invalid String value \(raw)"
            )
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
