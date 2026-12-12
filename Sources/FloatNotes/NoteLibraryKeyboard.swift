import AppKit
import SwiftUI

/// Keyboard shortcuts are scoped to an explicit list responder. Text fields,
/// marked-text composition, buttons and note editors never pass through it.
final class LibraryKeyboardController: ObservableObject {
    fileprivate weak var view: LibraryKeyboardTarget.Target?
    private var focusGeneration = 0
    var isFocused: Bool { view != nil && view?.window?.firstResponder === view }
    func focus() {
        focusGeneration += 1
        let generation = focusGeneration
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
        // SwiftUI commits the search field's focus change at the end of this
        // event. Retry after that commit only if no other control took focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak window] in
            guard let self, self.focusGeneration == generation, let window,
                  let target = self.view, target.window === window,
                  window.firstResponder === window || window.firstResponder === target else { return }
            window.makeFirstResponder(target)
        }
    }
    func blur() {
        focusGeneration += 1
        if isFocused { view?.window?.makeFirstResponder(nil) }
    }
}

struct LibraryKeyboardTarget: NSViewRepresentable {
    let controller: LibraryKeyboardController
    let handle: (KeyEquivalent) -> KeyPress.Result
    final class Target: NSView {
        var handle: ((KeyEquivalent) -> KeyPress.Result)?
        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { super.keyDown(with: event); return }
            let key: KeyEquivalent?
            switch event.keyCode {
            case 49: key = .space
            case 125: key = .downArrow
            case 126: key = .upArrow
            case 36, 76: key = .return
            case 53: key = .escape
            default: key = nil
            }
            guard let key, handle?(key) == .handled else { super.keyDown(with: event); return }
        }
    }
    func makeNSView(context: Context) -> Target { let view = Target(); controller.view = view; return view }
    func updateNSView(_ view: Target, context: Context) { view.handle = handle; controller.view = view }
}
