import CoreGraphics
import Foundation

/// Resolves a display tick into tight, edge-anchored window frames. A caller
/// may submit a zero-time pointer update to decide whether a display link needs
/// to wake. AppKit presentation, sampling and invalidation remain with the caller.
struct EdgeEarMotion<ID: Hashable> {
    struct Slot: Equatable {
        let id: ID
        let restFrame: CGRect
        let maximumWidth: CGFloat
        let side: EdgeTabSide
        let displayKey: String
    }

    struct Sample: Equatable {
        let frame: CGRect
        let fraction: CGFloat
        let breath: CGFloat?
    }

    struct Update {
        let samples: [ID: Sample]
        let needsFrames: Bool
    }

    private var presentation: EdgeEarPresentation?
    private var widths: [ID: CGFloat] = [:]
    private var breathingID: ID?
    private var breathStart: TimeInterval = 0

    mutating func reset() { self = Self() }

    mutating func step(presentation: EdgeEarPresentation, slots: [Slot],
                       pointer: CGPoint?, pointerDisplayKey: String?, hovered: ID?, peeked: ID?,
                       compact: Bool, reduceMotion: Bool, delta: TimeInterval, time: TimeInterval) -> Update {
        if self.presentation != presentation { reset() }
        self.presentation = presentation
        let wave = presentation == .horizontalWave && !compact && !reduceMotion
        let availableIDs = Set(slots.map(\.id))
        let visiblePeek = peeked.flatMap { availableIDs.contains($0) ? $0 : nil }
        let visibleHover = hovered.flatMap { availableIDs.contains($0) ? $0 : nil }
        let active = visiblePeek ?? visibleHover
        let influence = wave ? waveInfluence(slots: slots, point: pointer, display: pointerDisplayKey,
                                            hovered: visibleHover, radius: presentation.waveRadius) : [:]
        let breathID = presentation == .horizontalGlass && !compact && !reduceMotion ? active : nil
        if breathingID != breathID {
            breathingID = breathID
            breathStart = time
        }
        let breath = breathID.map { _ in Self.glassBreath(elapsed: time - breathStart) }
        let follow = CGFloat(1 - exp(-max(0, delta) / presentation.responseTime))
        var needsFrames = false
        var nextWidths: [ID: CGFloat] = [:]
        var samples: [ID: Sample] = [:]

        for slot in slots {
            let rest = slot.restFrame.width
            let available = max(rest, slot.maximumWidth) - rest
            let strength: CGFloat
            if compact { strength = 0 }
            else if !wave { strength = slot.id == active ? 1 : 0 }
            else if slot.id == visiblePeek { strength = 1 }
            else { strength = influence[slot.id] ?? 0 }

            // Ignore an unrenderably small Gaussian tail. Otherwise a pointer
            // many rows away could hold a window fractionally wider at rest.
            let travel = available * strength
            let target = travel < 0.08 ? rest : rest + travel
            let previous = min(rest + available, max(rest, widths[slot.id] ?? rest))
            let candidate = compact || reduceMotion ? target : previous + (target - previous) * follow
            let exhausted = abs(candidate - target) < 0.08
            let width = exhausted ? target : candidate
            let currentBreath = slot.id == breathID ? breath : nil
            if !exhausted || currentBreath != nil { needsFrames = true }

            var frame = slot.restFrame
            frame.size.width = width
            if slot.side == .right { frame.origin.x = slot.restFrame.maxX - width }
            nextWidths[slot.id] = width
            samples[slot.id] = Sample(frame: frame, fraction: available > 0 ? (width - rest) / available : 0,
                                      breath: currentBreath)
        }
        widths = nextWidths
        return Update(samples: samples, needsFrames: needsFrames)
    }

    private func waveInfluence(slots: [Slot], point: CGPoint?, display: String?,
                               hovered: ID?, radius: CGFloat) -> [ID: CGFloat] {
        guard let point, let display else { return hovered.map { [$0: 1] } ?? [:] }
        let displayed = slots.filter { $0.displayKey == display }
        let directSide = displayed.first { $0.id == hovered }?.side
        var strongest = CGFloat.zero
        var activeColumn: [Slot] = []
        for side in EdgeTabSide.allCases where directSide == nil || directSide == side {
            let column = displayed.filter { $0.side == side }
            guard let first = column.first else { continue }
            let reach = column.map { widths[$0.id] ?? $0.restFrame.width }.max() ?? first.restFrame.width
            let distance = side == .left ? point.x - first.restFrame.minX : first.restFrame.maxX - point.x
            let strength = directSide == nil ? Self.edgeAmplitude(distance: distance, reach: reach, radius: radius) : 1
            if strength > strongest {
                strongest = strength
                activeColumn = column
            }
        }
        return Dictionary(uniqueKeysWithValues: activeColumn.map {
            ($0.id, Self.gaussian(verticalDistance: point.y - $0.restFrame.midY, radius: radius) * strongest)
        })
    }

    static func edgeAmplitude(distance: CGFloat, reach: CGFloat, radius: CGFloat) -> CGFloat {
        let full = max(28, reach - 4)
        let far = full + max(70, radius * 0.4)
        if distance <= full { return 1 }
        if distance >= far { return 0 }
        let t = (distance - full) / (far - full)
        return 1 - t * t * (3 - 2 * t)
    }

    static func gaussian(verticalDistance: CGFloat, radius: CGFloat) -> CGFloat {
        let ratio = verticalDistance / max(14, radius / 4.2)
        return exp(-0.5 * ratio * ratio)
    }

    private static func glassBreath(elapsed: TimeInterval) -> CGFloat {
        let phase = 2 * Double.pi * max(0, elapsed) / 2.8
        return CGFloat(0.2 + 0.58 * (1 - cos(phase)) / 2)
    }
}
