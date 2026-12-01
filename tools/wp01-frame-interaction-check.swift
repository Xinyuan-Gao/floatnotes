import CoreGraphics

@main
struct FrameInteractionCheck {
    static func main() {
        let initial = CGRect(x: 80, y: 120, width: 420, height: 340)
        let down = CGPoint(x: 150, y: 425)
        for source: WindowFrameInteraction.MoveSource in [.titlebar, .editorBlank] {
            var gesture = WindowFrameInteraction(kind: .move(source), frame: initial, pointer: down)
            precondition(gesture.moveOrigin(to: CGPoint(x: 153, y: 422)) == nil)
            precondition(!gesture.isTracking)
            precondition(gesture.moveOrigin(to: CGPoint(x: 154, y: 426)) == CGPoint(x: 84, y: 121))
            precondition(gesture.isTracking)
            precondition(gesture.moveOrigin(to: CGPoint(x: 240, y: 385)) == CGPoint(x: 170, y: 80))
            precondition(gesture.moveOrigin(to: CGPoint(x: 242, y: 387)) == CGPoint(x: 172, y: 82))
            precondition(gesture.moveOrigin(to: down) == initial.origin)
            precondition(gesture.startFrame == initial)
        }

        let visible = CGRect(x: -900, y: 45, width: 900, height: 660)
        let outside = CGRect(x: 40, y: -20, width: 420, height: 340)
        let settled = WindowFrameInteraction.clamp(outside, to: visible)
        precondition(settled == CGRect(x: -420, y: 45, width: 420, height: 340))
        precondition(WindowFrameInteraction.clamp(settled, to: visible) == settled)

        // Oversized frames keep a reachable header without changing the user's size.
        let oversize = CGRect(x: 80, y: -2000, width: 1210, height: 970)
        let recovered = WindowFrameInteraction.clamp(oversize, to: visible)
        precondition(recovered.size == oversize.size && recovered.minX == -120 && recovered.maxY == 75)
        let high = WindowFrameInteraction.clamp(oversize.offsetBy(dx: -3000, dy: 3000), to: visible)
        precondition(high.maxX == -780 && high.maxY == 705)
        precondition(WindowFrameInteraction.clamp(initial, to: .zero) == initial)

        var resize = WindowFrameInteraction(kind: .liveResize, frame: initial, pointer: down)
        precondition(resize.isTracking && resize.moveOrigin(to: CGPoint(x: 240, y: 385)) == nil)
        precondition(resize.startFrame == initial)

        let screens = [CGRect(x: 0, y: 0, width: 1400, height: 900),
                       CGRect(x: 1400, y: -200, width: 1200, height: 1000)]
        let seam = CGRect(x: 1004, y: 250, width: 400, height: 340)
        let crossed = seam.offsetBy(dx: 250, dy: 0)
        let otherScreen = CGPoint(x: 1402, y: 375)
        precondition(WindowFrameInteraction.displayIndex(for: seam, displays: screens, startingAt: 0,
                                                         pointer: otherScreen) == 0)
        precondition(WindowFrameInteraction.displayIndex(for: crossed, displays: screens, startingAt: 0,
                                                         pointer: otherScreen) == 1)
        precondition(WindowFrameInteraction.displayIndex(for: crossed, displays: screens, startingAt: 0,
                                                         pointer: nil) == 0)
        precondition(WindowFrameInteraction.displayIndex(for: crossed, displays: screens, startingAt: nil,
                                                         pointer: nil) == 1)
        print("PASS WP01 threshold, absolute motion, unified settle, resize ownership and display seam")
    }
}
