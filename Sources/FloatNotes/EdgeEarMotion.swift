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
        let raised: ID?
        let needsFrames: Bool
    }

    private var presentation: EdgeEarPresentation?
    // Distance from the resting outer edge to the moving inner edge.
    private var reaches: [ID: CGFloat] = [:]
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
        let direct = visibleHover ?? visiblePeek
        let near = wave && direct == nil ? nearestWaveEar(slots: slots, point: pointer,
                                                          display: pointerDisplayKey, radius: presentation.waveRadius) : nil
        let active = direct ?? near?.id
        let breathID = presentation == .horizontalGlass && !compact && !reduceMotion ? active : nil
        if breathingID != breathID {
            breathingID = breathID
            breathStart = time
        }
        let breath = breathID.map { _ in Self.glassBreath(elapsed: time - breathStart) }
        let follow = CGFloat(1 - exp(-max(0, delta) / presentation.responseTime))
        var needsFrames = false
        var nextReaches: [ID: CGFloat] = [:]
        var samples: [ID: Sample] = [:]

        for slot in slots {
            let rest = slot.restFrame.width
            let available = max(rest, slot.maximumWidth) - rest
            let strength: CGFloat = !compact && slot.id == active ? (near?.strength ?? 1) : 0
            let target = rest + available * strength
            let previous = min(rest + available, max(rest, reaches[slot.id] ?? rest))
            let candidate = compact || reduceMotion ? target : previous + (target - previous) * follow
            let exhausted = abs(candidate - target) < 0.08
            let reach = exhausted ? target : candidate
            let currentBreath = slot.id == breathID ? breath : nil
            if !exhausted || currentBreath != nil { needsFrames = true }

            var frame = slot.restFrame
            frame.size.width = reach
            if slot.side == .right { frame.origin.x = slot.restFrame.maxX - reach }
            let fraction = available > 0 ? (reach - rest) / available : 0
            nextReaches[slot.id] = reach
            samples[slot.id] = Sample(frame: frame, fraction: fraction, breath: currentBreath)
        }
        reaches = nextReaches
        return Update(samples: samples, raised: compact ? nil : visibleHover ?? near?.id, needsFrames: needsFrames)
    }

    private func nearestWaveEar(slots: [Slot], point: CGPoint?, display: String?, radius: CGFloat)
        -> (id: ID, strength: CGFloat)? {
        guard let point, let display else { return nil }
        var nearest: (id: ID, strength: CGFloat, verticalDistance: CGFloat)?
        for slot in slots where slot.displayKey == display && point.y >= slot.restFrame.minY && point.y < slot.restFrame.maxY {
            let distance = slot.side == .left ? point.x - slot.restFrame.minX : slot.restFrame.maxX - point.x
            let reach = reaches[slot.id] ?? slot.restFrame.width
            let verticalDistance = abs(point.y - slot.restFrame.midY)
            let strength = Self.edgeAmplitude(distance: distance, reach: reach, radius: radius)
            guard distance >= 0, strength > 0 else { continue }
            if let nearest, nearest.strength > strength ||
                (nearest.strength == strength && nearest.verticalDistance <= verticalDistance) { continue }
            nearest = (slot.id, strength, verticalDistance)
        }
        return nearest.map { ($0.id, $0.strength) }
    }

    static func edgeAmplitude(distance: CGFloat, reach: CGFloat, radius: CGFloat) -> CGFloat {
        let full = max(28, reach - 4)
        let far = full + max(70, radius * 0.4)
        if distance <= full { return 1 }
        if distance >= far { return 0 }
        let t = (distance - full) / (far - full)
        return 1 - t * t * (3 - 2 * t)
    }

    private static func glassBreath(elapsed: TimeInterval) -> CGFloat {
        let phase = 2 * Double.pi * max(0, elapsed) / 2.8
        return CGFloat(0.2 + 0.58 * (1 - cos(phase)) / 2)
    }
}
