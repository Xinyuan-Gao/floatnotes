import Foundation

enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system, zhHans, zhHant, en

    private static let preferenceKey = "appLanguage"
    private static let appleLanguagesKey = "AppleLanguages"

    var localizationTag: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .zhHant: return "zh-Hant"
        case .en: return "en"
        }
    }

    var label: String {
        switch self {
        case .system: return L10n.text("跟随系统")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    static func preference(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    func save(in defaults: UserDefaults) {
        if let localizationTag {
            defaults.set([localizationTag], forKey: Self.appleLanguagesKey)
            defaults.set(rawValue, forKey: Self.preferenceKey)
        } else {
            defaults.removeObject(forKey: Self.appleLanguagesKey)
            defaults.removeObject(forKey: Self.preferenceKey)
        }
    }

    static func resolve(_ choice: Self, preferredLanguages: [String]) -> Self {
        guard choice == .system else { return choice }
        for identifier in preferredLanguages {
            let parts = identifier.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-")
            switch parts.first {
            case "en": return .en
            case "zh", "cmn":
                if parts.contains("hans") { return .zhHans }
                if parts.contains("hant") || parts.contains("tw") || parts.contains("hk") || parts.contains("mo") {
                    return .zhHant
                }
                return .zhHans
            case "yue": return parts.contains("hans") ? .zhHans : .zhHant
            default: continue
            }
        }
        return .zhHans
    }
}

enum L10n {
    // Deliberately fixed for this process. Changing the pending choice never reloads
    // a live editor or switches AppKit and WebKit to different languages mid-session.
    static let launchPreference = AppLanguage.preference(in: .standard)
    static let activeLanguage = AppLanguage.resolve(launchPreference, preferredLanguages: Locale.preferredLanguages)
    static let languageTag = activeLanguage.localizationTag ?? "zh-Hans"
    private static let localizedBundle = bundle(for: languageTag, in: .main)
    private static let locale = Locale(identifier: languageTag)

    static func text(_ value: String.LocalizationValue) -> String {
        String(localized: value, bundle: localizedBundle, locale: locale)
    }

    static func text(_ value: String.LocalizationValue, language: AppLanguage, resources: Bundle) -> String {
        let tag = language.localizationTag ?? "zh-Hans"
        return String(localized: value, bundle: bundle(for: tag, in: resources), locale: Locale(identifier: tag))
    }

    private static func bundle(for tag: String, in resources: Bundle) -> Bundle {
        resources.path(forResource: tag, ofType: "lproj").flatMap(Bundle.init(path:)) ?? resources
    }
}
