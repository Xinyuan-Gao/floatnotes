import AppKit

extension NSMenuItem {
    convenience init(title: String, symbol: String, action: Selector?, keyEquivalent: String = "") {
        self.init(title: title, action: action, keyEquivalent: keyEquivalent)
        setSymbol(symbol)
    }

    func setSymbol(_ name: String) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(.preferringMonochrome())
        let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        icon?.isTemplate = true
        image = icon
    }
}
