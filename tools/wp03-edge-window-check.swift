import AppKit

@main
enum EdgeWindowCheck {
    static func main() {
        _ = NSApplication.shared
        let frame = NSRect(x: 90, y: 120, width: 22, height: 56)
        let ear = EdgeEarSurface(frame: frame)
        precondition(ear.frame == frame && ear.contentView?.bounds.size == frame.size)
        precondition(ear.level == .floating && !ear.canBecomeKey && !ear.canBecomeMain && !ear.ignoresMouseEvents)
        precondition(!ear.isOpaque && ear.backgroundColor == .clear && ear.hasShadow && ear.animationBehavior == .none)
        let preview = EdgePreviewSurface(frame: frame.insetBy(dx: -125, dy: -65), castsShadow: true)
        precondition(!preview.isOpaque && preview.backgroundColor == .clear && preview.hasShadow)
        precondition(preview.ignoresMouseEvents && !preview.canBecomeKey && !preview.canBecomeMain)
        let control = EdgeEarSurface(frame: NSRect(x: 180, y: 190, width: 66, height: 24))
        precondition(!control.ignoresMouseEvents && !control.canBecomeKey)
        let ghost = EdgePreviewSurface(frame: frame)
        precondition(ghost.ignoresMouseEvents)
        let view = EdgeEarView(frame: NSRect(x: 0, y: 0, width: 32, height: 60))
        view.render("边签", name: "Edge drop fixture", color: .systemBlue, vertical: true,
                    side: .left, style: .ribbonBookmark)
        precondition(view.containsDropPoint(NSPoint(x: 10, y: 30)))
        precondition(!view.containsDropPoint(NSPoint(x: 30, y: 30)), "transparent inward strip cannot accept a drop")
        precondition(!view.containsDropPoint(NSPoint(x: 25, y: 30)), "ribbon notch cannot accept a drop")
        view.render("边签", name: "Edge drop fixture", color: .systemBlue, vertical: true,
                    side: .right, style: .ribbonBookmark)
        precondition(view.containsDropPoint(NSPoint(x: 22, y: 30)))
        precondition(!view.containsDropPoint(NSPoint(x: 2, y: 30)), "mirrored transparent strip cannot accept a drop")
        var contextClicks = 0
        var presses = 0
        view.onContext = { _ in contextClicks += 1 }
        view.onPress = { presses += 1 }
        let contextDown = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
            modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let contextUp = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero,
            modifierFlags: .control, timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        view.mouseDown(with: contextDown)
        view.mouseUp(with: contextUp)
        precondition(contextClicks == 1 && presses == 0, "Control-click shows the menu without calling the normal action")
        print("PASS edge windows: exact independent hit bounds, floating level, focus refusal, click/scroll passthrough")
        print("PASS drop hit geometry uses the painted outline, including mirrored cutouts")
    }
}
