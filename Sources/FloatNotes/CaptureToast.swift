import AppKit

/// 屏幕底部的轻量提示，淡入 → 停留 → 淡出。
///
/// 刻意做成**不抢焦点**（`.nonactivatingPanel` + 不激活 App），
/// 否则每次划词都把焦点从文章上抢走，就等于没解决"打断阅读"这个问题。
final class CaptureToast {

    static let shared = CaptureToast()

    private(set) var panel: NSPanel?
    private var view: ToastView?
    private var dismissWork: DispatchWorkItem?
    private var presentationID = 0

    func show(_ text: String, accent: NSColor = .systemGreen,
              onClick: (() -> Void)? = nil) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        dismissWork?.cancel()
        presentationID += 1

        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let view else { return }
        view.update(text, accent: accent, actionable: onClick != nil) { [weak self] in
            self?.hide()
            onClick?()
        }

        position(panel, view: view)

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in self?.hide() }
        dismissWork = work
        let duration: TimeInterval = view.status == .success ? 1.9 : 3.2
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// 自检 / 调试用
    var isShowing: Bool { panel?.isVisible ?? false }

    func applySharingSetting() {
        panel?.sharingType = Settings.shared.windowSharingType
    }

    func hide() {
        dismissWork?.cancel()
        guard let panel, panel.isVisible else { return }
        let id = presentationID
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.32
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard self?.presentationID == id else { return }
            panel.orderOut(nil)
        }
    }

    func hideImmediatelyForMeetingPrivacy() {
        presentationID += 1
        dismissWork?.cancel()
        dismissWork = nil
        panel?.animationBehavior = .none
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        view = nil
    }

    private func makePanel() -> NSPanel {
        let p = MeetingSensitivePanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 44),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = false
        p.title = "悬页提示"
        p.sharingType = Settings.shared.windowSharingType

        let v = ToastView(frame: p.contentView?.bounds ?? .zero)
        p.contentView = v
        view = v
        return p
    }

    private func position(_ panel: NSPanel, view: ToastView) {
        let visibleFrame = NSScreen.main?.visibleFrame ?? .zero
        let maximumWidth = visibleFrame.width > 0 ? visibleFrame.width - 32 : 560
        let size = view.preferredSize(maximumWidth: maximumWidth)
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.minY + 76
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
}

/// 胶囊本体
final class ToastView: NSView {

    enum Status {
        case success, warning, error

        init(accent: NSColor) {
            switch accent {
            case .systemRed: self = .error
            case .systemOrange, .systemYellow: self = .warning
            default: self = .success
            }
        }
    }

    private static let minimumWidth: CGFloat = 220
    private static let maximumWidth: CGFloat = 560
    private static let textInsets = NSEdgeInsets(top: 10, left: 38, bottom: 10, right: 16)
    private static let textDrawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    private var message = NSAttributedString(string: "")
    private var accent = NSColor.systemGreen
    private(set) var status = Status.success
    private var actionable = false
    private var onClick: (() -> Void)?

    func update(_ text: String, accent: NSColor, actionable: Bool, onClick: @escaping () -> Void) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        message = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
        self.accent = accent
        self.status = Status(accent: accent)
        self.actionable = actionable
        self.onClick = onClick
        setAccessibilityElement(true)
        setAccessibilityRole(actionable ? .button : .staticText)
        setAccessibilityLabel(text)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func preferredSize(maximumWidth: CGFloat) -> NSSize {
        let inset = Self.textInsets
        let padding = inset.left + inset.right
        let limit = min(Self.maximumWidth, maximumWidth)
        let minimum = min(Self.minimumWidth, limit)
        let width = min(max(minimum, ceil(message.size().width + padding)), limit)
        let height = max(44, ceil(textHeight(forWidth: width - padding) + inset.top + inset.bottom))
        return NSSize(width: width, height: height)
    }

    private func textHeight(forWidth width: CGFloat) -> CGFloat {
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        return message.boundingRect(with: size, options: Self.textDrawingOptions).height
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let radius = min(21, r.height / 2)
        let capsule = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)

        NSColor(calibratedWhite: 0.11, alpha: 0.93).setFill()
        capsule.fill()

        NSColor(calibratedWhite: 1.0, alpha: 0.10).setStroke()
        capsule.lineWidth = 1
        capsule.stroke()

        // 左侧状态点
        let dot = NSBezierPath(ovalIn: NSRect(x: 15, y: bounds.midY - 7, width: 14, height: 14))
        accent.setFill()
        dot.fill()

        drawStatusIcon(at: NSPoint(x: 22, y: bounds.midY))

        let inset = Self.textInsets
        let width = bounds.width - inset.left - inset.right
        let height = ceil(textHeight(forWidth: width))
        let textRect = NSRect(x: inset.left, y: (bounds.height - height) / 2, width: width, height: height)
        message.draw(with: textRect, options: Self.textDrawingOptions)
    }

    private func drawStatusIcon(at center: NSPoint) {
        NSColor.white.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 2
        path.lineCapStyle = .round
        switch status {
        case .success:
            path.move(to: NSPoint(x: center.x - 3.5, y: center.y - 0.5))
            path.line(to: NSPoint(x: center.x - 0.5, y: center.y - 3.5))
            path.line(to: NSPoint(x: center.x + 4, y: center.y + 3.5))
        case .warning:
            path.move(to: NSPoint(x: center.x, y: center.y + 3.5))
            path.line(to: NSPoint(x: center.x, y: center.y))
            path.move(to: NSPoint(x: center.x, y: center.y - 3.4))
            path.line(to: NSPoint(x: center.x, y: center.y - 3.5))
        case .error:
            path.move(to: NSPoint(x: center.x - 2.7, y: center.y - 2.7))
            path.line(to: NSPoint(x: center.x + 2.7, y: center.y + 2.7))
            path.move(to: NSPoint(x: center.x + 2.7, y: center.y - 2.7))
            path.line(to: NSPoint(x: center.x - 2.7, y: center.y + 2.7))
        }
        path.stroke()
    }

    override func mouseUp(with event: NSEvent) { onClick?() }

    override func accessibilityPerformPress() -> Bool {
        guard actionable else { return false }
        onClick?()
        return true
    }

    override func resetCursorRects() {
        if actionable { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
