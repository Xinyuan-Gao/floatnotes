import AppKit
import CoreText
import QuartzCore

enum EdgeTabPalette {
    private static let noteColors = [0x276F65, 0xC3573E, 0x4D66A0, 0x954866].map(sRGB)
    static let launcher = sRGB(0xC4A574)
    static let overflow = sRGB(0xC9C2B6)
    static let action = sRGB(0xB17A96)
    static let translation = sRGB(0x6B7DAA)

    static func sample(for presentation: EdgeEarPresentation) -> NSColor {
        switch presentation {
        case .horizontalWave: noteColors[0]
        case .horizontalDrawer: noteColors[1]
        case .horizontalGlass: noteColors[2]
        case .verticalSpine: noteColors[3]
        }
    }

    static func note(for id: UUID) -> NSColor { noteColors[Int(id.uuid.15) % noteColors.count] }

    static func sRGB(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func paperTint(red: CGFloat, green: CGFloat, blue: CGFloat) -> NSColor? {
        let peak = max(red, green, blue)
        let chroma = peak - min(red, green, blue)
        guard chroma > 3 / 255 else { return nil }
        // Area averaging dilutes the dye with its paper. For light papers, deepen the value
        // and chroma along the sampled hue. Dark papers keep their sampled RGB.
        let saturation = chroma / peak
        let lightnessWeight = min(1, max(0, (peak - 0.55) / 0.30))
        let inkSaturation = saturation + max(0, 0.58 - saturation) * 0.90 * lightnessWeight
        let inkValue = peak - max(0, peak - 0.70) * 0.96 * lightnessWeight
        func channel(_ value: CGFloat) -> CGFloat {
            inkValue * (1 - (peak - value) / chroma * inkSaturation)
        }
        return NSColor(srgbRed: channel(red), green: channel(green), blue: channel(blue), alpha: 1)
    }
}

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
    /// Match the printed stack without pulling the whole rail above unrelated windows.
    static func orderStack(frontToBack windows: [EdgeEarSurface]) {
        for (front, back) in zip(windows, windows.dropFirst()).reversed() {
            front.order(.above, relativeTo: back.windowNumber)
        }
    }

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
    var onDropHover: ((Bool) -> Void)?
    var paintedEarAt: ((CGPoint) -> EdgeEarView?)?
    private weak var pressedEar: EdgeEarView?
    private weak var highlightedEar: EdgeEarView?
    private weak var highlightOwner: EdgeEarView?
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
    private var isLauncher = false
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

    func renderLauncher(side: EdgeTabSide, style: EdgeEarStyle, presentation: EdgeEarPresentation,
                        compact: Bool, emphasized: Bool = false) {
        render(L10n.text("悬页"), name: L10n.text("悬页全局菜单"), color: EdgeTabPalette.launcher, vertical: true,
               emphasized: emphasized, side: side, style: style, seed: .init(71),
               presentation: presentation, compact: compact, isLauncher: true)
    }

    func render(_ caption: String, name: String, color: NSColor, vertical: Bool,
                emphasized: Bool = false, hint: String? = nil, side: EdgeTabSide? = nil,
                style: EdgeEarStyle = .tornPaper, seed: EdgeTabMaterials.Seed = .init(876031), aiAction: Bool = false,
                todoProgress: TodoProgress? = nil, presentation: EdgeEarPresentation? = nil,
                isAppBound: Bool = false, compact: Bool = false, isLauncher: Bool = false) {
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
        self.isLauncher = isLauncher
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
        if presentation != nil { options.formUnion([.mouseMoved, .enabledDuringMouseDrag]) }
        let area = NSTrackingArea(rect: .zero, options: options,
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if presentation != nil {
            trackRailPoint(event)
            return
        }
        setHovered(true, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func mouseMoved(with event: NSEvent) {
        guard presentation != nil else { return }
        trackRailPoint(event)
    }

    private func trackRailPoint(_ event: NSEvent) {
        let inside = containsDropPoint(convert(event.locationInWindow, from: nil))
        updateRailPointer(inside)
        // Native windows can receive the rounded transparent corner above another paper.
        if !inside, let screen = window?.convertPoint(toScreen: event.locationInWindow), paintedEarAt?(screen) != nil {
            onRailHover?(true)
        }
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
        let needsMaterial = window != nil && presentation != nil && !compact &&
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
        backdropMask.path = EdgeTabMaterials.presentationOutline(in: materialBackdrop.bounds, side: side,
                                                              seed: seed, style: style, vertical: presentation == .verticalSpine)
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
            owner?.drawArtwork()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    private func recipient(for event: NSEvent) -> EdgeEarView? {
        guard let paintedEarAt, let window else { return self }
        return paintedEarAt(window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseDown(with event: NSEvent) {
        pressedEar = recipient(for: event)
        contextClick = event.modifierFlags.contains(.control)
        if contextClick { sendContext(event, to: pressedEar); return }
        pressedEar?.onDown?(NSEvent.mouseLocation, event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) { pressedEar?.onDrag?(NSEvent.mouseLocation) }

    override func mouseUp(with event: NSEvent) {
        defer { pressedEar = nil; contextClick = false }
        guard !contextClick, let pressedEar else { return }
        if let onUp = pressedEar.onUp { onUp(NSEvent.mouseLocation) } else { pressedEar.onPress?() }
    }

    override func rightMouseDown(with event: NSEvent) { sendContext(event, to: recipient(for: event)) }

    private func sendContext(_ event: NSEvent, to recipient: EdgeEarView?) {
        guard let recipient, let onContext = recipient.onContext else { return }
        guard recipient !== self, let window, let targetWindow = recipient.window else { onContext(event); return }
        let point = targetWindow.convertPoint(fromScreen: window.convertPoint(toScreen: event.locationInWindow))
        let forwarded = NSEvent.mouseEvent(with: event.type, location: point, modifierFlags: event.modifierFlags,
                                           timestamp: event.timestamp, windowNumber: targetWindow.windowNumber, context: nil,
                                           eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
        onContext(forwarded ?? event)
    }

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
        if let presentation {
            return bounds.contains(point) &&
                EdgeTabMaterials.presentationOutline(in: bounds, side: side, seed: seed, style: style,
                                                     vertical: !presentation.isHorizontal).contains(point)
        }
        return EdgeTabMaterials.containsRailPoint(point, in: bounds, side: side, seed: seed,
                                                  style: style, hover: hoverProgress)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setDropRecipient(nil) }
    override func draggingEnded(_ sender: any NSDraggingInfo) { setDropRecipient(nil) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { dropTarget(sender) != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { setDropRecipient(nil) }
        return dropTarget(sender)?.ear.receiveDrop?(sender.draggingPasteboard) ?? false
    }

    private func dropTarget(_ sender: any NSDraggingInfo) -> (ear: EdgeEarView, operation: NSDragOperation)? {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(sender.draggingLocation, from: nil)
        guard bounds.contains(local) else { return nil }
        let paintedHere = containsDropPoint(local)
        let ear: EdgeEarView
        if let paintedEarAt {
            // An opaque covered tab cannot accept a drop. A transparent corner may
            // forward the native window's event to the exposed paper underneath.
            guard let visible = paintedEarAt(window.convertPoint(toScreen: sender.draggingLocation)),
                  visible === self || !paintedHere else { return nil }
            ear = visible
        } else {
            guard paintedHere else { return nil }
            ear = self
        }
        guard ear.canReceiveDrop?() == true, sender.draggingPasteboard.availableType(from: ear.dropTypes) != nil else { return nil }
        if sender.draggingSourceOperationMask.contains(.copy) { return (ear, .copy) }
        return sender.draggingSourceOperationMask.contains(.link) ? (ear, .link) : nil
    }

    private func updateDrop(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let target = dropTarget(sender)
        setDropRecipient(target?.ear)
        return target?.operation ?? []
    }

    private func setDropRecipient(_ ear: EdgeEarView?) {
        if let previous = highlightedEar, previous !== ear, previous.highlightOwner === self {
            previous.highlightOwner = nil
            previous.highlightDrop(false)
        }
        highlightedEar = ear
        ear?.highlightOwner = self
        ear?.highlightDrop(true)
    }

    private func highlightDrop(_ active: Bool) {
        guard showsDropHighlight != active else { return }
        showsDropHighlight = active
        onDropHover?(active)
        redrawArtwork()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard artworkLayer == nil else { return }
        drawArtwork()
    }

    private func drawArtwork() {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width >= 6, bounds.height >= 8 else { return }
        let tint: NSColor? = showsDropHighlight ? (isAIAction ? .systemPurple : .systemTeal) : nil
        if presentation != nil && compact {
            EdgeTabMaterials.compactStrip(context, in: bounds, accent: paint, dropTint: tint)
            return
        }
        if let presentation, let side {
            drawPresentation(context, side: side, presentation: presentation, dropTint: tint)
            return
        }
        let center: CGPoint
        let foreground: NSColor
        if let side {
            (center, foreground) = EdgeTabMaterials.rail(context, in: bounds, side: side, seed: seed, style: style,
                                                         accent: paint, hover: hoverProgress,
                                                         highlighted: emphasized, dropTint: tint)
        } else {
            center = CGPoint(x: bounds.midX, y: bounds.midY)
            foreground = EdgeTabMaterials.control(context, in: bounds, accent: paint, style: style)
        }
        let badge = side != nil && bounds.width > 14 ? todoProgress : nil
        let reservesMark = badge != nil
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
    }

    /// Keep the actual book faces for each writing system, including labels in a different language than the UI.
    private func bookFont(for text: String, size: CGFloat) -> NSFont {
        let script = text.unicodeScalars
        let name: String
        if script.contains(where: { (0x3040...0x30FF).contains($0.value) || (0xFF66...0xFF9F).contains($0.value) }) {
            name = "HiraMinProN-W3"
        } else if script.contains(where: { (0x1100...0x11FF).contains($0.value) || (0x3130...0x318F).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }) {
            name = "AppleMyungjo"
        } else if script.contains(where: { $0.properties.isIdeographic }) {
            name = L10n.languageTag == "zh-Hant" ? "STSongti-TC-Regular" : "STSongti-SC-Regular"
        } else {
            name = "Georgia"
        }
        return NSFont(name: name, size: size) ?? EdgeTabMaterials.serif(text, size: size)
    }

    private struct RailBadge {
        let lines: [String]
        let font: NSFont
        let width: CGFloat
        let finished: Bool

        init(_ progress: TodoProgress, vertical: Bool, maximumWidth: CGFloat) {
            finished = progress.total > 0 && progress.completed == progress.total
            let nominalSize: CGFloat = vertical ? 9 : 9.5
            let weight: NSFont.Weight = finished ? .semibold : .medium
            var type = NSFont.monospacedDigitSystemFont(ofSize: nominalSize, weight: weight)
            func measure(_ text: String) -> CGFloat {
                (text as NSString).size(withAttributes: [.font: type]).width
            }
            let completed = String(progress.completed), total = String(progress.total)
            let fraction = completed + "/" + total
            // Keep the actual counts. On a spine a stacked fraction gives each integer the entire paper width.
            let stacked = vertical && measure(fraction) > maximumWidth
            let exact = stacked ? [completed, total] : [fraction]
            let widest = exact.map(measure).max() ?? 0
            if widest > maximumWidth {
                let fitted = max(8, nominalSize * maximumWidth / widest)
                type = .monospacedDigitSystemFont(ofSize: fitted, weight: weight)
            }
            font = type
            if exact.allSatisfy({ measure($0) <= maximumWidth + 0.5 }) {
                lines = exact
            } else {
                // Only extremely long counts arrive here. Equal rounded operands must never imply completion.
                let locale = Locale(identifier: L10n.languageTag)
                let limit = stacked ? maximumWidth : (maximumWidth - measure("/")) / 2
                func shortened(_ value: Int) -> String {
                    let original = String(value)
                    return measure(original) <= limit ? original : value.formatted(
                        .number.locale(locale).notation(.compactName).precision(.significantDigits(1...2)))
                }
                let a = shortened(progress.completed), b = shortened(progress.total)
                if !finished && a == b && progress.total > 0 {
                    let percent = min(99, Int(100 * Double(progress.completed) / Double(progress.total)))
                    lines = [String(percent) + "%"]
                } else {
                    lines = stacked ? [a, b] : [a + "/" + b]
                }
            }
            width = lines.map(measure).max() ?? 0
        }
    }

    private func drawPresentation(_ context: CGContext, side: EdgeTabSide, presentation: EdgeEarPresentation,
                                  dropTint: NSColor?) {
        let spine = !presentation.isHorizontal
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let light = presentation == .horizontalGlass ? breathingLight : 0
        let face = EdgeTabMaterials.Face(accent: paint, seed: seed, style: style, highlighted: emphasized,
                                         motion: presentationMotion, breath: light, dark: dark,
                                         aiOutline: isAIAction, dropTint: dropTint)
        let titleFont = bookFont(for: caption, size: 13)
        let titleWidth = spine ? 0 : (caption as NSString).size(withAttributes: [.font: titleFont, .kern: 0.35]).width
        let cutInset: CGFloat = style == .ribbonBookmark ? 11 : 8
        let markWidth: CGFloat = isAIAction ? 14 : 0
        let badge = todoProgress.map { progress in
            if spine {
                return RailBadge(progress, vertical: true, maximumWidth: presentation.restWidth - 5)
            }
            let margins = cutInset + 7 + 14 + markWidth
            return RailBadge(progress, vertical: false, maximumWidth: max(40, bounds.width - titleWidth - margins))
        }
        let spineFoot: CGFloat = badge.map { $0.lines.count == 2 ? 29 : 22 } ?? (isAIAction ? 17 : 5)
        let typeHeight = max(1, bounds.height - 5 - spineFoot)
        let rows = max(1, Int((typeHeight + 0.5) / Self.spineAdvance))
        let spineLetters = spine && caption.count > rows ? String(caption.prefix(rows - 1)) + "…" : caption
        let printClearance: CGFloat
        if isLauncher || (spine ? bounds.height < 60 : bounds.width < 44) {
            printClearance = 0
        } else if spine {
            let inkHeight = CGFloat(max(0, spineLetters.count - 1)) * Self.spineAdvance + 16
            printClearance = 5 + (typeHeight - inkHeight) / 2 - 1.5
        } else {
            let badgeSpace = badge.map { $0.width + 14 } ?? 0
            let spare = bounds.width - cutInset - 7 - badgeSpace - markWidth - titleWidth
            printClearance = max(1, cutInset + spare / 2 - 4)
        }
        let minimumFaceWidth: CGFloat = spine ? 0 : (badge == nil ? 24 : 50)
        let bindingMarkInset: CGFloat? = isAppBound ? 5.5 : nil
        let ink = EdgeTabMaterials.drawFace(context, in: bounds, side: side, face: face, vertical: spine,
                                            minimumFaceWidth: minimumFaceWidth, bindingMarkInset: bindingMarkInset,
                                            printClearance: printClearance)
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(EdgeTabMaterials.presentationOutline(in: bounds, side: side, seed: seed, style: style, vertical: spine))
        context.clip()
        if spine {
            drawSpineCaption(side: side, ink: ink, badge: badge, bottomInset: spineFoot, letters: spineLetters, font: titleFont)
        } else {
            drawHorizontalCaption(presentation: presentation, side: side, ink: ink, badge: badge,
                                  cutInset: cutInset, markWidth: markWidth, titleFont: titleFont, titleWidth: titleWidth)
        }
        if let inset = bindingMarkInset {
            let x = side == .left ? bounds.minX + inset : bounds.maxX - inset
            drawBindingMark(at: CGPoint(x: x, y: bounds.maxY - inset), ink: ink)
        }
    }

    private func drawHorizontalCaption(presentation: EdgeEarPresentation, side: EdgeTabSide, ink: NSColor,
                                       badge: RailBadge?, cutInset: CGFloat, markWidth: CGFloat,
                                       titleFont: NSFont, titleWidth: CGFloat) {
        let edgeInset: CGFloat = 7
        let badgeSpace = badge.map { $0.width + 14 } ?? 0
        let titleLeft = bounds.minX + (side == .left ? edgeInset + badgeSpace : cutInset)
        let titleRight = bounds.maxX - (side == .right ? edgeInset + badgeSpace : cutInset)
        let tracking: CGFloat = 0.35
        var font = titleFont
        var width = titleWidth
        // Fit the complete localized launcher wordmark and longer titles to their intended resting/open size.
        let widths = presentation.widths(isControl: isLauncher)
        let steadyWidth = presentation == .horizontalWave ? widths.pull : widths.rest
        let capacity = max(1, steadyWidth - cutInset - edgeInset - badgeSpace - markWidth)
        if width > capacity {
            font = bookFont(for: caption, size: max(9, font.pointSize * capacity / width))
            width = (caption as NSString).size(withAttributes: [.font: font, .kern: tracking]).width
        }
        let available = titleRight - titleLeft - markWidth
        let fullAlpha = fraction((available - min(width, capacity) + 5) / 5)
        if fullAlpha > 0 {
            let midX = (titleLeft + titleRight) / 2
            drawText(caption, at: CGPoint(x: midX + markWidth / 2, y: bounds.midY), font: font,
                     ink: ink, opacity: fullAlpha, tracking: tracking, maximumWidth: max(1, available))
            if isAIAction {
                drawActionMark(at: CGPoint(x: midX - (min(width, available) + 5) / 2, y: bounds.midY),
                               ink: ink.withAlphaComponent(fullAlpha))
            }
            if let badge {
                let divider = side == .left ? titleLeft - 6 : titleRight + 6
                let inset = edgeInset + badge.width / 2
                let center = CGPoint(x: side == .left ? bounds.minX + inset : bounds.maxX - inset, y: bounds.midY)
                drawRule(from: CGPoint(x: divider, y: center.y - 4), to: CGPoint(x: divider, y: center.y + 4),
                         ink: ink, opacity: fullAlpha)
                drawText(badge.lines[0], at: center, font: badge.font, ink: ink, opacity: fullAlpha)
            }
        }

        let hintAlpha = (presentation == .horizontalWave || isAIAction) ? 1 - fullAlpha : 0
        guard hintAlpha > 0 else { return }
        // The swallowtail cut removes up to 7 pt at the centre of an 18 pt tab.
        // Centre the initial on the surviving paper, independently of the full material's paint rectangle.
        let cut = style == .ribbonBookmark ? min(8.5, bounds.width * 0.40) : 2.5
        let x = bounds.midX + (side == .left ? -cut : cut) / 2
        let center = CGPoint(x: x, y: bounds.midY + (badge == nil ? 0 : 1))
        if isAIAction {
            drawActionMark(at: center, ink: ink.withAlphaComponent(hintAlpha))
        } else if let first = caption.first {
            drawText(String(first), at: center, font: bookFont(for: caption, size: 11.5), ink: ink,
                     opacity: hintAlpha, maximumWidth: max(1, bounds.width - cut - 1.6))
        }
        if let badge {
            let dot = NSBezierPath(ovalIn: CGRect(x: x - 1.4, y: bounds.minY + 6.5, width: 2.8, height: 2.8))
            ink.withAlphaComponent(hintAlpha).set()
            dot.lineWidth = 0.85
            if badge.finished { dot.fill() } else { dot.stroke() }
        }
    }

    private static let spineAdvance: CGFloat = 14.2

    private func drawSpineCaption(side: EdgeTabSide, ink: NSColor, badge: RailBadge?, bottomInset: CGFloat,
                                  letters: String, font: NSFont) {
        let inwardCut: CGFloat = style == .ribbonBookmark ? 2.8 : 0.7
        let x = bounds.midX + (side == .right ? inwardCut : -inwardCut)
        let bottom = bounds.minY + bottomInset
        if let badge {
            let twoLines = badge.lines.count == 2
            let separatorY = bounds.minY + (twoLines ? 14.5 : 17)
            let halfRule: CGFloat = twoLines ? 6 : 5
            drawRule(from: CGPoint(x: x - halfRule, y: separatorY), to: CGPoint(x: x + halfRule, y: separatorY), ink: ink)
            let ys = twoLines ? [separatorY + 5.5, separatorY - 5.5] : [bounds.minY + 9]
            for (line, y) in zip(badge.lines, ys) {
                drawText(line, at: CGPoint(x: x, y: y), font: badge.font, ink: ink, opacity: 1,
                         maximumWidth: bounds.width - 5)
            }
        } else if isAIAction {
            drawActionMark(at: CGPoint(x: x, y: bounds.minY + 8), ink: ink)
        }
        guard !caption.isEmpty else { return }
        let top = bounds.maxY - 5
        let height = max(1, top - bottom)
        let middle = CGPoint(x: x, y: (bottom + top) / 2)
        if isLauncher && caption.allSatisfy(\.isASCII), let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: middle.x, y: middle.y)
            context.rotate(by: side == .left ? .pi / 2 : -.pi / 2)
            drawText(caption, at: .zero, font: font, ink: ink, opacity: 1, maximumWidth: height)
            context.restoreGState()
            return
        }
        for (i, letter) in letters.enumerated() {
            let y = middle.y + ((CGFloat(letters.count - 1) / 2) - CGFloat(i)) * Self.spineAdvance
            drawText(String(letter), at: CGPoint(x: x, y: y), font: font, ink: ink, opacity: 1,
                     maximumWidth: bounds.width - 9)
        }
    }

    private func drawRule(from start: CGPoint, to end: CGPoint, ink: NSColor, opacity: CGFloat = 1) {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        path.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.75
        ink.withAlphaComponent(opacity * 0.8).setStroke()
        path.stroke()
    }

    private func fraction(_ amount: CGFloat) -> CGFloat { min(1, max(0, amount)) }

    private func drawBindingMark(at center: CGPoint, ink: NSColor) {
        let ring = NSBezierPath(ovalIn: CGRect(x: center.x - 2.425, y: center.y - 2.425, width: 4.85, height: 4.85))
        ring.lineWidth = 1.15
        ink.withAlphaComponent(0.42).setStroke()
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

    private func drawText(_ text: String, at center: CGPoint, font: NSFont, ink: NSColor, opacity: CGFloat,
                          tracking: CGFloat = 0, maximumWidth: CGFloat = .greatestFiniteMagnitude) {
        guard opacity > 0, !text.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .kern: tracking])
        let line = CTLineCreateWithAttributedString(attributed)
        var glyphs = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        if glyphs.isEmpty || glyphs.isNull { glyphs = CTLineGetBoundsWithOptions(line, []) }
        guard glyphs.width > 0, glyphs.height > 0 else { return }
        let scale = min(1, maximumWidth / glyphs.width)
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(opacity)
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: scale, y: scale)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -glyphs.midX, y: -glyphs.midY)
        CTLineDraw(line, context)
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
