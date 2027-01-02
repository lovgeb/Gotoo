import Foundation
import os

/// How a saved server connection overrides global transfer timestamp and permission settings.
public enum ServerTransferMetadataOverrideMode: String, CaseIterable, Codable, Hashable, Sendable {
    case inherit
    case custom

    public var localizedTitle: String {
        switch self {
        case .inherit:
            return GotooL10n.text("enum.serverMetadataMode.inherit", defaultValue: "Inherit Global Policy")
        case .custom:
            return GotooL10n.text("enum.serverMetadataMode.custom", defaultValue: "Custom Override")
        }
    }
}

/// Transfer metadata preservation policy and optional default upload POSIX modes.
public struct TransferMetadataPolicy: Codable, Hashable, Sendable {
    public var preserveTimestamps: Bool
    public var preservePermissions: Bool
    public var defaultUploadFileMode: String?
    public var defaultUploadFolderMode: String?

    public static let `default` = TransferMetadataPolicy()

    public init(
        preserveTimestamps: Bool = true,
        preservePermissions: Bool = true,
        defaultUploadFileMode: String? = nil,
        defaultUploadFolderMode: String? = nil
    ) {
        self.preserveTimestamps = preserveTimestamps
        self.preservePermissions = preservePermissions
        self.defaultUploadFileMode = Self.normalizeOctalMode(defaultUploadFileMode)
        self.defaultUploadFolderMode = Self.normalizeOctalMode(defaultUploadFolderMode)
    }

    private enum CodingKeys: String, CodingKey {
        case preserveTimestamps
        case preservePermissions
        case defaultUploadFileMode
        case defaultUploadFolderMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preserveTimestamps = try c.decodeIfPresent(Bool.self, forKey: .preserveTimestamps) ?? true
        preservePermissions = try c.decodeIfPresent(Bool.self, forKey: .preservePermissions) ?? true
        defaultUploadFileMode = Self.normalizeOctalMode(try c.decodeIfPresent(String.self, forKey: .defaultUploadFileMode))
        defaultUploadFolderMode = Self.normalizeOctalMode(try c.decodeIfPresent(String.self, forKey: .defaultUploadFolderMode))
    }

    /// Parses a 3- or 4-digit POSIX octal mode string (e.g. `"644"`, `"0644"`, `"0755"`, `"4755"`) in `0000...07777`.
    public static func parseOctalMode(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...4).contains(trimmed.count) else { return nil }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x37 }) else {
            return nil
        }
        guard let parsed = Int(trimmed, radix: 8), (0...0o7777).contains(parsed) else {
            return nil
        }
        return parsed
    }

    /// Normalizes a valid POSIX octal mode string to canonical 4-digit octal form (e.g. `"0644"`).
    public static func normalizeOctalMode(_ raw: String?) -> String? {
        guard let mode = parseOctalMode(raw) else { return nil }
        return String(format: "%04o", mode)
    }

    /// Returns `true` when input is either empty/whitespace (meaning unset) or a valid POSIX octal mode.
    public static func isValidOptionalOctalInput(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || parseOctalMode(trimmed) != nil
    }

    public var parsedUploadFileMode: Int? {
        Self.parseOctalMode(defaultUploadFileMode)
    }

    public var parsedUploadFolderMode: Int? {
        Self.parseOctalMode(defaultUploadFolderMode)
    }

    public var shouldPassSFTPPreserveFlag: Bool {
        preserveTimestamps || preservePermissions
    }

    public var hasCustomUploadModes: Bool {
        parsedUploadFileMode != nil || parsedUploadFolderMode != nil
    }

    private static let globalState = LockedGlobalTransferMetadataPolicy()

    public static func configureGlobal(_ policy: TransferMetadataPolicy) {
        globalState.update(policy)
    }

    public static func currentGlobal() -> TransferMetadataPolicy {
        globalState.snapshot()
    }

    public static func resolve(
        for config: ServerConnectionConfig?,
        global: TransferMetadataPolicy? = nil
    ) -> TransferMetadataPolicy {
        let base = global ?? currentGlobal()
        guard let config else { return base }
        return config.effectiveTransferMetadataPolicy(global: base)
    }
}

private final class LockedGlobalTransferMetadataPolicy: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: TransferMetadataPolicy.default)

    func update(_ policy: TransferMetadataPolicy) {
        state.withLock { $0 = policy }
    }

    func snapshot() -> TransferMetadataPolicy {
        state.withLock { $0 }
    }
}
