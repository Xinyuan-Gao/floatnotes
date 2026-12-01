import CoreGraphics
import Foundation

/// Screen-space interaction state. AppKit owns the windows, focus and effects.
struct EdgeTabInteraction {
    enum Side: Equatable, Sendable { case left, right }

    struct Target: Equatable, Sendable {
        let tabID: UUID
        let displayKey: String
    }

    enum State: Equatable {
        case resting
        case peeking(Target)
        case locked(Target)

        var target: Target? {
            switch self {
            case .resting: return nil
            case .peeking(let target), .locked(let target): return target
            }
        }

        var peekingTarget: Target? {
            if case .peeking(let target) = self { return target }
            return nil
        }
    }

    enum Effect: Equatable { case tearOut(Target) }

    struct Suppression: OptionSet, Sendable {
        let rawValue: UInt8

        static let capture = Self(rawValue: 1 << 0)
        static let rearranging = Self(rawValue: 1 << 1)
        static let system = Self(rawValue: 1 << 2)
        static let emergency = Self(rawValue: 1 << 3)
    }

    static let hoverDelay: TimeInterval = 0.250
    static let leaveDelay: TimeInterval = 0.220
    static let clickSlop: CGFloat = 3
    static let peekDistance: CGFloat = 12
    static let horizontalRatio: CGFloat = 1.5
    static let lockDistance: CGFloat = 80
    static let tearDistance: CGFloat = 160

    private(set) var state: State = .resting
    private var suppression: Suppression = []
    private var previousPointerTarget: Target?
    private var hasPointerSample = false
    private var hoverDeadline: TimeInterval?
    private var leaveDeadline: TimeInterval?
    private var pull: Pull?

    var clickOnly = false {
        didSet {
            guard oldValue != clickOnly else { return }
            hoverDeadline = nil
            if clickOnly, pull == nil, case .peeking = state {
                dismiss()
            }
        }
    }
    var isSuppressed: Bool { !suppression.isEmpty }
    var hasPendingHover: Bool { hoverDeadline != nil }
    var isPulling: Bool { pull != nil }
    var pullDistance: CGFloat { pull?.peekDistance ?? 0 }

    /// The first actual sample after launch, reinstatement or a topology change is
    /// a baseline. A cursor already lying on an ear must move out before it can hover.
    mutating func resetPointerEntry(over target: Target?) {
        hasPointerSample = true
        previousPointerTarget = target
        hoverDeadline = nil
        leaveDeadline = nil
    }

    mutating func pointer(over target: Target?, insidePeek: Bool, now: TimeInterval, buttonsDown: Bool = false) {
        let changedTarget = hasPointerSample && target != previousPointerTarget
        previousPointerTarget = target
        hasPointerSample = true

        guard !isSuppressed, pull == nil else { return }
        if case .locked = state { return }

        if case .peeking(let active) = state {
            if insidePeek || target == active {
                leaveDeadline = nil
            } else if let deadline = leaveDeadline, now >= deadline {
                state = .resting
                leaveDeadline = nil
            } else if leaveDeadline == nil {
                leaveDeadline = now + Self.leaveDelay
            }
        }

        guard !clickOnly, !buttonsDown, let target else {
            hoverDeadline = nil
            return
        }
        if changedTarget { hoverDeadline = now + Self.hoverDelay }
        guard let deadline = hoverDeadline, now >= deadline else { return }
        if state != .peeking(target) {
            state = .peeking(target)
            leaveDeadline = nil
        }
        hoverDeadline = nil
    }

    mutating func press(_ target: Target, at point: CGPoint, side: Side) -> Bool {
        guard !isSuppressed, pull == nil else { return false }
        pull = Pull(target: target, origin: point, side: side)
        hoverDeadline = nil
        leaveDeadline = nil
        return true
    }

    mutating func drag(to point: CGPoint) -> Effect? {
        guard var session = pull else { return nil }
        session.track(point)
        pull = session
        if session.peekDistance >= Self.tearDistance { return tearOut(session.target) }
        if case .locked = state { return nil }
        if session.isAdmitted { state = .peeking(session.target) }
        return nil
    }

    mutating func release(at point: CGPoint) -> Effect? {
        guard var session = pull else { return nil }
        session.track(point)
        pull = nil
        if session.peekDistance >= Self.tearDistance { return tearOut(session.target) }
        if !session.hasMoved || session.peekDistance >= Self.lockDistance {
            lock(session.target)
        } else if case .peeking = state {
            dismiss()
        }
        return nil
    }

    mutating func lock(_ target: Target) {
        guard !isSuppressed, pull == nil else { return }
        state = .locked(target)
        hoverDeadline = nil
        leaveDeadline = nil
    }

    mutating func toggleFromShortcut(_ target: Target) {
        guard !isSuppressed, pull == nil else { return }
        if case .locked(let active) = state, active.displayKey == target.displayKey {
            dismiss()
        } else {
            lock(target)
        }
    }

    /// The caller also checks that the native window actually owns key focus and
    /// an editor menu or input method has declined the key.
    mutating func handleEscape(owner: Target) -> Bool {
        guard pull == nil, state == .locked(owner) else { return false }
        dismiss()
        return true
    }

    mutating func dismiss() {
        state = .resting
        pull = nil
        hoverDeadline = nil
        leaveDeadline = nil
    }

    mutating func cancelPull() { pull = nil }

    mutating func setSuppression(_ reason: Suppression, enabled: Bool) {
        let before = suppression
        if enabled { suppression.formUnion(reason) } else { suppression.subtract(reason) }
        guard before != suppression else { return }
        dismiss()
        hasPointerSample = false
        previousPointerTarget = nil
    }

    private mutating func tearOut(_ target: Target) -> Effect {
        dismiss()
        return .tearOut(target)
    }

    private struct Pull {
        let target: Target
        let origin: CGPoint
        let side: Side
        private(set) var hasMoved = false
        private(set) var isAdmitted = false
        private(set) var peekDistance: CGFloat = 0

        mutating func track(_ point: CGPoint) {
            let dx = point.x - origin.x
            let dy = abs(point.y - origin.y)
            let inward = side == .left ? dx : -dx
            if max(abs(dx), dy) > EdgeTabInteraction.clickSlop { hasMoved = true }
            if inward >= EdgeTabInteraction.peekDistance, inward >= dy * EdgeTabInteraction.horizontalRatio {
                isAdmitted = true
            }
            if isAdmitted { peekDistance = max(0, inward) }
        }
    }
}

/// A stationary pointer can arm a preview through a timer tick, since the input
/// that established the candidate does not have to be followed by a drag event.
struct EdgeFlickDwell {
    struct Candidate: Equatable, Sendable {
        let displayKey: String
        let side: EdgeTabInteraction.Side
    }

    static let delay: TimeInterval = 0.150
    private var candidate: Candidate?
    private var deadline: TimeInterval?
    private var pauseOrigin: CGPoint?

    private(set) var preview: Candidate?

    @discardableResult
    mutating func update(candidate next: Candidate?, now: TimeInterval, pointer: CGPoint? = nil) -> Candidate? {
        let startedMoving: Bool
        if let pointer, let pauseOrigin {
            let dx = abs(pointer.x - pauseOrigin.x)
            let dy = abs(pointer.y - pauseOrigin.y)
            startedMoving = max(dx, dy) > EdgeTabInteraction.clickSlop
        } else {
            startedMoving = pointer != nil && pauseOrigin == nil
        }
        if candidate != next || startedMoving {
            candidate = next
            deadline = next.map { _ in now + Self.delay }
            pauseOrigin = next == nil ? nil : pointer
            preview = nil
        }
        if let deadline, now >= deadline { preview = candidate }
        return preview
    }

    mutating func finish(candidate: Candidate?, now: TimeInterval, pointer: CGPoint? = nil) -> Candidate? {
        defer { reset() }
        guard preview != nil else { return nil }
        return update(candidate: candidate, now: now, pointer: pointer)
    }

    mutating func reset() {
        candidate = nil
        deadline = nil
        pauseOrigin = nil
        preview = nil
    }
}

/// Layout drafts are coordinates only. The adapter may persist the one intent
/// returned by finish. Esc, an interruption and topology updates call cancel.
struct EdgeRankDrag {
    enum Operation: Equatable {
        case column(EdgeTabInteraction.Side)
        case item(UUID)
    }

    struct Intent: Equatable {
        let displayKey: String
        let operation: Operation
        let verticalDelta: CGFloat
    }

    let displayKey: String
    let operation: Operation
    private let origin: CGPoint
    private var isActive = true

    init(displayKey: String, operation: Operation, origin: CGPoint) {
        self.displayKey = displayKey
        self.operation = operation
        self.origin = origin
    }

    func update(to point: CGPoint) -> Intent? {
        guard isActive else { return nil }
        return Intent(displayKey: displayKey, operation: operation, verticalDelta: point.y - origin.y)
    }

    mutating func finish(at point: CGPoint) -> Intent? {
        defer { cancel() }
        guard let final = update(to: point), abs(final.verticalDelta) > EdgeTabInteraction.clickSlop else { return nil }
        return final
    }

    mutating func cancel() { isActive = false }
}
