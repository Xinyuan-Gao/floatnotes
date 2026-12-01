import AppKit

/// Presentation gate for FloatNotes-owned surfaces. A protected restart keeps the
/// gate closed, while all grants and manuscript content remain memory-only.
@MainActor
final class MeetingPrivacyShield {
    static let shared = MeetingPrivacyShield(defaults: .standard)
    private static let restartKey = "meetingPrivacyProtectionLatched"
    private let defaults: UserDefaults
    private let exemptWindows = NSHashTable<NSWindow>.weakObjects()
    private let trackedMenus = NSHashTable<NSMenu>.weakObjects()
    private var hidden: [ObjectIdentifier: HiddenWindow] = [:]

    private(set) var isProtected: Bool
    private(set) var generation: UInt64 = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isProtected = defaults.bool(forKey: Self.restartKey)
    }

    /// The existing window APIs are main-thread entry points. Fail closed if a
    /// background task attempts presentation directly.
    nonisolated static var allowsSensitivePresentation: Bool {
        presentationGeneration != nil
    }

    nonisolated static var presentationGeneration: UInt64? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { shared.isProtected ? nil : shared.generation }
    }

    func admit(_ window: NSWindow) -> Bool {
        guard isProtected else { return true }
        hide(window, preserveForNormalUse: true)
        return false
    }

    /// Editor save/rename completion can arrive after protection began.
    func updateSensitiveTitle(_ title: String, for window: NSWindow) {
        if isProtected {
            hide(window, preserveForNormalUse: true)
            hidden[ObjectIdentifier(window)]?.updateTitle(title)
        } else {
            window.title = title
        }
    }

    func exempts(_ window: NSWindow) -> Bool { exemptWindows.contains(window) }
    func exempt(_ window: NSWindow) { exemptWindows.add(window) }

    func track(_ menu: NSMenu) { trackedMenus.add(menu) }
    func stopTracking(_ menu: NSMenu) { trackedMenus.remove(menu) }

    func protect() {
        if !isProtected {
            isProtected = true
            generation &+= 1
        }
        for menu in trackedMenus.allObjects { menu.cancelTrackingWithoutAnimation() }
        // Order out synchronously, then remove the AX tree and metadata from
        // already-created windows. Sheets and modal previews are cancelled.
        let modal = NSApp.modalWindow
        let windows = NSApp.windows.filter { !exempts($0) }
        for window in windows {
            hide(window, preserveForNormalUse: window.sheetParent == nil && window !== modal)
        }
        for window in windows {
            if let parent = window.sheetParent { parent.endSheet(window, returnCode: .cancel) }
        }
        if let modal, !exempts(modal) { NSApp.stopModal(withCode: .cancel) }
        if !defaults.bool(forKey: Self.restartKey) { defaults.set(true, forKey: Self.restartKey) }
    }

    private func hide(_ window: NSWindow, preserveForNormalUse: Bool) {
        let key = ObjectIdentifier(window)
        if preserveForNormalUse, hidden[key]?.window !== window { hidden[key] = HiddenWindow(window) }
        window.animationBehavior = .none
        if window.isVisible { window.orderOut(nil) }
        window.title = ""
        window.setAccessibilityLabel(nil)
        window.setAccessibilityTitle(nil)
        window.setAccessibilityHidden(true)
        window.contentView?.isHidden = true
    }

    /// Explicitly ending the session restores existing window definitions only.
    /// The user opens any ordinary window again through its normal entry point.
    func resume() {
        guard isProtected else { return }
        for item in hidden.values { item.restore() }
        hidden.removeAll()
        defaults.removeObject(forKey: Self.restartKey)
        generation &+= 1
        isProtected = false
    }

    private final class HiddenWindow {
        weak var window: NSWindow?
        private var title: String
        private var accessibilityLabel: String?
        private var accessibilityTitle: String?
        private let accessibilityHidden: Bool
        private let contentHidden: Bool
        private let animation: NSWindow.AnimationBehavior
        private weak var content: NSView?

        @MainActor init(_ window: NSWindow) {
            self.window = window
            title = window.title
            accessibilityLabel = window.accessibilityLabel()
            accessibilityTitle = window.accessibilityTitle()
            accessibilityHidden = window.isAccessibilityHidden()
            contentHidden = window.contentView?.isHidden ?? false
            content = window.contentView
            animation = window.animationBehavior
        }

        func updateTitle(_ title: String) {
            if accessibilityLabel == self.title { accessibilityLabel = title }
            if accessibilityTitle == self.title { accessibilityTitle = title }
            self.title = title
        }

        @MainActor func restore() {
            guard let window else { return }
            window.title = title
            window.setAccessibilityLabel(accessibilityLabel)
            window.setAccessibilityTitle(accessibilityTitle)
            window.setAccessibilityHidden(accessibilityHidden)
            content?.isHidden = contentHidden
            window.animationBehavior = animation
        }
    }
}

/// Catch reopening or reordering at the actual AppKit presentation entry point
/// in addition to checking actions before building sensitive views.
class MeetingSensitiveWindow: NSWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        guard place == .out || MeetingPrivacyShield.shared.admit(self) else { return }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFront(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderFront(sender)
    }

    override func orderFrontRegardless() {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderFrontRegardless()
    }

    override func orderBack(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderBack(sender)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.makeKeyAndOrderFront(sender)
    }

    override func makeKey() {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.makeKey()
    }

    override func deminiaturize(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.deminiaturize(sender)
    }
}

class MeetingSensitivePanel: NSPanel {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        guard place == .out || MeetingPrivacyShield.shared.admit(self) else { return }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFront(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderFront(sender)
    }

    override func orderFrontRegardless() {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderFrontRegardless()
    }

    override func orderBack(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.orderBack(sender)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.makeKeyAndOrderFront(sender)
    }

    override func makeKey() {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.makeKey()
    }

    override func deminiaturize(_ sender: Any?) {
        guard MeetingPrivacyShield.shared.admit(self) else { return }
        super.deminiaturize(sender)
    }
}


extension NSAlert {
    /// Cancel even when protection was entered and then explicitly ended while
    /// a nested AppKit run loop was processing the dialog.
    func runMeetingSensitiveModal() -> NSApplication.ModalResponse {
        guard let generation = MeetingPrivacyShield.presentationGeneration else { return .cancel }
        let response = runModal()
        return MeetingPrivacyShield.presentationGeneration == generation ? response : .cancel
    }

    func beginMeetingSensitiveSheet(for window: NSWindow,
                                    completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        guard let generation = MeetingPrivacyShield.presentationGeneration else { return }
        beginSheetModal(for: window) { response in
            guard MeetingPrivacyShield.presentationGeneration == generation else { return }
            completion?(response)
        }
    }
}

extension NSSavePanel {
    func runMeetingSensitiveModal() -> NSApplication.ModalResponse {
        guard let generation = MeetingPrivacyShield.presentationGeneration else { return .cancel }
        let response = runModal()
        return MeetingPrivacyShield.presentationGeneration == generation ? response : .cancel
    }
}
