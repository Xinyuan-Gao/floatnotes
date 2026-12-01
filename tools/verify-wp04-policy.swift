import CoreGraphics
import Foundation

@main
struct VerifyWP04Policy {
    typealias Policy = TeleprompterPrivacyPolicy

    static let primary = Policy.Display(id: 42,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 45, width: 1512, height: 900), scale: 2)
    static let secondary = Policy.Display(id: 74,
        frame: CGRect(x: -1920, y: -100, width: 1920, height: 1080),
        visibleFrame: CGRect(x: -1920, y: -50, width: 1920, height: 1000), scale: 1)
    static let pair = Policy.Topology(displays: [primary, secondary], primaryID: 42, isMirrored: false)
    static let reversedPair = Policy.Topology(displays: [secondary, primary], primaryID: 42, isMirrored: false)
    static let target = Policy.Placement(displayID: 74, frame: CGRect(x: -1160, y: 464, width: 450, height: 450), level: 3)
    static let mainTarget = Policy.Placement(displayID: 42, frame: CGRect(x: 528, y: 464, width: 450, height: 450), level: 3)
    static let now: TimeInterval = 120

    static func check(_ condition: @autoclosure () -> Bool, _ detail: String) {
        guard condition() else { fatalError(detail) }
    }

    static func candidate(_ path: Policy.SharePath = .windowOrTab, placement: Policy.Placement = target) -> (Policy, Policy.Verification) {
        var policy = Policy()
        policy.beginSession()
        let verification = policy.beginVerification(path: path, placement: placement, topology: pair, now: now)
        check(verification != nil, "fixture could not start verification")
        return (policy, verification!)
    }

    static func verified(_ path: Policy.SharePath = .windowOrTab,
                         placement: Policy.Placement = target) -> (Policy, Policy.Verification) {
        var (policy, verification) = candidate(path, placement: placement)
        check(policy.confirm(verification, liveClear: true, recordingClear: true, topology: pair,
                             placement: placement, now: now + 10), "fixture could not confirm verification")
        return (policy, verification)
    }

    static func main() throws {
        var launch = Policy()
        check(launch.state == .protected && !launch.isSessionActive && !launch.blocksSensitiveSurfaces,
              "application starts protected but ordinary note use is independent")
        check(launch.beginVerification(path: .windowOrTab, placement: target, topology: pair, now: now) == nil,
              "verification cannot precede session")
        check(!Policy.isStrictModeEnabled && Policy.strictAllowlistedCombinationCount == 0,
              "strict enablement is absent")
        print("PASS default protection, ordinary app independence, zero strict combinations")

        var (pending, ticket) = candidate()
        check(pending.state == .protected && pending.blocksSensitiveSurfaces && pending.isSessionActive,
              "pre-confirmation keeps original surfaces suppressed")
        check(pending.validateVerification(ticket, topology: reversedPair, placement: target, now: now + 1),
              "test card is usable with exact canonical topology")
        check(!pending.validate(topology: pair, placement: target, now: now + 1),
              "no rendering before approval")
        check(!pending.confirm(ticket, liveClear: true, recordingClear: false, topology: pair, placement: target, now: now + 1),
              "live alone must not approve")
        check(pending.state == .protected && pending.verification == nil, "failed check invalidates test card")
        var (recordingOnly, rTicket) = candidate()
        check(!recordingOnly.confirm(rTicket, liveClear: false, recordingClear: true, topology: pair,
                                     placement: target, now: now + 1), "recording alone must not approve")
        print("PASS test card is protected and live plus recording are both required")

        var (window, windowTicket) = verified()
        check(window.blocksSensitiveSurfaces && window.isSessionActive, "only teleprompter exception while local")
        if case .local(let permitted) = window.state {
            check(permitted.path == .windowOrTab && permitted.placement == target && permitted.topology == pair,
                  "wrong route or target attached to local grant")
            check(permitted.sessionID == windowTicket.sessionID && permitted.verificationID == windowTicket.id,
                  "wrong proof identifier attached to local grant")
        } else {
            fatalError("explicit approved verification did not produce local state")
        }
        check(window.validate(topology: reversedPair, placement: target, now: now + 11), "stable display order must not matter")
        check(!window.confirm(windowTicket, liveClear: true, recordingClear: true, topology: pair,
                              placement: target, now: now + 12), "a consumed ticket cannot extend a lease")
        check(window.validate(topology: pair, placement: target, now: now + 13), "stale callbacks cannot change a current valid grant")
        window.endSession()
        check(window.state == .protected && !window.isSessionActive && !window.blocksSensitiveSurfaces,
              "explicit ordinary-use return clears grant")
        print("PASS single-use window or tab verification, topology canonicalization and explicit ordinary return")

        var (otherDisplay, _) = verified(.otherDisplay(sharedDisplayID: 42))
        check(otherDisplay.validate(topology: pair, placement: target, now: now + 11), "separate verified display should permit content")
        otherDisplay.invalidate(.sharingSourceChanged)
        check(otherDisplay.beginVerification(path: .otherDisplay(sharedDisplayID: 74), placement: target,
                                             topology: pair, now: now + 11) == nil, "same-screen entire-display route must be rejected")
        check(otherDisplay.beginVerification(path: .otherDisplay(sharedDisplayID: 87), placement: target,
                                             topology: pair, now: now + 11) == nil, "unknown shared display must be rejected")
        check(otherDisplay.beginVerification(path: .otherDisplay(sharedDisplayID: 42), placement: target,
                                             topology: .init(displays: [secondary], primaryID: 74, isMirrored: false),
                                             now: now + 11) == nil, "a missing second display cannot be verified")
        print("PASS separate-display route requires two distinct current logical screens")

        var (superseded, staleTicket) = candidate()
        let freshTicket = superseded.beginVerification(path: .otherDisplay(sharedDisplayID: 42), placement: target,
                                                       topology: pair, now: now + 1)!
        check(freshTicket.id != staleTicket.id && freshTicket.sessionID == staleTicket.sessionID, "route change creates new challenge")
        check(!superseded.confirm(staleTicket, liveClear: true, recordingClear: true, topology: pair,
                                  placement: target, now: now + 2), "old request must never authorize new route")
        check(superseded.verification == freshTicket, "stale callback must not discard new challenge")
        superseded.endSession()
        superseded.beginSession()
        let newSessionTicket = superseded.beginVerification(path: .windowOrTab, placement: target, topology: pair, now: now + 3)!
        check(newSessionTicket.sessionID != staleTicket.sessionID, "explicit session reset needs fresh nonce")
        check(!superseded.confirm(freshTicket, liveClear: true, recordingClear: true, topology: pair,
                                  placement: target, now: now + 4), "ticket is confined to original session")
        check(superseded.verification == newSessionTicket, "old sessions must not affect current challenge")
        print("PASS stale route, duplicate callback and old-session proof rejected")

        let mismatches: [Policy.Placement] = [
            mainTarget,
            .init(displayID: target.displayID, frame: target.frame.offsetBy(dx: 1, dy: 0), level: target.level),
            .init(displayID: target.displayID, frame: target.frame, level: target.level + 1)
        ]
        for changedPlacement in mismatches {
            var (trial, t) = candidate()
            check(!trial.confirm(t, liveClear: true, recordingClear: true, topology: pair,
                                 placement: changedPlacement, now: now + 1), "test card and content must use identical placement")
            check(trial.state == .protected && trial.verification == nil, "mismatch invalidates challenged placement")
            var (local, _) = verified()
            check(!local.validate(topology: pair, placement: changedPlacement, now: now + 11),
                  "render cannot move or change level after confirmation")
            check(local.state == .protected && local.blocksSensitiveSurfaces, "unsafe display change leaves protection active")
        }
        print("PASS exact frame, display and window level binding before and after approval")

        let zoomed = Policy.Display(id: secondary.id, frame: secondary.frame, visibleFrame: secondary.visibleFrame, scale: 2)
        let dockShift = Policy.Display(id: secondary.id, frame: secondary.frame, visibleFrame: secondary.visibleFrame.insetBy(dx: 0, dy: 2), scale: 1)
        let changedTopologies: [Policy.Topology] = [
            .init(displays: [primary], primaryID: 42, isMirrored: false),
            .init(displays: [primary, secondary], primaryID: 74, isMirrored: false),
            .init(displays: [primary, secondary], primaryID: 42, isMirrored: true),
            .init(displays: [primary, zoomed], primaryID: 42, isMirrored: false),
            .init(displays: [primary, dockShift], primaryID: 42, isMirrored: false),
            .init(displays: [primary, secondary, primary], primaryID: 42, isMirrored: false),
            .init(displays: [primary, secondary], primaryID: 999, isMirrored: false)
        ]
        for changed in changedTopologies {
            var (trial, t) = candidate()
            check(!trial.validateVerification(t, topology: changed, placement: target, now: now + 1),
                  "test card must be removed when snapshot changes")
            var (local, _) = verified()
            check(!local.validate(topology: changed, placement: target, now: now + 11),
                  "screen or topology changes must retract local rendering")
            check(!local.validate(topology: pair, placement: target, now: now + 12),
                  "returning topology cannot show previous content automatically")
        }
        print("PASS unplug, main switch, mirror, scale, Dock and invalid topology never migrate content")

        for boundary in Policy.Boundary.allCases {
            var (attempt, t) = candidate()
            attempt.invalidate(boundary)
            check(!attempt.confirm(t, liveClear: true, recordingClear: true, topology: pair,
                                   placement: target, now: now + 11), "boundary revoked pending attempt: \(boundary)")
            var (local, _) = verified()
            local.invalidate(boundary)
            check(local.state == .protected && local.isSessionActive && local.blocksSensitiveSurfaces,
                  "boundary failed closed: \(boundary)")
            check(!local.validate(topology: pair, placement: target, now: now + 11),
                  "first-frame admission failed to suppress invalidated state: \(boundary)")
        }
        print("PASS every privacy boundary invalidates pending and confirmed display, including emergency, lock, sleep and Space")

        var (expiring, eTicket) = candidate()
        check(!expiring.confirm(eTicket, liveClear: true, recordingClear: true, topology: pair,
                                placement: target, now: eTicket.expiresAt), "half-open candidate deadline")
        var (lease, _) = verified()
        if case .local(let permitted) = lease.state {
            check(lease.validate(topology: pair, placement: target, now: permitted.expiresAt - 0.01),
                  "wait until exact deadline")
            check(!lease.validate(topology: pair, placement: target, now: permitted.expiresAt), "half-open local deadline")
        } else {
            fatalError("expected authorized local state")
        }
        var (clock, _) = verified()
        check(!clock.validate(topology: pair, placement: target, now: .nan), "invalid monotonic sample fails closed")
        var (candidateClock, cTicket) = candidate()
        check(!candidateClock.validateVerification(cTicket, topology: pair, placement: target, now: now - 1),
              "backwards candidate clock rejected")
        print("PASS bounded monotonic lifetimes and invalid clock fail closed")

        var geometry = Policy()
        geometry.beginSession()
        let outside = Policy.Placement(displayID: target.displayID, frame: target.frame.offsetBy(dx: 950, dy: 4), level: target.level)
        let invalid = Policy.Placement(displayID: target.displayID, frame: .null, level: target.level)
        check(geometry.beginVerification(path: .windowOrTab, placement: outside, topology: pair, now: now) == nil,
              "projection must be wholly within supplied display")
        check(geometry.beginVerification(path: .windowOrTab, placement: invalid, topology: pair, now: now) == nil,
              "null or empty projection cannot be approved")
        print("PASS out-of-bounds and invalid native geometry rejected")

        let sharedCoordinates = Policy.Display(id: secondary.id, frame: primary.frame,
                                               visibleFrame: primary.visibleFrame, scale: secondary.scale)
        let ambiguous = Policy.Topology(displays: [primary, sharedCoordinates], primaryID: 42, isMirrored: false)
        check(geometry.beginVerification(path: .windowOrTab, placement: mainTarget, topology: ambiguous, now: now) == nil,
              "overlapping logical target coordinates cannot establish a single owning screen")
        let mirrored = Policy.Topology(displays: [primary, secondary], primaryID: 42, isMirrored: true)
        check(geometry.beginVerification(path: .windowOrTab, placement: mainTarget, topology: mirrored, now: now) == nil,
              "a known mirror topology may not begin verification")
        print("PASS ambiguous or mirrored target ownership is rejected before any test card")


        let roots = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0, isDirectory: true) }
        if !roots.isEmpty { try verifyPrivacyCopy(roots) }
    }

    private static func verifyPrivacyCopy(_ roots: [URL]) throws {
        let prohibitedClaims = [
            "仅你可见", "僅你可見", "仅自己可见", "僅自己可見", "对方看不到", "對方看不到",
            "只有你可见", "只有你可見", "only visible to you", "visible only to you", "hidden from screen share",
            "only you can see", "invisible to participants"
        ]
        let extensions: Set<String> = ["swift", "strings", "stringsdict", "xcstrings", "js", "jsx", "html"]
        var count = 0
        for root in roots {
            let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            let copy = files.filter { extensions.contains(URL(fileURLWithPath: $0).pathExtension) }
            check(!copy.isEmpty, "privacy copy check found no files in \(root.path)")
            for path in copy {
                let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                let normalized = source.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
                for phrase in prohibitedClaims {
                    check(!normalized.contains(phrase), "unsupported strict display wording in \(path)")
                }
            }
            count += copy.count
        }
        print("PASS privacy copy in \(count) files, Simplified Chinese / Traditional Chinese / English matches = 0")
    }
}
