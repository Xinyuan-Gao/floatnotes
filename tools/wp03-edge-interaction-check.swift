import CoreGraphics
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(description: message) }
}

@main
enum EdgeInteractionCheck {
    private static let a = EdgeTabInteraction.Target(tabID: UUID(), displayKey: "main")
    private static let b = EdgeTabInteraction.Target(tabID: UUID(), displayKey: "main")
    private static let c = EdgeTabInteraction.Target(tabID: UUID(), displayKey: "external")

    static func main() {
        let checks: [(String, () throws -> Void)] = [
            ("hover requires entry from outside and 250 ms dwell", hoverRequiresEntry),
            ("switching hover target restarts the clock", hoverTargetChanges),
            ("a button held across the boundary cannot begin a hover", hoverRespectsButtons),
            ("click-only disables passive hover and still allows explicit lock", clickOnly),
            ("peek remains inside and closes after 220 ms continuous leave", leaveDeadline),
            ("animation-independent active drag preempts hover and external lock", activeDragPriority),
            ("left and right mirrored pull gates use 12 pt and a 1.5 horizontal ratio", directionalThreshold),
            ("79 pt release cancels, 80 pt release locks", lockThreshold),
            ("160 pt tears exactly once, including a coalesced release", tearThreshold),
            ("real click can switch target across displays while hover cannot", crossDisplayPriority),
            ("short rejected pull leaves the existing lock in place", preserveExistingLock),
            ("a vertical or reversed excursion is not classified as a tap", rejectFalseTap),
            ("a same-display shortcut closes the lock, another display takes over", shortcutPriority),
            ("keyboard ownership gates Escape", escapeOwnership),
            ("capture, layout, system and emergency blocks compose and clear pending gestures", safetyPriority),
            ("dismissal while hovering requires a fresh entry", dismissRequiresReentry),
            ("rank movement produces preview-only deltas until release", rankCommitBoundary),
            ("rank cancellation or zero net movement produces no commit", rankCancel),
            ("flick ghost arms after 150 ms in one candidate", flickDwell),
            ("flick candidate movement, leaving and interrupt reset dwell", flickCandidateReset),
            ("flick requires a genuine pause along the same edge", flickPause),
            ("flick release never snaps before the ghost appears", flickRequiresPreview)
        ]
        var failures = 0
        for (name, run) in checks {
            do {
                try run()
                print("PASS \(name)")
            } catch {
                failures += 1
                print("FAIL \(name): \(error)")
            }
        }
        print("WP03 interaction: \(checks.count - failures)/\(checks.count) passed")
        if failures != 0 { exit(1) }
    }

    private static func hoverRequiresEntry() throws {
        var machine = EdgeTabInteraction()
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: a, insidePeek: false, now: 1)
        try expect(machine.state == .resting, "startup underneath pointer opened a page")
        machine.pointer(over: nil, insidePeek: false, now: 2)
        machine.pointer(over: a, insidePeek: false, now: 3)
        machine.pointer(over: a, insidePeek: false, now: 3.249)
        try expect(machine.state == .resting, "opened before 250 ms")
        machine.pointer(over: a, insidePeek: false, now: 3.25)
        try expect(machine.state == .peeking(a), "missing passive peek")
    }

    private static func hoverTargetChanges() throws {
        var machine = EdgeTabInteraction()
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: b, insidePeek: false, now: 0.24)
        machine.pointer(over: b, insidePeek: false, now: 0.25)
        try expect(machine.state == .resting, "moving to another tab inherited old dwell")
        machine.pointer(over: b, insidePeek: false, now: 0.49)
        try expect(machine.state == .peeking(b), "new target did not finish its dwell")
    }

    private static func hoverRespectsButtons() throws {
        var machine = EdgeTabInteraction()
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: a, insidePeek: false, now: 0, buttonsDown: true)
        machine.pointer(over: a, insidePeek: false, now: 1, buttonsDown: true)
        machine.pointer(over: a, insidePeek: false, now: 2)
        machine.pointer(over: a, insidePeek: false, now: 3)
        try expect(machine.state == .resting, "button-held crossing counted as fresh hover")
    }

    private static func clickOnly() throws {
        var machine = EdgeTabInteraction()
        machine.clickOnly = true
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: a, insidePeek: false, now: 1)
        try expect(machine.state == .resting, "click-only permitted dwell")
        try expect(machine.press(a, at: .zero, side: .left), "explicit tab click was blocked")
        _ = machine.release(at: .zero)
        try expect(machine.state == .locked(a), "click-only blocked tap")
    }

    private static func leaveDeadline() throws {
        var machine = EdgeTabInteraction()
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: a, insidePeek: false, now: 0.25)
        machine.pointer(over: nil, insidePeek: true, now: 1)
        try expect(machine.state == .peeking(a), "preview coverage failed")
        machine.pointer(over: nil, insidePeek: false, now: 2)
        machine.pointer(over: nil, insidePeek: false, now: 2.219)
        try expect(machine.state == .peeking(a), "leave closed too early")
        machine.pointer(over: nil, insidePeek: true, now: 2.219)
        machine.pointer(over: nil, insidePeek: false, now: 3)
        machine.pointer(over: nil, insidePeek: false, now: 3.22)
        try expect(machine.state == .resting, "leave did not close")
    }

    private static func activeDragPriority() throws {
        var machine = EdgeTabInteraction()
        machine.resetPointerEntry(over: nil)
        try expect(machine.press(a, at: .zero, side: .left), "initial press refused")
        machine.pointer(over: b, insidePeek: false, now: 0)
        machine.pointer(over: b, insidePeek: false, now: 1)
        machine.lock(b)
        try expect(machine.state == .resting && machine.isPulling, "secondary event replaced active pull")
        _ = machine.release(at: CGPoint(x: 80, y: 0))
        try expect(machine.state == .locked(a), "owner did not lock")
    }

    private static func directionalThreshold() throws {
        var machine = EdgeTabInteraction()
        _ = machine.press(a, at: .zero, side: .left)
        _ = machine.drag(to: CGPoint(x: 11.9, y: 0))
        _ = machine.drag(to: CGPoint(x: 12, y: 8.1))
        try expect(machine.state == .resting, "below threshold or too vertical")
        _ = machine.drag(to: CGPoint(x: 12, y: 8))
        try expect(machine.state == .peeking(a) && machine.pullDistance == 12, "left edge threshold not inclusive")
        machine.dismiss()
        _ = machine.press(b, at: CGPoint(x: -200, y: 10), side: .right)
        _ = machine.drag(to: CGPoint(x: -188, y: 10))
        try expect(machine.state == .resting, "right edge responded to an outward pull")
        _ = machine.drag(to: CGPoint(x: -212, y: 18))
        try expect(machine.state == .peeking(b) && machine.pullDistance == 12, "right edge failed to mirror")
    }

    private static func lockThreshold() throws {
        var machine = EdgeTabInteraction()
        _ = machine.press(a, at: .zero, side: .left)
        _ = machine.drag(to: CGPoint(x: 12, y: 0))
        _ = machine.release(at: CGPoint(x: 79, y: 0))
        try expect(machine.state == .resting, "79 pt pull locked")
        _ = machine.press(a, at: .zero, side: .left)
        _ = machine.drag(to: CGPoint(x: 12, y: 0))
        _ = machine.release(at: CGPoint(x: 80, y: 0))
        try expect(machine.state == .locked(a), "80 pt release did not lock")
    }

    private static func tearThreshold() throws {
        var machine = EdgeTabInteraction()
        _ = machine.press(a, at: .zero, side: .left)
        try expect(machine.drag(to: CGPoint(x: 159, y: 0)) == nil, "tear before threshold")
        try expect(machine.drag(to: CGPoint(x: 160, y: 0)) == .tearOut(a), "tear threshold not inclusive")
        try expect(machine.state == .resting && !machine.isPulling, "tear left a stale side page")
        try expect(machine.release(at: CGPoint(x: 160, y: 0)) == nil, "release tore twice")
        _ = machine.press(c, at: .zero, side: .right)
        try expect(machine.release(at: CGPoint(x: -160, y: 0)) == .tearOut(c), "coalesced drag missed tear")
    }

    private static func crossDisplayPriority() throws {
        var machine = EdgeTabInteraction()
        machine.lock(a)
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: c, insidePeek: false, now: 0)
        machine.pointer(over: c, insidePeek: false, now: 1)
        try expect(machine.state == .locked(a), "cross-screen hover replaced active lock")
        _ = machine.press(c, at: .zero, side: .left)
        _ = machine.release(at: .zero)
        try expect(machine.state == .locked(c), "cross-screen tap did not transfer ownership")
    }

    private static func preserveExistingLock() throws {
        var machine = EdgeTabInteraction()
        machine.lock(a)
        _ = machine.press(c, at: .zero, side: .right)
        _ = machine.drag(to: CGPoint(x: -20, y: 0))
        try expect(machine.state == .locked(a), "cross-screen under-threshold pull replaced lock")
        _ = machine.release(at: CGPoint(x: -20, y: 0))
        try expect(machine.state == .locked(a), "rejected pull dismissed previous lock")
    }

    private static func rejectFalseTap() throws {
        var machine = EdgeTabInteraction()
        _ = machine.press(a, at: .zero, side: .left)
        _ = machine.drag(to: CGPoint(x: -8, y: 20))
        _ = machine.release(at: .zero)
        try expect(machine.state == .resting, "excursion returned to origin and counted as tap")
    }

    private static func shortcutPriority() throws {
        var machine = EdgeTabInteraction()
        machine.lock(a)
        machine.toggleFromShortcut(b)
        try expect(machine.state == .resting, "same screen shortcut opened a second target")
        machine.toggleFromShortcut(b)
        try expect(machine.state == .locked(b), "shortcut did not lock one target")
        machine.toggleFromShortcut(c)
        try expect(machine.state == .locked(c), "other screen shortcut did not transfer ownership")
    }

    private static func escapeOwnership() throws {
        var machine = EdgeTabInteraction()
        machine.lock(a)
        try expect(!machine.handleEscape(owner: b), "Escape was intercepted for a non-owner")
        try expect(machine.state == .locked(a), "non-owner escaped")
        try expect(machine.handleEscape(owner: a), "Escape from owner was not handled")
        try expect(machine.state == .resting, "Escape from owner did not collapse")
    }

    private static func safetyPriority() throws {
        var machine = EdgeTabInteraction()
        machine.lock(a)
        _ = machine.press(a, at: .zero, side: .left)
        machine.setSuppression(.capture, enabled: true)
        machine.setSuppression(.emergency, enabled: true)
        machine.setSuppression(.capture, enabled: false)
        try expect(machine.state == .resting && !machine.isPulling, "safety retained active content")
        try expect(machine.release(at: CGPoint(x: 160, y: 0)) == nil, "canceled drag tore after mode switch")
        machine.lock(a)
        try expect(machine.state == .resting, "emergency let an explicit event reopen content")
        machine.setSuppression(.emergency, enabled: false)
        machine.setSuppression(.rearranging, enabled: true)
        try expect(!machine.press(a, at: .zero, side: .left), "rank mode let a pull claim input")
        machine.setSuppression(.system, enabled: true)
        machine.setSuppression(.rearranging, enabled: false)
        machine.lock(a)
        try expect(machine.state == .resting, "system suppression was erased by rank transition")
        machine.setSuppression(.system, enabled: false)
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: a, insidePeek: false, now: 1)
        try expect(machine.state == .resting, "restoring from system suppression automatically peeked")
    }

    private static func dismissRequiresReentry() throws {
        var machine = EdgeTabInteraction()
        machine.resetPointerEntry(over: nil)
        machine.pointer(over: a, insidePeek: false, now: 0)
        machine.pointer(over: a, insidePeek: false, now: 0.25)
        machine.dismiss()
        machine.pointer(over: a, insidePeek: false, now: 1)
        machine.pointer(over: a, insidePeek: false, now: 1.25)
        try expect(machine.state == .resting, "dismissal immediately rearmed dormant hover")
        machine.pointer(over: nil, insidePeek: false, now: 2)
        machine.pointer(over: a, insidePeek: false, now: 3)
        machine.pointer(over: a, insidePeek: false, now: 3.25)
        try expect(machine.state == .peeking(a), "new crossing did not rearm hover")
    }

    private static func rankCommitBoundary() throws {
        var rank = EdgeRankDrag(displayKey: "external", operation: .item(a.tabID),
                               origin: CGPoint(x: -200, y: 100))
        let draft = rank.update(to: CGPoint(x: -202, y: 82))
        let commit = rank.finish(at: CGPoint(x: -202, y: 81))
        try expect(draft?.operation == .item(a.tabID), "preview lost its item")
        try expect(draft?.verticalDelta == -18, "preview did not use absolute starting coordinates")
        try expect(commit?.displayKey == "external" && commit?.verticalDelta == -19,
                   "release did not return final delta")
        try expect(rank.finish(at: CGPoint(x: -205, y: 40)) == nil, "duplicate release committed")
    }

    private static func rankCancel() throws {
        var rank = EdgeRankDrag(displayKey: "main", operation: .column(.left), origin: .zero)
        _ = rank.update(to: CGPoint(x: 0, y: 10))
        rank.cancel()
        try expect(rank.finish(at: CGPoint(x: 0, y: 12)) == nil, "Escape produced commit intent")
        var netZero = EdgeRankDrag(displayKey: "main", operation: .column(.left), origin: .zero)
        _ = netZero.update(to: CGPoint(x: 0, y: 50))
        try expect(netZero.finish(at: .zero) == nil, "returning to original anchor committed")
    }

    private static func flickDwell() throws {
        let left = EdgeFlickDwell.Candidate(displayKey: "external", side: .left)
        var dwell = EdgeFlickDwell()
        try expect(dwell.update(candidate: left, now: 1) == nil, "preview opened before dwell")
        try expect(dwell.update(candidate: left, now: 1.149) == nil, "preview opened before 150 ms")
        try expect(dwell.update(candidate: left, now: 1.15) == left, "preview did not arm")
        try expect(dwell.finish(candidate: left, now: 1.16) == left, "qualified release did not snap")
        try expect(dwell.preview == nil, "release left stale ghost")
    }

    private static func flickCandidateReset() throws {
        let left = EdgeFlickDwell.Candidate(displayKey: "external", side: .left)
        let right = EdgeFlickDwell.Candidate(displayKey: "external", side: .right)
        var dwell = EdgeFlickDwell()
        _ = dwell.update(candidate: left, now: 0)
        _ = dwell.update(candidate: right, now: 0.14)
        try expect(dwell.update(candidate: right, now: 0.15) == nil, "edge change inherited dwell")
        _ = dwell.update(candidate: right, now: 0.3)
        try expect(dwell.finish(candidate: left, now: 0.31) == nil, "release snapped to stale preview")
        _ = dwell.update(candidate: left, now: 1)
        _ = dwell.update(candidate: nil, now: 1.14)
        try expect(dwell.finish(candidate: left, now: 1.16) == nil, "exit did not restart dwell")
        _ = dwell.update(candidate: left, now: 2)
        _ = dwell.update(candidate: left, now: 2.15)
        dwell.reset()
        try expect(dwell.preview == nil, "interruption left ghost armed")
    }
    private static func flickPause() throws {
        let left = EdgeFlickDwell.Candidate(displayKey: "external", side: .left)
        var dwell = EdgeFlickDwell()
        _ = dwell.update(candidate: left, now: 0, pointer: CGPoint(x: -400, y: 100))
        _ = dwell.update(candidate: left, now: 0.10, pointer: CGPoint(x: -400, y: 101))
        try expect(dwell.update(candidate: left, now: 0.15, pointer: CGPoint(x: -400, y: 110)) == nil,
                   "moving on the candidate edge armed the preview")
        try expect(dwell.update(candidate: left, now: 0.3, pointer: CGPoint(x: -399, y: 112)) == left,
                   "ordinary pointer jitter prevented a pause")
        try expect(dwell.finish(candidate: left, now: 0.31, pointer: CGPoint(x: -399, y: 120)) == nil,
                   "a release beyond the final pause committed the old ghost")
    }

    private static func flickRequiresPreview() throws {
        let left = EdgeFlickDwell.Candidate(displayKey: "external", side: .left)
        var dwell = EdgeFlickDwell()
        _ = dwell.update(candidate: left, now: 0)
        try expect(dwell.finish(candidate: left, now: 0.151) == nil,
                   "mouse-up attached silently without first showing the ghost")
    }

}
