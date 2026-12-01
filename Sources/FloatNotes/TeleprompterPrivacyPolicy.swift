import CoreGraphics
import Foundation

/// In-memory authorization for one presentation. The caller supplies current native
/// geometry and closes sensitive surfaces before changing any window content.
struct TeleprompterPrivacyPolicy: Sendable {
    struct Display: Equatable, Sendable {
        let id: UInt32
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
    }

    struct Topology: Equatable, Sendable {
        let displays: [Display]
        let primaryID: UInt32
        let isMirrored: Bool

        init(displays: [Display], primaryID: UInt32, isMirrored: Bool) {
            self.displays = displays.sorted { $0.id < $1.id }
            self.primaryID = primaryID
            self.isMirrored = isMirrored
        }

        fileprivate func admits(_ placement: Placement, for path: SharePath) -> Bool {
            guard !isMirrored,
                  Set(displays.map(\.id)).count == displays.count,
                  displays.allSatisfy({ display in
                      display.id != 0 && display.frame.hasUsableEdges && display.visibleFrame.hasUsableEdges
                          && display.frame.contains(display.visibleFrame) && display.scale.isFinite && display.scale > 0
                  }),
                  displays.contains(where: { $0.id == primaryID }),
                  let target = displays.first(where: { $0.id == placement.displayID }),
                  placement.frame.hasUsableEdges, target.visibleFrame.contains(placement.frame),
                  !displays.contains(where: {
                      $0.id != target.id && $0.frame.intersection(placement.frame).hasUsableEdges
                  }) else {
                return false
            }
            switch path {
            case .windowOrTab:
                return true
            case .otherDisplay(let sharedDisplayID):
                return sharedDisplayID != target.id && displays.contains(where: { $0.id == sharedDisplayID })
            }
        }
    }

    struct Placement: Equatable, Sendable {
        let displayID: UInt32
        let frame: CGRect
        let level: Int
    }

    enum SharePath: Equatable, Sendable {
        case windowOrTab
        case otherDisplay(sharedDisplayID: UInt32)
    }

    enum Boundary: CaseIterable, Equatable, Sendable {
        case emergency
        case screenLocked
        case sleeping
        case displayDisconnected
        case mirrorChanged
        case mainDisplayChanged
        case spaceChanged
        case displayConfigurationChanged
        case placementChanged
        case sharingSourceChanged
        case unknownSource
        case sameDisplay
        case region
        case allDisplays
        case verificationExpired
        case receiverCheckFailed
        case libraryChanged
    }

    struct Verification: Equatable, Sendable {
        let id: UUID
        let sessionID: UUID
        let path: SharePath
        let placement: Placement
        let topology: Topology
        fileprivate let startedAt: TimeInterval
        let expiresAt: TimeInterval
    }

    struct LocalDisplay: Equatable, Sendable {
        let verificationID: UUID
        let sessionID: UUID
        let path: SharePath
        let placement: Placement
        let topology: Topology
        fileprivate let confirmedAt: TimeInterval
        let expiresAt: TimeInterval
    }

    enum State: Equatable, Sendable {
        case protected
        case local(LocalDisplay)
        case strict
    }

    static let strictAllowlistedCombinationCount = 0
    static let isStrictModeEnabled = false
    static let verificationLifetime: TimeInterval = 5 * 60
    static let localDisplayLifetime: TimeInterval = 15 * 60

    private(set) var sessionID: UUID?
    private(set) var verification: Verification?
    private(set) var state: State = .protected
    private(set) var lastBoundary: Boundary?

    var isSessionActive: Bool { sessionID != nil }

    /// Ordinary surfaces remain suppressed even while the explicitly authorized
    /// panel shows local text. A boundary does not reopen ordinary surfaces.
    var blocksSensitiveSurfaces: Bool { isSessionActive }

    @discardableResult
    mutating func beginSession() -> UUID {
        let id = UUID()
        sessionID = id
        resetAuthorization()
        return id
    }

    mutating func endSession() {
        sessionID = nil
        resetAuthorization()
    }

    mutating func invalidate(_ boundary: Boundary) {
        resetAuthorization()
        lastBoundary = boundary
    }

    mutating func beginVerification(path: SharePath, placement: Placement, topology: Topology,
                                    now: TimeInterval) -> Verification? {
        guard let sessionID else { return nil }
        invalidate(.sharingSourceChanged)
        let expiry = now + Self.verificationLifetime
        guard Self.validTime(now, from: 0, until: expiry), topology.admits(placement, for: path) else { return nil }
        let attempt = Verification(id: UUID(), sessionID: sessionID, path: path, placement: placement,
                                   topology: topology, startedAt: now, expiresAt: expiry)
        verification = attempt
        return attempt
    }

    /// Checks the original test card before presenting or accepting receiver feedback.
    /// A delayed callback cannot clear a later, unrelated attempt.
    mutating func validateVerification(_ attempt: Verification, topology: Topology, placement: Placement,
                                       now: TimeInterval) -> Bool {
        guard sessionID == attempt.sessionID, verification == attempt else { return false }
        return validateBinding(topology: topology, placement: placement, now: now,
                               expectedTopology: attempt.topology, expectedPlacement: attempt.placement,
                               since: attempt.startedAt, expiresAt: attempt.expiresAt)
    }

    mutating func confirm(_ attempt: Verification, liveClear: Bool, recordingClear: Bool,
                          topology: Topology, placement: Placement, now: TimeInterval) -> Bool {
        guard validateVerification(attempt, topology: topology, placement: placement, now: now) else { return false }
        guard liveClear, recordingClear else {
            invalidate(.receiverCheckFailed)
            return false
        }
        let expiry = now + Self.localDisplayLifetime
        guard Self.validTime(now, from: 0, until: expiry) else {
            invalidate(.verificationExpired)
            return false
        }
        verification = nil
        lastBoundary = nil
        state = .local(LocalDisplay(verificationID: attempt.id, sessionID: attempt.sessionID, path: attempt.path,
                                    placement: placement, topology: topology, confirmedAt: now, expiresAt: expiry))
        return true
    }

    /// Call before the first frame and subsequent content updates, with the actual
    /// window frame and level. The restored topology never resurrects a grant.
    mutating func validate(topology: Topology, placement: Placement, now: TimeInterval) -> Bool {
        guard case .local(let permitted) = state, sessionID == permitted.sessionID else { return false }
        return validateBinding(topology: topology, placement: placement, now: now,
                               expectedTopology: permitted.topology, expectedPlacement: permitted.placement,
                               since: permitted.confirmedAt, expiresAt: permitted.expiresAt)
    }

    private mutating func validateBinding(topology: Topology, placement: Placement, now: TimeInterval,
                                          expectedTopology: Topology, expectedPlacement: Placement,
                                          since start: TimeInterval, expiresAt: TimeInterval) -> Bool {
        guard Self.validTime(now, from: start, until: expiresAt) else {
            invalidate(.verificationExpired)
            return false
        }
        guard topology == expectedTopology else {
            invalidate(.displayConfigurationChanged)
            return false
        }
        guard placement == expectedPlacement else {
            invalidate(.placementChanged)
            return false
        }
        return true
    }

    private mutating func resetAuthorization() {
        state = .protected
        verification = nil
        lastBoundary = nil
    }

    private static func validTime(_ now: TimeInterval, from start: TimeInterval, until end: TimeInterval) -> Bool {
        now.isFinite && end.isFinite && now >= start && now < end
    }
}

private extension CGRect {
    var hasUsableEdges: Bool {
        origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
            && size.width > 0 && size.height > 0 && maxX.isFinite && maxY.isFinite
    }
}
