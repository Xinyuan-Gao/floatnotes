import AppKit

struct ResolvedNoteAppearance: Equatable, Encodable {
    let background: String
    let theme: String
    let opacity: Double
    let reducedTransparency: Bool
    let paperColorHex: String

    var isDark: Bool { theme == "dark" }

    var paperColor: NSColor {
        guard let rgb = UInt32(paperColorHex.dropFirst(), radix: 16) else { return .windowBackgroundColor }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                       green: CGFloat((rgb >> 8) & 0xff) / 255,
                       blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}

enum NoteAppearance {
    struct Defaults: Equatable {
        var background = "none"
        var theme = "auto"
        var opacity = 1.0
    }

    static func validTheme(_ theme: String?) -> String? {
        guard let theme, ["auto", "light", "dark"].contains(theme) else { return nil }
        return theme
    }

    static func validOpacity(_ opacity: Double?) -> Double? {
        guard let opacity, opacity.isFinite else { return nil }
        return min(max(opacity, 0.35), 1)
    }

    static func resolve(overrides: NoteAppearanceOverrides, defaults: Defaults,
                        systemDark: Bool, reducedTransparency: Bool,
                        isTextureAvailable: (String) -> Bool = NoteAppearance.isTextureInstalled) -> ResolvedNoteAppearance {
        let requestedPaper = BackgroundCatalog.option(for: overrides.background ?? defaults.background)
        let installed = requestedPaper.key != "none" && isTextureAvailable(requestedPaper.key)
        let darkPaper = BackgroundCatalog.isDark(requestedPaper.key)
        let theme = validTheme(overrides.theme) ?? validTheme(defaults.theme) ?? "auto"
        let adaptive = PaperThemes.isAdaptive(requestedPaper.key)
        let dark = theme == "auto" ? (installed && !adaptive ? darkPaper : systemDark) : theme == "dark"
        let texture = adaptive && dark ? requestedPaper.key + "-dark" : requestedPaper.key
        let paper = installed && (adaptive || darkPaper == dark) && isTextureAvailable(texture) ? texture : "none"
        let palette = familyColors[requestedPaper.family] ?? neutralColors
        let opacity = validOpacity(overrides.opacity) ?? validOpacity(defaults.opacity) ?? 1
        return ResolvedNoteAppearance(background: paper, theme: dark ? "dark" : "light",
                                      opacity: reducedTransparency ? 1 : opacity,
                                      reducedTransparency: reducedTransparency,
                                      paperColorHex: dark ? palette.dark : palette.light)
    }

    static func isTextureInstalled(_ key: String) -> Bool {
        Bundle.main.url(forResource: key, withExtension: "jpg", subdirectory: "backgrounds") != nil
    }

    private typealias FamilyColors = (light: String, dark: String)
    private static let neutralColors: FamilyColors = ("#F7F5F0", "#252830")
    // The solid fallback retains the paper's color family while making the explicit theme legible.
    private static let familyColors: [String: FamilyColors] = [
        "米白": ("#F9F4E8", "#2D2924"),
        "鼠尾草绿": ("#EAF1E5", "#242F28"),
        "抹茶绿": ("#EEF1DC", "#2B3020"),
        "藕粉": ("#F6EAF0", "#322831"),
        "玫瑰粉": ("#F8E9ED", "#35262E"),
        "雾霾蓝": ("#E8F0F8", "#253039"),
        "深蓝": ("#E7EEF8", "#222B39"),
        "奶油黄": ("#FAF0D8", "#342D20"),
        "杏橘": ("#F9ECDC", "#352A23"),
        "薰衣草紫": ("#F1EBF7", "#2D2738"),
        "牛皮棕": ("#F5E8D6", "#32291F"),
        "莫兰迪灰": ("#ECF0EB", "#292F2E"),
        "暖灰": ("#F2EEE8", "#2E2B28"),
    ]
}
