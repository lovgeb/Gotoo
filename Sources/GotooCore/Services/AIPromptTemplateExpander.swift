import AppKit
import Foundation

/// Expands context variables inside AI command templates (`$folder`, `$file`, `$files`,
/// `$name`, `$stash_items`, `{date}`, and `{clipboard}`) without shell-escaping.
public enum AIPromptTemplateExpander {
    public static let supportedVariablesSummary = "$folder, $file, $files, $name, $stash_items, {date}, {clipboard}"

    public static func expand(
        _ template: String,
        folder: URL,
        selection: [FileEntry],
        stash: [FileEntry],
        now: Date = Date(),
        clipboardText: String? = nil
    ) -> String {
        var expanded = QuickLaunchService.expandVariables(
            template,
            folder: folder,
            selection: selection,
            stash: stash,
            shellEscape: false
        )

        if expanded.contains("{date}") {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            expanded = expanded.replacingOccurrences(of: "{date}", with: formatter.string(from: now))
        }

        if expanded.contains("{clipboard}") {
            let resolvedClipboard = clipboardText ?? (NSPasteboard.general.string(forType: .string) ?? "")
            expanded = expanded.replacingOccurrences(of: "{clipboard}", with: resolvedClipboard)
        }

        return expanded
    }
}
