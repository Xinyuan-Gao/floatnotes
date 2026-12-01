import AppKit
import QuartzCore

extension TodoProgress {
    var accessibilityMessage: String.LocalizationValue {
        "已完成 \(completed)/\(total) 项待办"
    }

    func accessibilityLabel(for name: String) -> String {
        name + " · " + L10n.text(accessibilityMessage)
    }
}

/// Each live hit target owns exactly one small independent window.
class EdgeQuietSurface: MeetingSensitivePanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect, passThrough: Bool) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        isOpaque = !passThrough
        backgroundColor = passThrough ? .clear : .windowBackgroundColor
        hasShadow = false
        ignoresMouseEvents = passThrough
    }
}

final class EdgeEarSurface: EdgeQuietSurface {
    init(frame: NSRect) {
        super.init(frame: frame, passThrough: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }
}

final class EdgePreviewSurface: EdgeQuietSurface {
    init(frame: NSRect, castsShadow: Bool = false) {
        super.init(frame: frame, passThrough: true)
        hasShadow = castsShadow
    }
}

final class EdgeEarView: NSView {
    var onPress: (() -> Void)?
    var onDown: ((NSPoint, NSEvent.ModifierFlags) -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onUp: ((NSPoint) -> Void)?
    var onContext: ((NSEvent) -> Void)?
    var onRailHover: ((Bool) -> Void)?
    private var caption = ""
    private var paint = NSColor.controlAccentColor
    private var vertical = false
    private var emphasized = false
    private var side: EdgeTabSide?
    private var style = EdgeEarStyle.tornPaper
    private var seed = EdgeTabMaterials.Seed(876031)
    private var tracking: NSTrackingArea?
    private var animation: Timer?
    private var hoverProgress: CGFloat = 0
    private(set) var showsDropHighlight = false
    private var dropTypes: [NSPasteboard.PasteboardType] = []
    private var canReceiveDrop: (() -> Bool)?
    private var receiveDrop: ((NSPasteboard) -> Bool)?
    private var isAIAction = false
    private var contextClick = false
    private var accessibleName = ""
    private var todoProgress: TodoProgress?
    private var presentation: EdgeEarPresentation?
    private var isAppBound = false
    private var compact = false
    private var presentationMotion: CGFloat = 0
    private var breathingLight: CGFloat = 0
    private var railPointerInside = false
    private var materialBackdrop: RailBackdrop?
    private var backdropMask: CAShapeLayer?
    private var artworkLayer: RailArtwork?

    var hasNativeMaterialBackdrop: Bool { materialBackdrop != nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func render(_ caption: String, name: String, color: NSColor, vertical: Bool,
                emphasized: Bool = false, hint: String? = nil, side: EdgeTabSide? = nil,
                style: EdgeEarStyle = .tornPaper, seed: EdgeTabMaterials.Seed = .init(876031), aiAction: Bool = false,
                todoProgress: TodoProgress? = nil, presentation: EdgeEarPresentation? = nil,
                isAppBound: Bool = false, compact: Bool = false) {
        let changeTracking = (self.presentation == nil) != (presentation == nil)
        let isVertical = vertical && presentation?.isHorizontal != true
        self.caption = isVertical ? caption.filter { !$0.isWhitespace } : caption
        paint = color
        self.vertical = isVertical
        self.emphasized = emphasized
        self.side = side
        self.style = style
        self.seed = seed
        isAIAction = aiAction
        self.presentation = presentation
        self.isAppBound = isAppBound
        self.compact = compact
        accessibleName = name
        self.todoProgress = todoProgress
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateProgressLabel()
        setAccessibilityHelp(hint)
        toolTip = name
        if changeTracking { updateTrackingAreas() }
        if presentation != nil { window?.acceptsMouseMovedEvents = true }
        updateNativeMaterial()
        redrawArtwork()
    }

    func setTodoProgress(_ progress: TodoProgress?) {
        guard progress != todoProgress else { return }
        todoProgress = progress
        updateProgressLabel()
        redrawArtwork()
    }

    private func updateProgressLabel() {
        setAccessibilityLabel(todoProgress?.accessibilityLabel(for: accessibleName) ?? accessibleName)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if presentation != nil { options.insert(.mouseMoved) }
        let area = NSTrackingArea(rect: .zero, options: options,
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if presentation != nil {
            updateRailPointer(containsDropPoint(convert(event.locationInWindow, from: nil)))
            return
        }
        setHovered(true, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func mouseMoved(with event: NSEvent) {
        guard presentation != nil else { return }
        updateRailPointer(containsDropPoint(convert(event.locationInWindow, from: nil)))
    }

    private func updateRailPointer(_ inside: Bool) {
        guard railPointerInside != inside else { return }
        railPointerInside = inside
        onRailHover?(inside)
    }

    func setHovered(_ hovered: Bool, animated: Bool) {
        guard side != nil else { return }
        if presentation != nil {
            updateRailPointer(hovered)
            return
        }
        animation?.invalidate()
        let start = hoverProgress
        let end: CGFloat = hovered ? 1 : 0
        if !animated || start == end {
            applyHover(end)
            return
        }
        let startTime = ProcessInfo.processInfo.systemUptime
        let duration = 0.14
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            let complete = MainActor.assumeIsolated {
                guard let self else { return true }
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let t = min(1, CGFloat(elapsed / duration))
                let rest = 1 - t
                self.applyHover(start + (end - start) * (1 - rest * rest * rest))
                return t == 1
            }
            if complete { timer.invalidate() }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        animation = timer
    }

    private func applyHover(_ progress: CGFloat) {
        hoverProgress = progress
        needsDisplay = true
        window?.invalidateShadow()
    }

    func setPresentationMotion(_ amount: CGFloat, breath: CGFloat = 0) {
        let motion = min(1, max(0, amount))
        let light = min(1, max(0, breath))
        guard presentationMotion != motion || breathingLight != light else { return }
        presentationMotion = motion
        breathingLight = light
        redrawArtwork()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if presentation != nil { window?.acceptsMouseMovedEvents = true }
        updateNativeMaterial()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redrawArtwork()
    }

    override func layout() {
        super.layout()
        layoutNativeMaterial()
    }

    private func updateNativeMaterial() {
        let needsMaterial = window != nil && presentation?.isHorizontal == true && !compact &&
            style == .jadePlaque && side != nil
        guard needsMaterial else {
            materialBackdrop?.removeFromSuperview()
            artworkLayer?.removeFromSuperview()
            materialBackdrop = nil
            backdropMask = nil
            artworkLayer = nil
            return
        }
        if materialBackdrop == nil {
            let backdrop = RailBackdrop(frame: bounds)
            backdrop.material = .underWindowBackground
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            backdrop.setAccessibilityElement(false)
            backdrop.wantsLayer = true
            let mask = CAShapeLayer()
            backdrop.layer?.mask = mask
            let artwork = RailArtwork(owner: self)
            addSubview(backdrop)
            addSubview(artwork)
            materialBackdrop = backdrop
            backdropMask = mask
            artworkLayer = artwork
        }
        layoutNativeMaterial()
    }

    private func layoutNativeMaterial() {
        guard let materialBackdrop, let backdropMask, let artworkLayer, let side else { return }
        materialBackdrop.frame = bounds
        artworkLayer.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropMask.frame = materialBackdrop.bounds
        backdropMask.path = EdgeTabMaterials.horizontalOutline(in: materialBackdrop.bounds, side: side,
                                                               seed: seed, style: style)
        CATransaction.commit()
    }

    private func redrawArtwork() {
        needsDisplay = true
        artworkLayer?.needsDisplay = true
    }

    private final class RailBackdrop: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class RailArtwork: NSView {
        weak var owner: EdgeEarView?

        init(owner: EdgeEarView) {
            self.owner = owner
            super.init(frame: owner.bounds)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            owner?.drawArtwork(nativeBackdrop: true)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        contextClick = event.modifierFlags.contains(.control)
        if contextClick { onContext?(event); return }
        onDown?(NSEvent.mouseLocation, event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) { onDrag?(NSEvent.mouseLocation) }
    override func mouseUp(with event: NSEvent) {
        if contextClick { contextClick = false; return }
        if let onUp { onUp(NSEvent.mouseLocation) } else { onPress?() }
    }

    override func rightMouseDown(with event: NSEvent) { onContext?(event) }

    func configureDrop(types: [NSPasteboard.PasteboardType] = [], canReceive: (() -> Bool)? = nil,
                       receive: ((NSPasteboard) -> Bool)? = nil) {
        if dropTypes != types {
            unregisterDraggedTypes()
            if !types.isEmpty { registerForDraggedTypes(types) }
            dropTypes = types
        }
        canReceiveDrop = canReceive
        receiveDrop = receive
        if canReceive?() != true { highlightDrop(false) }
    }

    func containsDropPoint(_ point: NSPoint) -> Bool {
        guard let side else { return false }
        if presentation != nil && compact { return bounds.contains(point) }
        if presentation?.isHorizontal == true {
            return bounds.contains(point) &&
                EdgeTabMaterials.horizontalOutline(in: bounds, side: side, seed: seed, style: style).contains(point)
        }
        return EdgeTabMaterials.containsRailPoint(point, in: bounds, side: side, seed: seed,
                                                  style: style, hover: hoverProgress, fillBounds: presentation != nil)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlightDrop(false) }
    override func draggingEnded(_ sender: any NSDraggingInfo) { highlightDrop(false) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropOperation(sender) != []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { highlightDrop(false) }
        guard dropOperation(sender) != [] else { return false }
        return receiveDrop?(sender.draggingPasteboard) ?? false
    }

    private func dropOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor, containsDropPoint(convert(sender.draggingLocation, from: nil)),
              canReceiveDrop?() == true, sender.draggingPasteboard.availableType(from: dropTypes) != nil else { return [] }
        if sender.draggingSourceOperationMask.contains(.copy) { return .copy }
        return sender.draggingSourceOperationMask.contains(.link) ? .link : []
    }

    private func updateDrop(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = dropOperation(sender)
        highlightDrop(operation != [])
        return operation
    }

    private func highlightDrop(_ active: Bool) {
        guard showsDropHighlight != active else { return }
        showsDropHighlight = active
        redrawArtwork()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard artworkLayer == nil else { return }
        drawArtwork(nativeBackdrop: false)
    }

    private func drawArtwork(nativeBackdrop: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width >= 6, bounds.height >= 8 else { return }
        let tint: NSColor? = showsDropHighlight ? (isAIAction ? .systemPurple : .systemTeal) : nil
        if presentation != nil && compact {
            EdgeTabMaterials.compactStrip(context, in: bounds, accent: paint, dropTint: tint)
            return
        }
        if let presentation, presentation.isHorizontal, let side {
            drawHorizontal(context, side: side, presentation: presentation, nativeBackdrop: nativeBackdrop, dropTint: tint)
            return
        }
        let center: CGPoint
        let foreground: NSColor
        if let side {
            (center, foreground) = EdgeTabMaterials.rail(context, in: bounds, side: side, seed: seed, style: style,
                                                         accent: paint, hover: presentation == nil ? hoverProgress : presentationMotion,
                                                         highlighted: emphasized, dropTint: tint, fillBounds: presentation != nil,
                                                         aiOutline: isAIAction && presentation != nil)
        } else {
            center = CGPoint(x: bounds.midX, y: bounds.midY)
            foreground = EdgeTabMaterials.control(context, in: bounds, accent: paint, style: style)
        }
        let badge = side != nil && bounds.width > 14 ? todoProgress : nil
        let reservesMark = badge != nil || (presentation != nil && isAIAction && side != nil)
        let titleCenter = CGPoint(x: center.x, y: center.y + (reservesMark ? 4 : 0))
        drawCaption(at: titleCenter, foreground: foreground, reservesBadge: reservesMark)
        if let badge {
            let width = bounds.width - (style == .ribbonBookmark ? 14 : 11)
            EdgeTabMaterials.todoBadge(badge, within: CGRect(x: center.x - width / 2, y: bounds.minY + 2,
                                                            width: width, height: 10),
                                       ink: foreground)
        }
        if isAIAction, side != nil {
            let mark = NSBezierPath()
            let y = bounds.minY + 5
            let x = center.x
            mark.move(to: NSPoint(x: x, y: y + 2.5))
            mark.line(to: NSPoint(x: x + 2.5, y: y))
            mark.line(to: NSPoint(x: x, y: y - 2.5))
            mark.line(to: NSPoint(x: x - 2.5, y: y))
            mark.close()
            foreground.setFill()
            mark.fill()
        }
        if isAppBound, let side, presentation != nil {
            drawBindingMark(at: CGPoint(x: screenX(5.5, side: side), y: bounds.maxY - 6), ink: foreground)
        }
    }

    private func drawHorizontal(_ context: CGContext, side: EdgeTabSide, presentation: EdgeEarPresentation,
                                nativeBackdrop: Bool, dropTint: NSColor?) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let light = presentation == .horizontalGlass ? breathingLight : 0
        let face = EdgeTabMaterials.HorizontalFace(accent: paint, seed: seed, style: style, highlighted: emphasized,
                                                  motion: presentationMotion, breath: light, dark: dark,
                                                  nativeBackdrop: nativeBackdrop, aiOutline: isAIAction,
                                                  dropTint: dropTint, physicalPixel: 1 / (window?.backingScaleFactor ?? 2))
        let ink = EdgeTabMaterials.horizontalRail(context, in: bounds, side: side, face: face)
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(EdgeTabMaterials.horizontalOutline(in: bounds, side: side, seed: seed, style: style))
        context.clip()

        let font = EdgeTabMaterials.serif(caption, size: 12.5)
        let labelWidth = (caption as NSString).size(withAttributes: [.font: font]).width
        let actionWidth: CGFloat = isAIAction ? 16 : 0
        let available = bounds.width - 28
        let titleOpacity = fraction((available - labelWidth - actionWidth + 8) / 10)
        let badgeOpacity = todoProgress == nil ? 0 : fraction((available - labelWidth - 31) / 12)
        let hintOpacity = (presentation == .horizontalWave || isAIAction)
            ? fraction((bounds.width - 10) / 6) * (1 - titleOpacity) : 0
        let badgeWidth: CGFloat = 32 * badgeOpacity
        let groupCenter = (bounds.width + badgeWidth) / 2
        let labelCenter = screenX(groupCenter - actionWidth / 2, side: side)
        drawHorizontalText(caption, x: labelCenter, font: font, ink: ink, opacity: titleOpacity)
        if isAIAction {
            let starCenter = groupCenter + labelWidth / 2 + 2
            let position = bounds.width / 2 + (starCenter - bounds.width / 2) * titleOpacity
            drawActionMark(at: CGPoint(x: screenX(position, side: side), y: bounds.midY),
                           ink: ink.withAlphaComponent(max(hintOpacity, titleOpacity)))
        } else if let initial = caption.first {
            drawHorizontalText(String(initial), x: bounds.midX, font: EdgeTabMaterials.serif(String(initial), size: 11),
                               ink: ink, opacity: hintOpacity)
        }
        if let todoProgress {
            let complete = todoProgress.completed == todoProgress.total
            let dotInk = complete ? NSColor(srgbRed: 0.37, green: 0.55, blue: 0.33, alpha: 1) : ink
            let dotX = screenX(bounds.width - 5.5, side: side)
            dotInk.withAlphaComponent(0.8 * (1 - badgeOpacity)).setFill()
            NSBezierPath(ovalIn: CGRect(x: dotX - 2, y: bounds.minY + 4, width: 4, height: 4)).fill()
            if badgeOpacity > 0 {
                let badgeX = screenX(23, side: side)
                context.saveGState()
                context.setAlpha(badgeOpacity)
                EdgeTabMaterials.todoBadge(todoProgress, within: CGRect(x: badgeX - 16, y: bounds.midY - 8,
                                                                         width: 32, height: 16), ink: ink)
                context.restoreGState()
            }
        }
        if isAppBound { drawBindingMark(at: CGPoint(x: screenX(6, side: side), y: bounds.maxY - 6), ink: ink) }
    }

    private func screenX(_ position: CGFloat, side: EdgeTabSide) -> CGFloat {
        side == .left ? bounds.minX + position : bounds.maxX - position
    }

    private func fraction(_ amount: CGFloat) -> CGFloat { min(1, max(0, amount)) }

    private func drawBindingMark(at center: CGPoint, ink: NSColor) {
        let ring = NSBezierPath(ovalIn: CGRect(x: center.x - 2.35, y: center.y - 2.35, width: 4.7, height: 4.7))
        ring.lineWidth = 0.95
        ink.withAlphaComponent(0.52).setStroke()
        ring.stroke()
    }

    private func drawActionMark(at center: CGPoint, ink: NSColor) {
        let mark = NSBezierPath()
        for index in 0..<8 {
            let angle = CGFloat(index) * .pi / 4
            let radius = index.isMultiple(of: 2) ? 4.2 : 1.55
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if index == 0 { mark.move(to: point) } else { mark.line(to: point) }
        }
        mark.close()
        ink.setFill()
        mark.fill()
    }

    private func drawHorizontalText(_ text: String, x: CGFloat, font: NSFont, ink: NSColor, opacity: CGFloat) {
        guard opacity > 0, !text.isEmpty else { return }
        let attributed: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(opacity)]
        let label = text as NSString
        let size = label.size(withAttributes: attributed)
        label.draw(at: CGPoint(x: x - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributed)
    }

    private func drawCaption(at center: CGPoint, foreground: NSColor, reservesBadge: Bool) {
        guard !caption.isEmpty else { return }
        let shortLatin = caption.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
        let verticalCaption = vertical && !shortLatin
        let parts = verticalCaption ? caption.map(String.init) : [caption]
        let pointSize: CGFloat = side == nil ? 11.5 : 12.5
        let lineHeight: CGFloat = reservesBadge ? 11.5 : 13
        let maximumWidth = max(5, side == nil ? bounds.width - 9 : bounds.width - (style == .ribbonBookmark ? 13 : 10))
        let font = EdgeTabMaterials.serif(caption, size: pointSize)
        for (index, part) in parts.enumerated() {
            let text = part as NSString
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: foreground, .font: font]
            let naturalWidth = text.size(withAttributes: attributes).width
            if naturalWidth > maximumWidth {
                let scaledSize = pointSize * maximumWidth / naturalWidth
                attributes[.font] = EdgeTabMaterials.serif(caption, size: scaledSize)
            }
            if side != nil && style == .jadePlaque {
                let relief = NSShadow()
                relief.shadowColor = NSColor.white.withAlphaComponent(0.54)
                relief.shadowOffset = NSSize(width: 0, height: -0.65)
                relief.shadowBlurRadius = 0.45
                attributes[.shadow] = relief
            }
            let size = text.size(withAttributes: attributes)
            let y = center.y + (CGFloat(parts.count - 1) / 2 - CGFloat(index)) * lineHeight
            text.draw(at: NSPoint(x: center.x - size.width / 2, y: y - size.height / 2), withAttributes: attributes)
        }
    }
}

final class EdgeSummaryView: NSView {
    private let title: String
    private let summary: String
    private let accent: NSColor
    private let side: EdgeTabSide
    var todoProgress: TodoProgress? {
        didSet {
            guard oldValue != todoProgress else { return }
            updateProgressLabel()
            needsDisplay = true
        }
    }
    var style: EdgeEarStyle {
        didSet { if oldValue != style { needsDisplay = true; window?.invalidateShadow() } }
    }

    init(frame: NSRect, title: String, summary: String, accent: NSColor, side: EdgeTabSide,
         style: EdgeEarStyle = .tornPaper, todoProgress: TodoProgress? = nil) {
        self.title = title
        self.summary = summary
        self.accent = accent
        self.side = side
        self.style = style
        self.todoProgress = todoProgress
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateProgressLabel()
    }

    required init?(coder: NSCoder) { nil }

    private func updateProgressLabel() {
        let name = L10n.text("窥视 · \(title)")
        setAccessibilityLabel(todoProgress?.accessibilityLabel(for: name) ?? name)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 44, bounds.height > 96 else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let colors = EdgeTabMaterials.summary(context, in: bounds, accent: accent, style: style, dark: dark)
        let accentX = side == .left ? bounds.minX + 10 : bounds.maxX - 14
        let padding: CGFloat = 22
        accent.withAlphaComponent(dark ? 0.95 : 0.86).setFill()
        NSBezierPath(ovalIn: NSRect(x: accentX, y: bounds.maxY - 30, width: 4, height: 4)).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let badgeWidth = todoProgress != nil && bounds.width >= 130 ? min(58, bounds.width * 0.26) : 0
        if let todoProgress, badgeWidth > 0 {
            EdgeTabMaterials.todoBadge(todoProgress, within: CGRect(x: bounds.maxX - padding - badgeWidth,
                                                                    y: bounds.maxY - 34, width: badgeWidth, height: 18),
                                       ink: colors.copy)
        }
        (title as NSString).draw(in: NSRect(x: padding, y: bounds.maxY - 39,
                                            width: bounds.width - padding * 2 - badgeWidth, height: 25),
                                 withAttributes: [.font: EdgeTabMaterials.serif(title, size: 16, headline: true),
                                                  .foregroundColor: colors.title,
                                                  .paragraphStyle: paragraph])
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 4
        (summary as NSString).draw(with: NSRect(x: padding, y: 45, width: bounds.width - padding * 2,
                                                height: bounds.height - 94),
                                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                   attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                .foregroundColor: colors.copy,
                                                .paragraphStyle: paragraph])
    }
}

final class EdgeGhostView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        NSColor.controlAccentColor.withAlphaComponent(0.27).setFill()
        outline.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.88).setStroke()
        outline.lineWidth = 1.5
        outline.stroke()
    }
}

final class EdgeRankSurface: EdgeQuietSurface {
    override var canBecomeKey: Bool { true }
    init(frame: NSRect) { super.init(frame: frame, passThrough: false) }
}
