import Foundation

/// Thread-safe (`Sendable`) native String Catalog lookup helper for `GotooAI`.
public enum GotooAIL10n: Sendable {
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
}
