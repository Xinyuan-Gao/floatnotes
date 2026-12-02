import CoreGraphics
import Foundation

@main
struct EdgeEarMotionChecks {
    private typealias Motion = EdgeEarMotion<String>
    private let north = "north"
    private let center = "center"
    private let south = "south"
    private let second = "second display"
    private let otherEdge = "other edge"
    private let display = "main"
    private let otherDisplay = "other"

    static func main() {
        let suite = Self()
        let checks: [(String, () throws -> Void)] = [
            ("single-row approach decays smoothly to the activation boundary", suite.curves),
            ("A moves only one hovered or approached ear and never its untouched neighbors", suite.neighbors),
            ("A measures proximity from the edge of the row nearest the pointer", suite.partialSeam),
            ("A converges on leave and sleeps after an exact resting frame", suite.convergence),
            ("retained Peek keeps its ear open while the outside pointer leaves", suite.peekRetainsItsEar),
            ("Reduce Motion opens one actual ear immediately and suppresses breath", suite.reducedMotion),
            ("B, C and D each follow only one ear with the specified time constant", suite.singleEar),
            ("D keeps the paint and width in phase through rapid reversals at a fixed screen edge", suite.spineContinuity),
            ("C gently breathes while active and stops after return to rest", suite.glassBreath),
            ("12pt compact bars never expand or request a frame", suite.compact),
            ("left and right windows grow inward with fixed outer edges", suite.mirroringAndCap),
            ("removing an ear drops its animated state before it can reappear", suite.visibilityChanges),
            ("resets discard phase and width across privacy or presentation changes", suite.explicitReset),
        ]
        var passed = 0
        for (name, check) in checks {
            do {
                try check()
                print("PASS \(name)")
                passed += 1
            } catch {
                print("FAIL \(name): \(error)")
            }
        }
        print("WP11 motion: \(passed)/\(checks.count) passed")
        if passed != checks.count { exit(1) }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message: message) }
    }

    private func near(_ lhs: CGFloat, _ rhs: CGFloat, precision: CGFloat = 0.000_1) -> Bool {
        abs(lhs - rhs) <= precision
    }

    private func slot(_ id: String, y: CGFloat, presentation: EdgeEarPresentation, side: EdgeTabSide = .left,
                      displayKey: String? = nil, cap: CGFloat? = nil, compact: Bool = false) -> Motion.Slot {
        let rest = compact ? 12 : presentation.restWidth
        let outer: CGFloat = side == .left ? 8 : 1_432
        return Motion.Slot(id: id, restFrame: CGRect(x: side == .left ? outer : outer - rest, y: y - 19,
                                                    width: rest, height: 38),
                           maximumWidth: cap ?? presentation.pullWidth, side: side, displayKey: displayKey ?? display)
    }

    private func slots(_ presentation: EdgeEarPresentation, compact: Bool = false) -> [Motion.Slot] {
        [slot(north, y: 246, presentation: presentation, compact: compact),
         slot(center, y: 202, presentation: presentation, compact: compact),
         slot(south, y: 158, presentation: presentation, compact: compact),
         slot(second, y: 202, presentation: presentation, displayKey: otherDisplay, compact: compact),
         slot(otherEdge, y: 202, presentation: presentation, side: .right, compact: compact)]
    }

    private func advance(_ motion: inout Motion, presentation: EdgeEarPresentation, slots: [Motion.Slot]? = nil,
                         pointer: CGPoint? = nil, displayKey: String? = nil, hover: String? = nil,
                         peek: String? = nil, compact: Bool = false, reduce: Bool = false,
                         delta: TimeInterval = 0.016, time: TimeInterval = 1) -> Motion.Update {
        motion.step(presentation: presentation, slots: slots ?? self.slots(presentation, compact: compact),
                    pointer: pointer, pointerDisplayKey: displayKey ?? display, hovered: hover, peeked: peek,
                    compact: compact, reduceMotion: reduce, delta: delta, time: time)
    }

    private func curves() throws {
        try require(Motion.edgeAmplitude(distance: 28, reach: 18, radius: 96) == 1, "inside full-strength band")
        try require(Motion.edgeAmplitude(distance: 63, reach: 18, radius: 96) == 0.5, "midpoint of smooth decay")
        try require(Motion.edgeAmplitude(distance: 98, reach: 18, radius: 96) == 0, "far boundary stays dark")
        try require(Motion.edgeAmplitude(distance: 192, reach: 196, radius: 96) == 1, "expanded reach keeps hover alive")

    }

    private func neighbors() throws {
        var motion = Motion()
        let form = EdgeEarPresentation.horizontalWave
        let row = advance(&motion, presentation: form, pointer: CGPoint(x: 18, y: 202), hover: center)
        try require(row.needsFrames, "a moving column requests a frame")
        try require(row.samples[center]!.frame.width > 18 && row.raised == center, "direct hover opens the current tab")
        try require(row.samples.filter { $0.key != center }.values.allSatisfy { $0.frame.width == 18 }, "all untouched ears stay still")
        motion.reset()
        let nearby = advance(&motion, presentation: form, pointer: CGPoint(x: 64, y: 244))
        try require(nearby.raised == north && nearby.samples[north]!.frame.width > 18 &&
                    nearby.samples.filter { $0.key != north }.values.allSatisfy { $0.frame.width == 18 },
                    "only one tab on the approached display and side responds")
        let switched = advance(&motion, presentation: form, hover: center)
        try require(switched.raised == center && switched.samples[north]!.frame.width < nearby.samples[north]!.frame.width &&
                    switched.samples[north]!.frame.width > 18, "on switching, the formerly active tab eases closed")
        motion.reset()
        let out = advance(&motion, presentation: form, pointer: CGPoint(x: 110, y: 202))
        try require(!out.needsFrames && out.samples.values.allSatisfy { $0.frame.width == 18 },
                    "pointer beyond the idle activation band never starts frames")
    }

    private func partialSeam() throws {
        var motion = Motion()
        let exposed = slot(center, y: 202, presentation: .horizontalWave)
        let neighbor = slot(north, y: 246, presentation: .horizontalWave)
        let inset = Motion.Slot(id: north, restFrame: neighbor.restFrame.offsetBy(dx: 12, dy: 0),
                                maximumWidth: neighbor.maximumWidth, side: .left, displayKey: display)
        let pointer = CGPoint(x: exposed.restFrame.minX + 98, y: exposed.restFrame.midY)
        let update = advance(&motion, presentation: .horizontalWave, slots: [inset, exposed], pointer: pointer, delta: 1)
        try require(!update.needsFrames && update.samples[center]?.frame == exposed.restFrame,
                    "a different row's 12pt seam inset must not extend the exposed row's activation distance")
    }

    private func convergence() throws {
        var motion = Motion()
        let form = EdgeEarPresentation.horizontalWave
        let pointer = CGPoint(x: 18, y: 202)
        var update = advance(&motion, presentation: form, pointer: pointer, hover: center)
        var steps = 0
        while update.needsFrames && steps < 160 {
            update = advance(&motion, presentation: form, pointer: pointer, hover: center)
            steps += 1
        }
        try require(steps > 1 && steps < 160 && update.samples[center]!.frame.width == 196, "exact rest at full target")
        update = advance(&motion, presentation: form, pointer: CGPoint(x: 700, y: 202))
        try require(update.needsFrames && update.samples[center]!.frame.width < 196, "leave starts collapse")
        steps = 0
        while update.needsFrames && steps < 160 {
            update = advance(&motion, presentation: form)
            steps += 1
        }
        try require(steps < 160 && update.samples.values.allSatisfy { $0.frame.width == 18 && $0.fraction == 0 },
                    "settled frames equal visible rest dimensions")
        let idle = advance(&motion, presentation: form, delta: 1)
        try require(!idle.needsFrames && idle.samples == update.samples, "next idle sample is identical")
    }

    private func peekRetainsItsEar() throws {
        var motion = Motion()
        let update = advance(&motion, presentation: .horizontalWave, peek: north, delta: 2)
        try require(update.samples[north]!.frame.width == 196 && update.samples[center]!.frame.width == 18,
                    "Peek anchors the target without igniting neighbors")
    }

    private func reducedMotion() throws {
        var motion = Motion()
        let reduced = advance(&motion, presentation: .horizontalWave, pointer: CGPoint(x: 18, y: 202),
                              hover: center, reduce: true, delta: 0)
        try require(reduced.samples[center]!.frame.width == 196 && reduced.samples[north]!.frame.width == 18,
                    "reduce motion disables neighbors and jumps on the current event")
        try require(!reduced.needsFrames, "instantaneous transition needs no frame")
        let cold = advance(&motion, presentation: .horizontalWave, pointer: CGPoint(x: 18, y: 202), reduce: true, delta: 0)
        try require(cold.samples.values.allSatisfy { $0.frame.width == 18 }, "proximity alone cannot open in Reduce Motion")
        let glass = advance(&motion, presentation: .horizontalGlass, hover: center, reduce: true, delta: 0)
        try require(glass.samples[center]!.breath == nil && !glass.needsFrames, "Reduce Motion turns off breath")
    }

    private func singleEar() throws {
        for form in [EdgeEarPresentation.horizontalDrawer, .horizontalGlass, .verticalSpine] {
            var motion = Motion()
            let update = advance(&motion, presentation: form, pointer: CGPoint(x: 18, y: 202), hover: center,
                                 delta: form.responseTime)
            let expected = form.restWidth + (form.pullWidth - form.restWidth) * (1 - exp(-1.0))
            let rest = slot(center, y: 202, presentation: form).restFrame
            let actual = update.samples[center]!.frame
            try require(near(actual.maxX - rest.minX, expected), "one response interval uses 63.2% \(form)")
            if form == .verticalSpine {
                try require(actual.width > rest.width && actual.minX == rest.minX && actual.height == rest.height,
                            "the spine grows inward at its original height")
            }
            try require(update.samples[north]!.frame.width == form.restWidth, "neighbor stays still in \(form)")
            var priority = Motion()
            let switchToPeek = advance(&priority, presentation: form, hover: center, peek: north, delta: form.responseTime)
            try require(switchToPeek.samples[center]!.frame.width > form.restWidth && switchToPeek.samples[north]!.frame.width == form.restWidth,
                        "the actual hovered tab comes forward while the old Peek remains visible")
        }
    }

    private func spineContinuity() throws {
        for side in EdgeTabSide.allCases {
            for hz in [60.0, 120.0] {
                for travel: CGFloat in [0, 3, 12] {
                    var motion = Motion()
                    let slot = slot(center, y: 202, presentation: .verticalSpine, side: side, cap: 30 + travel)
                    func sample(_ hover: Bool, _ dt: TimeInterval) throws -> CGFloat {
                        let result = advance(&motion, presentation: .verticalSpine, slots: [slot],
                                             hover: hover ? center : nil, delta: dt).samples[center]!
                        let fraction = travel == 0 ? 0 : (result.frame.width - 30) / travel
                        let edge = side == .left ? result.frame.minX : result.frame.maxX
                        let restEdge = side == .left ? slot.restFrame.minX : slot.restFrame.maxX
                        try require(edge == restEdge && result.frame.height == slot.restFrame.height && near(fraction, result.fraction),
                                    "paint follows width while the outer edge and height stay fixed")
                        return result.fraction
                    }
                    let entered = try sample(true, 0)
                    let opening = try sample(true, 1 / hz)
                    let left = try sample(false, 0)
                    let closing = try sample(false, 1 / hz)
                    let returned = try sample(true, 0)
                    let reversed = try sample(true, 1 / hz)
                    try require(entered == 0 && opening == left && closing == returned,
                                "pointer events alone never flip the fold")
                    if travel > 0 {
                        try require(opening > closing && reversed > closing, "a moving spine reverses from its current pose")
                    }
                    let opened = try sample(true, 4)
                    let closed = try sample(false, 4)
                    try require(opened == (travel == 0 ? 0 : 1) && closed == 0, "exact endpoint fractions")
                }
            }
        }
    }

    private func glassBreath() throws {
        var motion = Motion()
        let shown = advance(&motion, presentation: .horizontalGlass, hover: center, delta: 3, time: 3)
        let lit = advance(&motion, presentation: .horizontalGlass, hover: center, delta: 1.4, time: 4.4)
        let breathedOut = advance(&motion, presentation: .horizontalGlass, hover: center, delta: 1.4, time: 5.8)
        try require(shown.samples[center]!.breath == 0.2 && shown.needsFrames, "breath starts low and requests frames")
        try require(near(lit.samples[center]!.breath!, 0.78) && near(breathedOut.samples[center]!.breath!, 0.2), "2.8-second breath")
        let gone = advance(&motion, presentation: .horizontalGlass, delta: 8, time: 13.8)
        try require(gone.samples[center]!.breath == nil && !gone.needsFrames, "breath ceases after actual hover leaves")
    }

    private func compact() throws {
        for form in EdgeEarPresentation.allCases {
            var motion = Motion()
            let hidden = advance(&motion, presentation: form, pointer: CGPoint(x: 10, y: 202), hover: center,
                                 peek: north, compact: true, delta: 1)
            try require(hidden.samples.values.allSatisfy { $0.frame.width == 12 && $0.breath == nil },
                        "compact width stays exact for \(form)")
            try require(!hidden.needsFrames, "compact never starts a frame")
        }
    }

    private func mirroringAndCap() throws {
        for side in EdgeTabSide.allCases {
            var motion = Motion()
            let form = EdgeEarPresentation.horizontalWave
            let target = slot(center, y: 202, presentation: form, side: side, cap: 31)
            let update = advance(&motion, presentation: form, slots: [target], hover: center, reduce: true)
            let frame = update.samples[center]!.frame
            try require(frame.width == 31 && frame.minY == target.restFrame.minY && frame.height == 38, "safe width cap")
            switch side {
            case .left: try require(frame.minX == target.restFrame.minX, "left outside edge fixed")
            case .right: try require(frame.maxX == target.restFrame.maxX, "right outside edge fixed")
            }
            let spine = slot(center, y: 202, presentation: .verticalSpine, side: side)
            let slide = advance(&motion, presentation: .verticalSpine, slots: [spine], hover: center, reduce: true)
            let expanded = slide.samples[center]!.frame
            try require(expanded.width == 42 && expanded.height == spine.restFrame.height &&
                        (side == .left ? expanded.minX == spine.restFrame.minX : expanded.maxX == spine.restFrame.maxX),
                        "a snug 30pt spine opens to 42pt inward on either side")
        }
    }

    private func visibilityChanges() throws {
        var motion = Motion()
        let form = EdgeEarPresentation.horizontalDrawer
        _ = advance(&motion, presentation: form, hover: center, delta: 1)
        let hidden = advance(&motion, presentation: form, slots: [])
        try require(!hidden.needsFrames && hidden.samples.isEmpty, "no propagation to missing windows")
        let fresh = advance(&motion, presentation: form)
        try require(fresh.samples[center]!.frame.width == 128 && !fresh.needsFrames, "reappearing window uses resting width")
    }

    private func explicitReset() throws {
        var motion = Motion()
        _ = advance(&motion, presentation: .horizontalGlass, hover: center, delta: 4, time: 4)
        motion.reset()
        let fresh = advance(&motion, presentation: .horizontalGlass, delta: 0, time: 4.1)
        try require(fresh.samples[center]!.frame.width == 120 && !fresh.needsFrames, "reset discards settled animation")
        _ = advance(&motion, presentation: .horizontalWave, pointer: CGPoint(x: 18, y: 202), hover: center, delta: 1)
        let changed = advance(&motion, presentation: .verticalSpine, delta: 0)
        try require(changed.samples[center]!.frame.width == 30 && !changed.needsFrames, "hot presentation resets animated state")
    }
}
