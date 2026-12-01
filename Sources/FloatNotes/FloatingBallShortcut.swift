import AppKit
import Carbon.HIToolbox

struct FloatingBallShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String

    static let didChange = Notification.Name("FloatNotesFloatingBallGlobalShortcutDidChange")
    private static let preferenceKey = "floatingBallGlobalShortcut"

    static var preference: Self? {
        get {
            guard let data = UserDefaults.standard.data(forKey: preferenceKey),
                  let value = try? JSONDecoder().decode(Self.self, from: data),
                  value.isAllowed else { return nil }
            return value
        }
        set {
            let allowed = newValue.flatMap { $0.isAllowed ? $0 : nil }
            guard allowed != preference else { return }
            if let allowed, let data = try? JSONEncoder().encode(allowed) {
                UserDefaults.standard.set(data, forKey: preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: preferenceKey)
            }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    private var isAllowed: Bool {
        keyCode < 128 && modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
            && !(keyCode == Key.b && modifiers == Key.cmdOption)
    }

    static func isLocalToggle(_ event: NSEvent) -> Bool {
        event.type == .keyDown && UInt32(event.keyCode) == Key.b
            && event.modifierFlags.intersection([.control, .option, .shift, .command]) == [.option, .command]
    }

    init?(event: NSEvent) {
        guard let character = event.charactersIgnoringModifiers?.uppercased(),
              character.utf8.count == 1, character.range(of: "^[A-Z0-9]$", options: .regularExpression) != nil
        else { return nil }
        let flags = event.modifierFlags
        var code: UInt32 = 0
        var prefix = ""
        for (flag, carbon, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                       (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] {
            if flags.contains(flag) {
                code |= UInt32(carbon)
                prefix += symbol
            }
        }
        keyCode = UInt32(event.keyCode)
        modifiers = code
        label = prefix + character
        guard isAllowed else { return nil }
    }
}
