import AppKit
import CoreText
import Foundation

/// 系统已安装字体的轻量目录项。
public struct SystemFontOption: Equatable, Hashable, Sendable {
    public let familyName: String
    public let displayName: String
    public let secondaryName: String?
    public let isMonospace: Bool

    public var isSystemDefault: Bool { familyName.isEmpty }

    public init(familyName: String, displayName: String, secondaryName: String?, isMonospace: Bool) {
        self.familyName = familyName
        self.displayName = displayName
        self.secondaryName = secondaryName
        self.isMonospace = isMonospace
    }
}

/// 系统已安装字体枚举、过滤与字重解析服务。
@MainActor
public enum SystemFontCatalog {

    private static var cachedOptions: [SystemFontOption]?
    private static var registeredObserver = false

    private static let monospaceNameHints: [String] = [
        "mono", "code", "console", "term", "courier", "nerd", "fixed", "hack", "menlo", "monaco", "fira", "jetbrains",
    ]

    private static let excludedFaceKeywords: [String] = [
        "italic", "oblique", "condensed", "compressed", "narrow", "expanded", "extended",
    ]

    private static func ensureRegisteredFontsObserver() {
        guard !registeredObserver else { return }
        registeredObserver = true
        let name = NSNotification.Name(kCTFontManagerRegisteredFontsChangedNotification as String)
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in
                SystemFontCatalog.invalidateCache()
            }
        }
    }

    public static func invalidateCache() {
        cachedOptions = nil
    }

    /// 枚举当前系统已安装的公开字体族（过滤以 `.` 开头的私有系统字体族），按本地化名称排序。
    public static func installedFontOptions(forceRefresh: Bool = false) -> [SystemFontOption] {
        ensureRegisteredFontsObserver()
        if !forceRefresh, let cachedOptions {
            return cachedOptions
        }

        let fm = NSFontManager.shared
        var options: [SystemFontOption] = []
        options.reserveCapacity(300)

        for rawFamily in fm.availableFontFamilies {
            let family = rawFamily.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !family.isEmpty, !family.hasPrefix(".") else { continue }
            guard let members = fm.availableMembers(ofFontFamily: family), !members.isEmpty else { continue }

            let localized = fm.localizedName(forFamily: family, face: nil).trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = localized.isEmpty ? family : localized
            let secondaryName: String? = (displayName.caseInsensitiveCompare(family) == .orderedSame) ? nil : family
            let isMono = detectMonospace(family: family, members: members, fontManager: fm)

            options.append(
                SystemFontOption(
                    familyName: family,
                    displayName: displayName,
                    secondaryName: secondaryName,
                    isMonospace: isMono
                ))
        }

        options.sort { lhs, rhs in
            let cmp = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.familyName.localizedStandardCompare(rhs.familyName) == .orderedAscending
        }

        cachedOptions = options
        return options
    }

    public static func uiFontOptions(forceRefresh: Bool = false) -> [SystemFontOption] {
        let defaultOption = SystemFontOption(
            familyName: "",
            displayName: "跟随系统（默认）",
            secondaryName: nil,
            isMonospace: false
        )
        return [defaultOption] + installedFontOptions(forceRefresh: forceRefresh)
    }

    public static func terminalFontOptions(monospaceOnly: Bool, forceRefresh: Bool = false) -> [SystemFontOption] {
        let defaultOption = SystemFontOption(
            familyName: "",
            displayName: "系统默认等宽",
            secondaryName: nil,
            isMonospace: true
        )
        let installed = installedFontOptions(forceRefresh: forceRefresh)
        let filtered = monospaceOnly ? installed.filter(\.isMonospace) : installed
        return [defaultOption] + filtered
    }

    public static func filter(_ options: [SystemFontOption], query: String) -> [SystemFontOption] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return options }
        let lower = q.lowercased()
        let matchesDefaultKeyword = ["系统", "默认", "system", "default"].contains { $0.contains(lower) || lower.contains($0) }

        return options.filter { opt in
            if opt.isSystemDefault {
                return matchesDefaultKeyword || opt.displayName.lowercased().contains(lower)
            }
            if opt.displayName.lowercased().contains(lower) { return true }
            if opt.familyName.lowercased().contains(lower) { return true }
            if let secondary = opt.secondaryName?.lowercased(), secondary.contains(lower) { return true }
            return false
        }
    }

    public static func isFamilyInstalled(_ familyName: String) -> Bool {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return NSFontManager.shared.availableMembers(ofFontFamily: trimmed)?.isEmpty == false
    }

    public static func option(for familyName: String) -> SystemFontOption? {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return installedFontOptions().first {
            $0.familyName == trimmed || $0.familyName.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    public static func displayTitle(for familyName: String, isTerminal: Bool) -> String {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return isTerminal ? "系统默认等宽" : "跟随系统（默认）"
        }
        if let opt = option(for: trimmed) {
            return opt.displayName
        }
        return "\(trimmed)（未安装）"
    }

    /// 按字重与可选等宽数字特性解析字体；未设置或字体缺失时优雅回退至系统默认字体。
    public static func resolveFont(
        familyName: String,
        size: CGFloat,
        weight: NSFont.Weight,
        monospacedFallback: Bool = false,
        tabularDigits: Bool = false
    ) -> NSFont {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = NSFontManager.shared

        guard !trimmed.isEmpty,
            let members = fm.availableMembers(ofFontFamily: trimmed),
            !members.isEmpty
        else {
            return fallbackSystemFont(size: size, weight: weight, monospacedFallback: monospacedFallback, tabularDigits: tabularDigits)
        }

        let targetWeight = appKitWeight(from: weight)

        let normalMembers = members.filter { member in
            if let traitsRaw = member[3] as? UInt {
                let traits = NSFontTraitMask(rawValue: traitsRaw)
                if traits.contains(.italicFontMask) || traits.contains(.condensedFontMask) || traits.contains(.expandedFontMask) {
                    return false
                }
            }
            if let style = (member[1] as? String)?.lowercased() {
                if excludedFaceKeywords.contains(where: { style.contains($0) }) {
                    return false
                }
            }
            return true
        }

        let nonItalicMembers =
            normalMembers.isEmpty
            ? members.filter { member in
                if let traitsRaw = member[3] as? UInt, NSFontTraitMask(rawValue: traitsRaw).contains(.italicFontMask) {
                    return false
                }
                if let style = (member[1] as? String)?.lowercased(), style.contains("italic") || style.contains("oblique") {
                    return false
                }
                return true
            } : normalMembers

        let pool = nonItalicMembers.isEmpty ? members : nonItalicMembers
        let bestMember = pool.min { lhs, rhs in
            let lw = (lhs[2] as? Int) ?? 5
            let rw = (rhs[2] as? Int) ?? 5
            let ld = abs(lw - targetWeight)
            let rd = abs(rw - targetWeight)
            if ld != rd { return ld < rd }
            return lw < rw
        }

        var resolved: NSFont?
        if let psName = bestMember?[0] as? String {
            resolved = NSFont(name: psName, size: size)
        }
        if resolved == nil {
            resolved = fm.font(withFamily: trimmed, traits: [], weight: targetWeight, size: size)
        }
        guard var font = resolved else {
            return fallbackSystemFont(size: size, weight: weight, monospacedFallback: monospacedFallback, tabularDigits: tabularDigits)
        }

        if tabularDigits {
            let feature: [NSFontDescriptor.FeatureKey: Any] = [
                .typeIdentifier: kNumberSpacingType,
                .selectorIdentifier: kMonospacedNumbersSelector,
            ]
            let desc = font.fontDescriptor.addingAttributes([.featureSettings: [feature]])
            if let tabularFont = NSFont(descriptor: desc, size: size) {
                font = tabularFont
            }
        }
        return font
    }

    private static func fallbackSystemFont(
        size: CGFloat,
        weight: NSFont.Weight,
        monospacedFallback: Bool,
        tabularDigits: Bool
    ) -> NSFont {
        if monospacedFallback {
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
        if tabularDigits {
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    private static func appKitWeight(from weight: NSFont.Weight) -> Int {
        if weight.rawValue >= NSFont.Weight.black.rawValue { return 11 }
        if weight.rawValue >= NSFont.Weight.heavy.rawValue { return 10 }
        if weight.rawValue >= NSFont.Weight.bold.rawValue { return 9 }
        if weight.rawValue >= NSFont.Weight.semibold.rawValue { return 8 }
        if weight.rawValue >= NSFont.Weight.medium.rawValue { return 6 }
        if weight.rawValue <= NSFont.Weight.ultraLight.rawValue { return 2 }
        if weight.rawValue <= NSFont.Weight.thin.rawValue { return 3 }
        if weight.rawValue <= NSFont.Weight.light.rawValue { return 4 }
        return 5
    }

    private static func detectMonospace(family: String, members: [[Any]], fontManager fm: NSFontManager) -> Bool {
        for member in members {
            if let traitsRaw = member[3] as? UInt,
                NSFontTraitMask(rawValue: traitsRaw).contains(.fixedPitchFontMask)
            {
                return true
            }
        }
        let lower = family.lowercased()
        guard monospaceNameHints.contains(where: { lower.contains($0) }) else {
            return false
        }
        let sampleFont: NSFont? = {
            if let ps = members.first?[0] as? String, let f = NSFont(name: ps, size: 12) {
                return f
            }
            return fm.font(withFamily: family, traits: [], weight: 5, size: 12)
        }()
        guard let font = sampleFont else { return false }
        if font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace) {
            return true
        }
        let iLine = CTLineCreateWithAttributedString(NSAttributedString(string: "i", attributes: [.font: font]))
        let wLine = CTLineCreateWithAttributedString(NSAttributedString(string: "W", attributes: [.font: font]))
        let iWidth = CTLineGetTypographicBounds(iLine, nil, nil, nil)
        let wWidth = CTLineGetTypographicBounds(wLine, nil, nil, nil)
        return iWidth > 1 && abs(iWidth - wWidth) < 0.05
    }
}
