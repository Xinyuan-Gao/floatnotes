import Foundation

@main
struct NoteAppearanceCheck {
    static func main() {
        func resolve(_ options: NoteAppearanceOverrides = .init(), defaults: NoteAppearance.Defaults = .init(),
                     dark: Bool = false, reduced: Bool = false,
                     available: (String) -> Bool = { _ in true }) -> ResolvedNoteAppearance {
            NoteAppearance.resolve(overrides: options, defaults: defaults, systemDark: dark,
                                   reducedTransparency: reduced, isTextureAvailable: available)
        }

        let inherited = NoteAppearance.Defaults(background: "12-night-stars", theme: "auto", opacity: 0.65)
        let a = resolve(.init(background: "07-sage-dots", theme: "dark", opacity: 0.45), defaults: inherited)
        let b = resolve(.init(background: "12-night-stars", theme: "light"), defaults: inherited, dark: true)
        let c = resolve(defaults: inherited)
        precondition(a.isDark && a.background == "none" && a.opacity == 0.45)
        precondition(!b.isDark && b.background == "none" && b.opacity == 0.65)
        precondition(c.isDark && c.background == "12-night-stars" && c.opacity == 0.65)
        precondition(a.paperColorHex != resolve(.init(background: "none", theme: "dark")).paperColorHex)

        precondition(resolve(.init(background: "none"), defaults: inherited).background == "none")
        precondition(!resolve(.init(background: "none"), defaults: inherited).isDark)
        precondition(resolve(.init(background: "none"), defaults: inherited, dark: true).isDark)
        precondition(resolve(.init(theme: "auto"), defaults: .init(theme: "light"), dark: true).isDark)
        precondition(resolve(.init(background: "12-night-stars", theme: "dark")).background == "12-night-stars")
        precondition(resolve(.init(background: "09-blossom-grid", theme: "light")).background == "09-blossom-grid")
        precondition(resolve(defaults: inherited, available: { _ in false }).background == "none")
        precondition(!resolve(defaults: inherited, available: { _ in false }).isDark)
        precondition(resolve(.init(background: "missing", opacity: -0.4)).opacity == 0.35)
        precondition(resolve(.init(opacity: 5)).opacity == 1)
        precondition(resolve(.init(opacity: .nan), defaults: inherited).opacity == 0.65)
        precondition(resolve(.init(opacity: 0.35), reduced: true).opacity == 1)
        precondition(resolve(.init(opacity: 0.35), reduced: true) == resolve(.init(opacity: 0.7), reduced: true))
        precondition(resolve(defaults: inherited) == resolve(defaults: inherited, dark: true))
        precondition(resolve(.init(theme: "light")) != resolve(.init(theme: "light"), reduced: true))
        print("WP02 appearance resolver: inheritance, explicit auto/solid, A/B/C, palette fallback, invalid/missing texture, opacity and reduce transparency checks passed")
    }
}
