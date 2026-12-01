import AppKit

@main
struct ShieldCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let identifier = "com.xy.floatnotes.wp04-check.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: identifier)!
        defer { isolated.removePersistentDomain(forName: identifier) }
        let shield = MeetingPrivacyShield(defaults: isolated)
        let window = MeetingSensitivePanel(
            contentRect: NSRect(x: 200, y: 200, width: 220, height: 100),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "SYNTHETIC_PRIVATE_TITLE"
        window.setAccessibilityTitle(window.title)
        window.setAccessibilityLabel(window.title)
        let sentinel = NSTextField(labelWithString: "SYNTHETIC_PRIVATE_BODY")
        window.contentView?.addSubview(sentinel)
        window.orderFrontRegardless()
        precondition(window.isVisible)

        let safe = NSPanel(contentRect: window.frame, styleMask: [.nonactivatingPanel],
                           backing: .buffered, defer: false)
        safe.orderFrontRegardless()
        shield.exempt(safe)
        shield.protect()
        precondition(!window.isVisible && window.title.isEmpty)
        precondition(window.isAccessibilityHidden() && window.contentView?.isHidden == true)
        precondition(window.animationBehavior == .none && safe.isVisible)
        precondition(MeetingPrivacyShield(defaults: isolated).isProtected)
        shield.updateSensitiveTitle("SYNTHETIC_RENAMED_TITLE", for: window)
        precondition(window.title.isEmpty && (window.accessibilityTitle() ?? "").isEmpty && window.isAccessibilityHidden())
        shield.resume()
        precondition(window.title == "SYNTHETIC_RENAMED_TITLE" && !window.isVisible)
        precondition(window.accessibilityTitle() == window.title && window.accessibilityLabel() == window.title)
        precondition(window.contentView?.isHidden == false)
        precondition(!MeetingPrivacyShield(defaults: isolated).isProtected)
        safe.orderOut(nil)
        window.close()
        print("PASS synchronous suppression, title and AX redaction including delayed rename, neutral panel exemption, restart latch and manual recovery")
    }
}
