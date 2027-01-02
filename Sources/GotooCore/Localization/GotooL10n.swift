import Foundation

/// Thread-safe (`Sendable`) native String Catalog lookup helper for `GotooCore`.
public enum GotooL10n: Sendable {
    public static func text(
        _ key: StaticString,
        defaultValue: String.LocalizationValue,
        comment: StaticString = ""
    ) -> String {
        String(localized: key, defaultValue: defaultValue, bundle: .module, comment: comment)
    }

    public static func format(
        _ key: StaticString,
        defaultValue: String.LocalizationValue,
        comment: StaticString = "",
        _ args: CVarArg...
    ) -> String {
        String(format: text(key, defaultValue: defaultValue, comment: comment), arguments: args)
    }

    private struct XCStringsCatalog: Decodable {
        struct Entry: Decodable {
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            let stringUnit: StringUnit?
        }

        struct StringUnit: Decodable {
            let value: String?
        }

        let strings: [String: Entry]
    }

    private static let xcstringsTable: [String: [String: String]] = loadXCStringsTable()

    private static func loadXCStringsTable() -> [String: [String: String]] {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
            let data = try? Data(contentsOf: url),
            let catalog = try? JSONDecoder().decode(XCStringsCatalog.self, from: data)
        else {
            return [:]
        }
        var tablesByLocale: [String: [String: String]] = [:]
        for (key, entry) in catalog.strings {
            guard let localizations = entry.localizations else { continue }
            for (locale, localization) in localizations {
                if let value = localization.stringUnit?.value {
                    tablesByLocale[locale, default: [:]][key] = value
                }
            }
        }
        return tablesByLocale
    }

    /// Resolves a localization key against a specific language `.lproj` bundle (e.g. `"en"` or `"zh-Hans"`).
    public static func text(_ key: String, localeIdentifier: String) -> String {
        if let path = Bundle.module.path(forResource: localeIdentifier, ofType: "lproj"),
            let langBundle = Bundle(path: path)
        {
            return langBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        }
        if let value = xcstringsTable[localeIdentifier]?[key] {
            return value
        }
        return Bundle.module.localizedString(forKey: key, value: nil, table: "Localizable")
    }

    /// Resolves and formats a localization key against a specific language `.lproj` bundle (e.g. `"en"` or `"zh-Hans"`).
    public static func format(
        _ key: String,
        localeIdentifier: String,
        _ args: CVarArg...
    ) -> String {
        String(format: text(key, localeIdentifier: localeIdentifier), arguments: args)
    }

    /// Normalizes a BCP-47 locale identifier into Gotoo's supported app locales (`"en"` or `"zh-Hans"`).
    public static func normalizeLocaleIdentifier(_ raw: String?) -> String {
        guard let raw else { return "en" }
        let cleaned =
            raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !cleaned.isEmpty else { return "en" }
        if cleaned == "zh" || cleaned.hasPrefix("zh-") {
            return "zh-Hans"
        }
        return "en"
    }

    /// Resolves the active app locale identifier (`"en"` or `"zh-Hans"`) from preferred language tags.
    public static func resolvedAppLocaleIdentifier() -> String {
        resolvedAppLocaleIdentifier(preferredLanguages: Bundle.module.preferredLocalizations)
    }

    /// Resolves the active app locale identifier (`"en"` or `"zh-Hans"`) from preferred language tags.
    public static func resolvedAppLocaleIdentifier(
        preferredLanguages: [String]
    ) -> String {
        for tag in preferredLanguages {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return normalizeLocaleIdentifier(trimmed)
            }
        }
        for tag in Locale.preferredLanguages {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return normalizeLocaleIdentifier(trimmed)
            }
        }
        return "en"
    }

    /// Current resolved app locale identifier (`"en"` or `"zh-Hans"`).
    public static var currentLocaleIdentifier: String {
        resolvedAppLocaleIdentifier()
    }
}
