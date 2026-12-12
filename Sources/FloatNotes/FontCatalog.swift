import AppKit
import CoreText

/// 可选正文字体。`css` 是直接塞给编辑器的 font-family 值，
/// 后面的备选字体保证缺字时能优雅回退。
struct FontOption {
    let key: String
    let label: String
    let css: String
    /// 预览用（在 SwiftUI 里直接用的字体名，取主字体）
    let previewFont: String?
}

enum FontCatalog {

    private static let existing: [FontOption] = [
        FontOption(key: "system", label: L10n.text("系统默认"),
                   css: "-apple-system, BlinkMacSystemFont, \"PingFang SC\", sans-serif",
                   previewFont: nil),

        FontOption(key: "pingfang", label: L10n.text("苹方 · 黑体"),
                   css: "\"PingFang SC\", \"Hiragino Sans GB\", sans-serif",
                   previewFont: "PingFang SC"),

        FontOption(key: "heiti", label: L10n.text("黑体"),
                   css: "\"Heiti SC\", \"PingFang SC\", sans-serif",
                   previewFont: "Heiti SC"),

        FontOption(key: "songti", label: L10n.text("宋体"),
                   css: "\"Songti SC\", \"STSong\", serif",
                   previewFont: "Songti SC"),

        FontOption(key: "kaiti", label: L10n.text("楷体"),
                   css: "\"Kaiti SC\", \"STKaiti\", serif",
                   previewFont: "Kaiti SC"),

        FontOption(key: "yuanti", label: L10n.text("圆体"),
                   css: "\"Yuanti SC\", \"PingFang SC\", sans-serif",
                   previewFont: "Yuanti SC"),

        FontOption(key: "hiragino", label: L10n.text("冬青黑体"),
                   css: "\"Hiragino Sans GB\", \"PingFang SC\", sans-serif",
                   previewFont: "Hiragino Sans GB"),

        FontOption(key: "mono", label: L10n.text("等宽"),
                   css: "Menlo, \"PingFang SC\", monospace",
                   previewFont: "Menlo"),
    ]

    // Only offer locally installed faces with actual Chinese glyphs. SC/TC aliases
    // and substitute fonts must never inflate the list. Existing keys stay compatible.
    private static let additions: [FontOption] = [
        FontOption(key: "hannotate", label: L10n.text("手札体"), css: "\"Hannotate SC\", \"PingFang SC\", sans-serif", previewFont: "Hannotate SC"),
        FontOption(key: "hanzipen", label: L10n.text("翩翩体"), css: "\"HanziPen SC\", \"Kaiti SC\", serif", previewFont: "HanziPen SC"),
        FontOption(key: "wawati", label: L10n.text("娃娃体"), css: "\"Wawati SC\", \"Yuanti SC\", sans-serif", previewFont: "Wawati SC"),
        FontOption(key: "xingkai", label: L10n.text("行楷"), css: "\"Xingkai SC\", \"Kaiti SC\", serif", previewFont: "Xingkai SC"),
        FontOption(key: "weibei", label: L10n.text("魏碑"), css: "\"Weibei SC\", \"Songti SC\", serif", previewFont: "Weibei SC"),
        FontOption(key: "libian", label: L10n.text("隶变"), css: "\"Libian SC\", \"Songti SC\", serif", previewFont: "Libian SC"),
        FontOption(key: "baoli", label: L10n.text("报隶"), css: "\"Baoli SC\", \"Songti SC\", serif", previewFont: "Baoli SC"),
        FontOption(key: "lingwai", label: L10n.text("凌慧体"), css: "\"LingWai SC\", \"Kaiti SC\", serif", previewFont: "LingWai SC"),
        FontOption(key: "yuppy", label: L10n.text("雅痞体"), css: "\"Yuppy SC\", \"PingFang SC\", sans-serif", previewFont: "Yuppy SC"),
    ]

    static let all: [FontOption] = {
        var seen = Set(existing.compactMap { $0.previewFont.flatMap { NSFont(name: $0, size: 16)?.fontName } })
        let verified = additions.filter { option in
            guard let name = option.previewFont, let font = NSFont(name: name, size: 16),
                  supportsChinese(font), seen.insert(font.fontName).inserted else { return false }
            return true
        }
        return existing + verified
    }()

    static func supportsChinese(_ font: NSFont) -> Bool {
        let sample = Array("前缀统一性与野生感后缀是手写行楷圆润特色标题中文简体繁體龍愛笔记截图，。！？".utf16)
        var glyphs = Array(repeating: CGGlyph(0), count: sample.count)
        return CTFontGetGlyphsForCharacters(font as CTFont, sample, &glyphs, sample.count)
    }

    static func nativeFont(for key: String, size: CGFloat) -> NSFont {
        guard let name = previewFont(for: key), let font = NSFont(name: name, size: size) else {
            return .systemFont(ofSize: size, weight: .medium)
        }
        return font
    }

    static func css(for key: String) -> String {
        all.first { $0.key == key }?.css ?? all[0].css
    }

    static func label(for key: String) -> String {
        all.first { $0.key == key }?.label ?? all[0].label
    }

    static func previewFont(for key: String) -> String? {
        all.first { $0.key == key }?.previewFont
    }
}
