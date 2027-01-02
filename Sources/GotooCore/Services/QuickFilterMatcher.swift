import Foundation

/// Evaluates inline quick filter queries supporting plain substring, `*`/`?` globs,
/// `/regex/` expressions, leading `!` inversion, and optional case sensitivity.
public struct QuickFilterMatcher: Sendable {
    public enum Mode: Equatable, Sendable {
        case inactive
        case substring(String)
        case glob(String)
        case regex(String)
        case invalidRegex(String)
    }

    public let rawQuery: String
    public let normalizedQuery: String
    public let mode: Mode
    public let isInverted: Bool
    public let caseSensitive: Bool
    private let compiledRegex: NSRegularExpression?

    public var isActive: Bool {
        mode != .inactive
    }

    public var isInvalid: Bool {
        if case .invalidRegex = mode {
            return true
        }
        return false
    }

    public init(query: String, caseSensitive: Bool = false) {
        self.rawQuery = query
        self.caseSensitive = caseSensitive
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.normalizedQuery = trimmed

        guard !trimmed.isEmpty else {
            self.isInverted = false
            self.mode = .inactive
            self.compiledRegex = nil
            return
        }

        var inverted = false
        var body = trimmed
        if body.hasPrefix("!") {
            inverted = true
            body = String(body.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                self.isInverted = false
                self.mode = .inactive
                self.compiledRegex = nil
                return
            }
        }

        self.isInverted = inverted

        if body.count >= 2 && body.hasPrefix("/") && body.hasSuffix("/") {
            let inner = String(body.dropFirst().dropLast())
            if inner.isEmpty {
                self.mode = .inactive
                self.compiledRegex = nil
                return
            }
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            if let regex = try? NSRegularExpression(pattern: inner, options: options) {
                self.mode = .regex(inner)
                self.compiledRegex = regex
            } else {
                self.mode = .invalidRegex(inner)
                self.compiledRegex = nil
            }
            return
        }

        if body.contains("*") || body.contains("?") {
            self.mode = .glob(body)
            self.compiledRegex = nil
            return
        }

        self.mode = .substring(body)
        self.compiledRegex = nil
    }

    public func matches(_ name: String) -> Bool {
        let baseMatch: Bool
        switch mode {
        case .inactive:
            return true
        case .invalidRegex:
            return false
        case .substring(let needle):
            baseMatch = caseSensitive ? name.contains(needle) : name.localizedCaseInsensitiveContains(needle)
        case .glob(let pattern):
            baseMatch = FileService.matchesGlob(name, pattern: pattern, caseSensitive: caseSensitive)
        case .regex:
            guard let compiledRegex else { return false }
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            baseMatch = compiledRegex.firstMatch(in: name, range: range) != nil
        }
        return isInverted ? !baseMatch : baseMatch
    }
}
