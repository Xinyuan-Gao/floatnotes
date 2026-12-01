import AppKit

// The scope under test is the production overlay, capture preflight and recovery UI.
// The edge coordinator and settings use inert isolated replacements in this stand-alone executable.
@MainActor
final class EdgeTabs {
    static let shared = EdgeTabs()
    private(set) var active = 0
    func beginCapture() { active += 1 }
    func endCapture() { active -= 1 }
}

@MainActor
final class Settings {
    static let shared = Settings()
    var hideInScreenShare = false
    var windowSharingType: NSWindow.SharingType { .readOnly }
}

@main
enum NativeCaptureCheck {
    @MainActor
    static func main() async {
        guard CommandLine.arguments.contains("--synthetic-wp05") else { exit(99) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let view = CaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 500, height: 420))
        var started = 0
        var confirmed: [CGRect?] = []
        view.onStart = { started += 1; return true }
        view.onFinish = { confirmed.append($0) }
        view.route(.leftMouseDown, at: .init(x: 250, y: 220), clickCount: 1)
        view.route(.leftMouseDragged, at: .init(x: 700, y: 560), clickCount: 1)
        view.route(.leftMouseUp, at: .init(x: 720, y: 600), clickCount: 1)
        require(view.currentSelection == CGRect(x: 250, y: 220, width: 250, height: 200),
                "native overlay constrains cross-screen drag")
        require(view.isBoundaryLimited, "boundary feedback flag set after crossing")
        require(confirmed.isEmpty, "drag release doesn't trigger pixels")
        view.route(.leftMouseDown, at: .init(x: 280, y: 280), clickCount: 1)
        view.route(.leftMouseDragged, at: .init(x: -10, y: 300), clickCount: 1)
        view.route(.leftMouseUp, at: .init(x: -30, y: 415), clickCount: 1)
        require(view.currentSelection == CGRect(x: 0, y: 220, width: 250, height: 200),
                "move stays within the original screen and preserves size")
        require(view.isBoundaryLimited, "move edge is indicated")
        view.route(.leftMouseDown, at: .init(x: 250, y: 220), clickCount: 1)
        view.route(.leftMouseDragged, at: .init(x: 900, y: -80), clickCount: 1)
        view.route(.leftMouseUp, at: .init(x: 520, y: -8), clickCount: 1)
        require(view.currentSelection == CGRect(x: 0, y: 0, width: 500, height: 420),
                "resizing retains the screen bounds and respects the actual mouse-up")
        require(view.isBoundaryLimited, "handle resize shows boundary")
        view.confirmCurrentSelection()
        require(confirmed.count == 1 && confirmed[0] == view.bounds && started == 3,
                "explicit confirmation emits exactly one selection")

        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var selectionCount = 0
        let displayed = CaptureOverlay.shared.beginSelection { selection in
            if selection != nil { selectionCount += 1 }
        }
        require(displayed && EdgeTabs.shared.active == 1, "production window overlay enters capture scope")
        require(NSApp.windows.filter({ $0 is CaptureOverlayWindow && $0.isVisible }).allSatisfy {
            ($0.styleMask.contains(.nonactivatingPanel))
        }, "overlay surfaces are nonactivating")
        CaptureOverlay.shared.cancel()
        require(!CaptureOverlay.shared.isActive && selectionCount == 0 && EdgeTabs.shared.active == 0,
                "cancel tears down scope and produces no capture selection")

        var confirmedCapture: CaptureSelection?
        require(CaptureOverlay.shared.beginSelection { confirmedCapture = $0 },
                "second real overlay starts without changing captured geometry")
        CaptureOverlay.shared.simulateSelection(CGRect(x: 20, y: 20, width: 40, height: 40))
        CaptureOverlay.shared.simulateConfirm()
        guard let confirmedCapture else { fail("confirmed overlay did not freeze capture selection") }
        require(confirmedCapture.display.frame.contains(confirmedCapture.cocoaRect)
                    && confirmedCapture.isCurrent(among: ScreenCapture.currentDisplays())
                    && confirmedCapture.pixelWidth == Int(40 * confirmedCapture.display.scale)
                    && !CaptureOverlay.shared.isActive && EdgeTabs.shared.active == 0,
                "production overlay freezes its original display and physical crop, then orders out")

        var recoveryActions: [String] = []
        CaptureRecoveryPanel.show(.permissionDenied, canReuse: true,
            retry: { recoveryActions.append("retry") }, reuse: { recoveryActions.append("reuse") },
            importImage: { recoveryActions.append("import") }, authorize: { recoveryActions.append("authorize") })
        guard let panel = NSApp.windows.first(where: { $0 is CaptureRecoveryPanel && $0.isVisible }) else {
            fail("recoverable permission failure panel not visible")
        }
        let buttons = subviews(panel.contentView).compactMap { $0 as? NSButton }
        require(panel.styleMask.contains(.nonactivatingPanel) && buttons.map(\.title).contains("重截") &&
                buttons.map(\.title).contains("导入本地图片…") && buttons.map(\.title).contains("授权…"),
                "failed capture presents nonactivating retry, reuse, import and authorization actions")
        guard let reuse = buttons.first(where: { $0.title == "复用已有钉图" }) else { fail("reuse action missing") }
        reuse.performClick(nil)
        require(recoveryActions == ["reuse"] && !panel.isVisible, "recovery has no automatic capture or import")
        require(NSWorkspace.shared.frontmostApplication?.processIdentifier == before,
                "capture cancel and recovery UI leave the original frontmost process intact")

        if let display = ScreenCapture.currentDisplays().first,
           let capture = CaptureSelection(display: display, cocoaRect: display.frame.insetBy(dx: 15, dy: 15)),
           let current = MeetingPrivacyShield.presentationGeneration {
            let result = await withCheckedContinuation { continuation in
                ScreenCapture.capture(selection: capture, consentGeneration: current &+ 1) {
                    continuation.resume(returning: $0)
                }
            }
            require((try? result.get()) == nil && (try? result.getFailure()) == .protected,
                    "stale WP04 generation rejected before ScreenCaptureKit and pixel reads")
        } else {
            fail("capture fixture requires a display and its own ordinary preference domain")
        }
        print("PASS native capture route, cancellation, recovery and privacy gate without screen capture")
    }

    @MainActor private static func subviews(_ node: NSView?) -> [NSView] {
        guard let node else { return [] }
        return [node] + node.subviews.flatMap { subviews($0) }
    }

    private static func require(_ passed: Bool, _ label: String) {
        guard passed else { fail(label) }
        print("PASS " + label)
    }

    private static func fail(_ label: String) -> Never {
        print("FAIL " + label)
        exit(2)
    }
}

private extension Result {
    func getFailure() throws -> Failure {
        switch self {
        case .failure(let error): return error
        case .success: throw CocoaError(.fileReadUnknown)
        }
    }
}
