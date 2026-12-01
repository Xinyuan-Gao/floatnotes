import Foundation

@main
enum VerifyWP075Language {
    static func main() throws {
        precondition(AppLanguage.resolve(.system, preferredLanguages: ["ja-JP", "zh-HK"]) == .zhHant)
        precondition(AppLanguage.resolve(.system, preferredLanguages: ["zh-Hans-SG", "en-GB"]) == .zhHans)
        precondition(AppLanguage.resolve(.system, preferredLanguages: ["fr-FR", "en-AU", "zh-TW"]) == .en)
        precondition(AppLanguage.resolve(.system, preferredLanguages: ["de-DE"]) == .zhHans)
        precondition(AppLanguage.resolve(.zhHant, preferredLanguages: ["en-US"]) == .zhHant)

        let domain = "com.xy.floatnotes.wp075.language-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let globalBefore = defaults.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        precondition(AppLanguage.preference(in: defaults) == .system)
        for language in [AppLanguage.zhHans, .zhHant, .en, .system] {
            language.save(in: defaults)
            let data = defaults.persistentDomain(forName: domain)
            precondition(AppLanguage.preference(in: defaults) == language)
            precondition(data?["AppleLanguages"] as? [String] == language.localizationTag.map { [$0] })
        }
        precondition(globalBefore == defaults.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])

        if let appPath = CommandLine.arguments.dropFirst().first {
            guard let bundle = Bundle(path: appPath) else { fatalError("No app bundle found at \(appPath)") }
            precondition(Set(["zh-Hans", "zh-Hant", "en"]).isSubset(of: Set(bundle.localizations)))
            precondition(bundle.developmentLocalization == "zh-Hans")
            for (language, expected) in [(AppLanguage.zhHans, "通用"), (.zhHant, "一般"), (.en, "General")] {
                precondition(L10n.text("通用", language: language, resources: bundle) == expected)
            }
        }
        print("PASS language resolution, scoped AppleLanguages, global preferences unchanged and bundle lookup")
    }
}
