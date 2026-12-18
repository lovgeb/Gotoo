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

    /// Resolves a localization key against a specific language `.lproj` bundle (e.g. `"en"` or `"zh-Hans"`).
    public static func text(_ key: String, localeIdentifier: String) -> String {
        if let path = Bundle.module.path(forResource: localeIdentifier, ofType: "lproj"),
            let langBundle = Bundle(path: path)
        {
            return langBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        }
        return Bundle.module.localizedString(forKey: key, value: nil, table: "Localizable")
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
