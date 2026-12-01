import AppKit

/// All rail shapes are drawn outward-to-inward. Only the paint is mirrored.
@MainActor
enum EdgeTabMaterials {
    static let canvasBase = color(0xEFECE4)
    private static let ink = color(0x2B251F)
    private static let ivory = color(0xFBF4E6)
    private static let brass = color(0xC29958)

    struct Seed {
        private var state: UInt64

        init(_ id: UUID) {
            state = withUnsafeBytes(of: id.uuid) { bytes in
                bytes.reduce(14695981039346656037) { ($0 ^ UInt64($1)) &* 1099511628211 }
            }
        }

        init(_ value: UInt64) { state = value }

        mutating func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 40) & 0xFFFFFF) / 16777216
        }
    }

    static func rail(_ context: CGContext, in bounds: CGRect, side: EdgeTabSide, seed: Seed, style: EdgeEarStyle,
                     accent: NSColor, hover: CGFloat, highlighted: Bool,
                     dropTint: NSColor? = nil, fillBounds: Bool = false,
                     aiOutline: Bool = false) -> (captionCenter: CGPoint, textColor: NSColor) {
        let compact = bounds.width <= 14
        let body = railBody(in: bounds, hover: hover, fillBounds: fillBounds)
        let outline = railShape(in: body, style: style, seed: seed)
        let tone = base(for: style, accent: accent, highlighted: highlighted)

        context.saveGState()
        context.translateBy(x: side == .left ? bounds.minX : bounds.maxX, y: bounds.minY)
        if side == .right { context.scaleBy(x: -1, y: 1) }
        context.addPath(outline)
        context.clip()

        switch style {
        case .tornPaper:
            gradient(context, in: body, colors: [mixed(tone, ink, 0.10), tone, mixed(tone, ivory, 0.27)])
            grain(context, in: body, seed: seed, fibers: false, dark: false)
            if hover > 0 {
                fold(context, in: body, tone: tone, amount: hover)
            }
        case .ribbonBookmark:
            gradient(context, in: body, colors: [mixed(tone, ink, 0.16), tone, mixed(tone, ivory, 0.18)])
            weave(context, in: body)
            stroke(context, path: outline, color: ivory.withAlphaComponent(0.45), width: 1.5)
            if hover > 0 && !compact {
                rivet(context, center: CGPoint(x: body.midX, y: body.maxY - 6), amount: hover)
            }
        case .watercolorXuan:
            gradient(context, in: body, colors: [color(0xE4DBCD), tone, color(0xFAF5EA)], horizontal: true)
            let bloom = body.insetBy(dx: -3, dy: 0).offsetBy(dx: body.width * 0.23, dy: -body.height * 0.20)
            washes(context, in: bloom, tint: accent, seed: seed, strength: 0.34 + 0.12 * hover)
            grain(context, in: body, seed: seed, fibers: true, dark: false)
        case .jadePlaque:
            gradient(context, in: body, colors: [mixed(tone, ink, 0.26), mixed(tone, ivory, 0.29),
                                                 tone, mixed(tone, ivory, 0.66)], horizontal: true)
            washes(context, in: body.insetBy(dx: -3, dy: -5), tint: ivory, seed: seed, strength: 0.30)
            washes(context, in: body.offsetBy(dx: body.width * 0.25, dy: body.height * 0.17),
                   tint: mixed(tone, ink, 0.47), seed: Seed(0xC33FCB), strength: 0.13)
            stroke(context, path: outline, color: ivory.withAlphaComponent(0.57), width: 1.35)
            if !compact {
                hoop(context, center: CGPoint(x: body.midX, y: body.maxY - 4.5), tone: tone)
            }
        }
        let textSurface = style == .watercolorXuan ? mixed(tone, accent, 0.22) : tone
        let foreground = textColor(over: textSurface)
        railBorder(context, outline: outline, body: body, foreground: foreground, aiOutline: aiOutline, dropTint: dropTint)
        context.restoreGState()

        // The pointed ribbon leaves less room around its dip. Keep the title out of it.
        let shift: CGFloat = style == .ribbonBookmark ? (compact ? 1.0 : 2.5) : 0
        let captionX = body.midX - shift
        let x = side == .left ? bounds.minX + captionX : bounds.maxX - captionX
        let y = bounds.midY - (style == .jadePlaque && !compact ? 3 : 0)
        return (CGPoint(x: x, y: y), foreground)
    }

    static func containsRailPoint(_ point: CGPoint, in bounds: CGRect, side: EdgeTabSide,
                                  seed: Seed, style: EdgeEarStyle, hover: CGFloat,
                                  fillBounds: Bool = false) -> Bool {
        guard bounds.contains(point) else { return false }
        let x = side == .left ? point.x - bounds.minX : bounds.maxX - point.x
        let body = railBody(in: bounds, hover: hover, fillBounds: fillBounds)
        return railShape(in: body, style: style, seed: seed).contains(CGPoint(x: x, y: point.y - bounds.minY))
    }

    private static func railBody(in bounds: CGRect, hover: CGFloat, fillBounds: Bool = false) -> CGRect {
        let travel: CGFloat = fillBounds ? 0 : (bounds.width <= 14 ? 4 : 5)
        return CGRect(x: 0, y: 0.5, width: bounds.width - travel * (1 - hover), height: max(0, bounds.height - 1))
    }

    static func horizontalOutline(in bounds: CGRect, side: EdgeTabSide, seed: Seed, style: EdgeEarStyle) -> CGPath {
        var transform = faceTransform(in: bounds, side: side)
        let body = railBody(in: bounds, hover: 0, fillBounds: true)
        return railShape(in: body, style: style, seed: seed, horizontal: true).copy(using: &transform) ?? CGMutablePath()
    }

    static func compactStrip(_ context: CGContext, in bounds: CGRect, accent: NSColor, dropTint: NSColor?) {
        context.saveGState()
        context.clip(to: bounds)
        context.setFillColor(accent.cgColor)
        context.fill(bounds)
        if let dropTint {
            context.setStrokeColor(dropTint.cgColor)
            context.setLineWidth(3)
            context.stroke(bounds)
        }
        context.restoreGState()
    }

    struct HorizontalFace {
        let accent: NSColor
        let seed: Seed
        let style: EdgeEarStyle
        let highlighted: Bool
        let motion: CGFloat
        let breath: CGFloat
        let dark: Bool
        let nativeBackdrop: Bool
        let aiOutline: Bool
        let dropTint: NSColor?
        let physicalPixel: CGFloat
    }

    static func horizontalRail(_ context: CGContext, in bounds: CGRect, side: EdgeTabSide,
                               face: HorizontalFace) -> NSColor {
        let body = railBody(in: bounds, hover: 0, fillBounds: true)
        let outline = railShape(in: body, style: face.style, seed: face.seed, horizontal: true)
        let tone = base(for: face.style, accent: face.accent, highlighted: face.highlighted)
        let foreground: NSColor
        if face.style == .jadePlaque {
            foreground = face.dark ? ivory : color(0x24312E)
        } else {
            foreground = textColor(over: tone)
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(faceTransform(in: bounds, side: side))
        context.addPath(outline)
        context.clip()

        switch face.style {
        case .tornPaper:
            gradient(context, in: body, colors: [
                mixed(tone, ink, 0.12), tone, mixed(tone, ivory, 0.32),
            ], horizontal: true)
            grain(context, in: body, seed: face.seed, fibers: false, dark: false)
            if face.motion > 0 { fold(context, in: body, tone: tone, amount: face.motion) }
        case .ribbonBookmark:
            gradient(context, in: body, colors: [
                mixed(tone, ink, 0.22), tone, mixed(tone, ivory, 0.24),
            ], horizontal: true)
            weave(context, in: body)
            stroke(context, path: outline, color: ivory.withAlphaComponent(0.55), width: 1.5)
            bookFold(context, in: body)
        case .watercolorXuan:
            gradient(context, in: body, colors: [color(0xE4DBCD), canvasBase, color(0xFAF5EA)], horizontal: true)
            washes(context, in: CGRect(x: 2, y: -body.height * 0.16, width: body.width * 0.79,
                                       height: body.height * 1.36), tint: face.accent, seed: face.seed, strength: 0.57)
            washes(context, in: CGRect(x: body.width * 0.28, y: -body.height * 0.45, width: body.width * 0.8,
                                       height: body.height), tint: face.accent, seed: Seed(118), strength: 0.28)
            grain(context, in: body, seed: face.seed, fibers: true, dark: false)
        case .jadePlaque:
            let alpha = face.nativeBackdrop ? (face.dark ? 0.48 : 0.65) : 1
            let ground = face.dark ? mixed(color(0x17211F), tone, 0.29) : mixed(tone, ivory, 0.51)
            let highlight = mixed(ground, ivory, face.dark ? 0.14 : 0.63)
            gradient(context, in: body, colors: [
                mixed(ground, ink, 0.09).withAlphaComponent(alpha),
                ground.withAlphaComponent(alpha), highlight.withAlphaComponent(alpha),
            ])
            washes(context, in: body.offsetBy(dx: body.width * 0.13, dy: body.height * 0.13), tint: ivory,
                   seed: face.seed, strength: face.dark ? 0.06 : 0.18)
            stroke(context, path: outline, color: ivory.withAlphaComponent(face.dark ? 0.33 : 0.72),
                   width: 2 * face.physicalPixel)
        }

        if face.style != .jadePlaque {
            context.setFillColor(face.accent.withAlphaComponent(0.91).cgColor)
            context.fill(CGRect(x: 0, y: body.minY, width: face.style == .watercolorXuan ? 4 : 3, height: body.height))
        }
        if face.breath > 0 {
            let top = CGRect(x: 0, y: body.midY, width: body.width, height: body.height / 2)
            let alpha = face.breath * (face.style == .jadePlaque ? 0.30 : 0.13)
            context.saveGState()
            context.clip(to: top)
            gradient(context, in: top, colors: [ivory.withAlphaComponent(0), ivory.withAlphaComponent(alpha)])
            context.restoreGState()
        }
        railBorder(context, outline: outline, body: body, foreground: foreground,
                   aiOutline: face.aiOutline, dropTint: face.dropTint)
        return foreground
    }

    private static func faceTransform(in bounds: CGRect, side: EdgeTabSide) -> CGAffineTransform {
        CGAffineTransform(translationX: side == .left ? bounds.minX : bounds.maxX, y: bounds.minY)
            .scaledBy(x: side == .left ? 1 : -1, y: 1)
    }

    private static func bookFold(_ context: CGContext, in rect: CGRect) {
        let corner = CGMutablePath()
        let side = min(11, rect.width * 0.38)
        corner.move(to: CGPoint(x: rect.maxX - side, y: rect.maxY))
        corner.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        corner.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - side))
        corner.closeSubpath()
        context.saveGState()
        context.addPath(corner)
        context.clip()
        gradient(context, in: CGRect(x: rect.maxX - side, y: rect.maxY - side, width: side, height: side),
                 colors: [ink.withAlphaComponent(0.36), ivory.withAlphaComponent(0.72), ivory.withAlphaComponent(0.10)])
        context.restoreGState()
    }

    private static func railBorder(_ context: CGContext, outline: CGPath, body: CGRect, foreground: NSColor,
                                   aiOutline: Bool, dropTint: NSColor?) {
        if let dropTint {
            context.setFillColor(dropTint.withAlphaComponent(0.23).cgColor)
            context.fill(body)
            stroke(context, path: outline, color: dropTint.withAlphaComponent(0.92), width: 3)
        } else if aiOutline {
            stroke(context, path: outline, color: foreground.withAlphaComponent(0.34), width: 1.6)
        }
    }

    static func control(_ context: CGContext, in bounds: CGRect, accent: NSColor, style: EdgeEarStyle) -> NSColor {
        let body = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(8, body.height / 2)
        let outline = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let tone = base(for: style, accent: accent, highlighted: false)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        gradient(context, in: body, colors: [mixed(tone, ink, 0.12), tone, mixed(tone, ivory, 0.25)])
        grain(context, in: body, seed: Seed(32711), fibers: style == .watercolorXuan, dark: false)
        context.restoreGState()
        return textColor(over: tone)
    }

    static func summary(_ context: CGContext, in bounds: CGRect, accent: NSColor, style: EdgeEarStyle, dark: Bool)
        -> (title: NSColor, copy: NSColor) {
        let body = bounds.insetBy(dx: 0.5, dy: 0.5)
        let jade = style == .jadePlaque
        let tone = jade ? color(dark ? 0x233530 : 0xE2E8DB) : color(dark ? 0x2B2826 : 0xEFECE4)
        let highlight = jade ? color(dark ? 0x354740 : 0xF5F6ED) : color(dark ? 0x35312E : 0xFCF9F0)
        let outline = CGPath(roundedRect: body, cornerWidth: 10, cornerHeight: 10, transform: nil)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        gradient(context, in: body, colors: [tone, mixed(tone, highlight, 0.48), highlight])
        let haze = CGRect(x: body.width * 0.34, y: -25, width: body.width * 0.84, height: body.height * 0.76)
        if jade {
            washes(context, in: haze, tint: accent, seed: Seed(11985), strength: dark ? 0.11 : 0.14)
        }
        grain(context, in: body, seed: Seed(6490102), fibers: !jade, dark: dark)
        stroke(context, path: outline, color: ivory.withAlphaComponent(dark ? 0.14 : 0.46), width: 1)
        context.restoreGState()
        return dark ? (ivory, color(0xD8CFC2)) : (ink, color(0x504940))
    }

    static func todoBadge(_ progress: TodoProgress, within available: CGRect, ink: NSColor) {
        let text = "\(progress.completed)/\(progress.total)" as NSString
        let finished = progress.completed == progress.total
        let inset: CGFloat = available.height < 12 ? 1 : 5
        var pointSize = available.height - (available.height < 12 ? 2 : 7)
        func attributes() -> [NSAttributedString.Key: Any] {
            [.font: NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: finished ? .semibold : .medium),
             .foregroundColor: ink]
        }
        let naturalWidth = text.size(withAttributes: attributes()).width
        pointSize *= min(1, (available.width - inset * 2) / max(1, naturalWidth))
        let attrs = attributes()
        let textSize = text.size(withAttributes: attrs)
        let badge = CGRect(x: available.midX - textSize.width / 2 - inset, y: available.minY,
                           width: textSize.width + inset * 2, height: available.height)
        let fill = finished ? mixed(ink, color(0x718B62), 0.56) : ink
        fill.withAlphaComponent(finished ? 0.27 : 0.11).setFill()
        let radius = available.height / 2
        NSBezierPath(roundedRect: badge, xRadius: radius, yRadius: radius).fill()
        text.draw(at: CGPoint(x: badge.midX - textSize.width / 2, y: badge.midY - textSize.height / 2),
                  withAttributes: attrs)
    }

    static func serif(_ text: String, size: CGFloat, headline: Bool = false) -> NSFont {
        let han = text.unicodeScalars.contains {
            (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                || (0x20000...0x323AF).contains($0.value)
        }
        if han {
            let traditional = L10n.languageTag == "zh-Hant"
            let weight = headline ? "Bold" : "Regular"
            let root = traditional ? "STSongti-TC" : "STSongti-SC"
            for name in ["\(root)-\(weight)", traditional ? "Songti TC" : "Songti SC", "STSong", "Songti TC"] {
                if let font = NSFont(name: name, size: size) { return font }
            }
        }
        let system = NSFont.systemFont(ofSize: size, weight: headline ? .semibold : .medium)
        return system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
    }

    private static func railShape(in rect: CGRect, style: EdgeEarStyle, seed: Seed, horizontal: Bool = false) -> CGPath {
        if style == .jadePlaque {
            if horizontal { return horizontalJadeShape(in: rect) }
            let radius = min(6, rect.width * 0.4)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let x = rect.maxX
        let bottom = rect.minY
        let top = rect.maxY
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: bottom))
        path.addLine(to: CGPoint(x: max(0, x - 3), y: bottom))
        if style == .ribbonBookmark {
            let depth = min(7.7, rect.width * 0.36)
            let middle = rect.midY
            path.addQuadCurve(to: CGPoint(x: x - 0.8, y: bottom + 5.2),
                              control: CGPoint(x: x + 0.3, y: bottom))
            path.addLine(to: CGPoint(x: x - depth, y: middle - 1.9))
            path.addQuadCurve(to: CGPoint(x: x - depth, y: middle + 1.9),
                              control: CGPoint(x: x - depth - 1.1, y: middle))
            path.addLine(to: CGPoint(x: x - 0.8, y: top - 5.2))
            path.addQuadCurve(to: CGPoint(x: max(0, x - 3), y: top), control: CGPoint(x: x + 0.3, y: top))
        } else {
            let amplitude: CGFloat = style == .tornPaper ? (horizontal ? 3.2 : 2.3) : (horizontal ? 1.35 : 1.05)
            var random = seed
            let segments = max(10, Int(rect.height / (style == .tornPaper ? 2.1 : 2.7)))
            path.addQuadCurve(to: CGPoint(x: x - 1.2, y: bottom + 3),
                              control: CGPoint(x: x - 0.5, y: bottom + 0.7))
            for index in 1..<segments {
                let y = bottom + 3 + (rect.height - 6) * CGFloat(index) / CGFloat(segments)
                let ripple = (index.isMultiple(of: 2) ? 0.34 : 0) + random.next() * amplitude
                path.addLine(to: CGPoint(x: x - ripple, y: y))
            }
            path.addQuadCurve(to: CGPoint(x: max(0, x - 3), y: top), control: CGPoint(x: x - 0.5, y: top - 1))
        }
        path.addLine(to: CGPoint(x: 0, y: top))
        path.closeSubpath()
        return path
    }

    private static func horizontalJadeShape(in rect: CGRect) -> CGPath {
        let inner = min(10, rect.width / 2, rect.height / 2)
        let outer = min(2, rect.width / 2, rect.height / 2)
        let x = rect.maxX
        let bottom = rect.minY
        let top = rect.maxY
        let shape = CGMutablePath()
        shape.move(to: CGPoint(x: outer, y: bottom))
        shape.addLine(to: CGPoint(x: x - inner, y: bottom))
        shape.addQuadCurve(to: CGPoint(x: x, y: bottom + inner), control: CGPoint(x: x, y: bottom))
        shape.addLine(to: CGPoint(x: x, y: top - inner))
        shape.addQuadCurve(to: CGPoint(x: x - inner, y: top), control: CGPoint(x: x, y: top))
        shape.addLine(to: CGPoint(x: outer, y: top))
        shape.addQuadCurve(to: CGPoint(x: 0, y: top - outer), control: CGPoint(x: 0, y: top))
        shape.addLine(to: CGPoint(x: 0, y: bottom + outer))
        shape.addQuadCurve(to: CGPoint(x: outer, y: bottom), control: CGPoint(x: 0, y: bottom))
        shape.closeSubpath()
        return shape
    }

    private static func base(for style: EdgeEarStyle, accent: NSColor, highlighted: Bool) -> NSColor {
        let tone: NSColor
        switch style {
        case .tornPaper: tone = mixed(accent, color(0xDFD5C6), 0.41)
        case .ribbonBookmark: tone = mixed(accent, color(0xC6B8A9), 0.40)
        case .watercolorXuan: tone = canvasBase
        case .jadePlaque: tone = jade(accent)
        }
        return highlighted ? mixed(tone, style == .watercolorXuan ? ivory : accent, 0.14) : tone
    }

    private static func jade(_ accent: NSColor) -> NSColor {
        guard let colorValue = accent.usingColorSpace(.deviceRGB) else { return color(0xC9D6CA) }
        let hue = colorValue.hueComponent
        if colorValue.saturationComponent < 0.15 { return color(0xE7DFCD) }
        switch hue {
        case 0..<0.10, 0.94...1: return color(0xBB7F6B)
        case 0.10..<0.26: return color(0xDDD6B7)
        case 0.26..<0.49: return color(colorValue.brightnessComponent < 0.57 ? 0x46736A : 0xA7BFA2)
        case 0.49..<0.77: return color(0xA8BFBA)
        default: return color(0xC9ACBB)
        }
    }

    private static func fold(_ context: CGContext, in rect: CGRect, tone: NSColor, amount: CGFloat) {
        let curlWidth = min(rect.width * 0.37, 6.25) * amount
        let x = rect.maxX
        let lower = rect.minY
        let upper = rect.maxY
        let curl = CGMutablePath()
        curl.move(to: CGPoint(x: x + 0.5, y: lower))
        curl.addLine(to: CGPoint(x: x + 0.5, y: upper))
        curl.addQuadCurve(to: CGPoint(x: x - curlWidth, y: rect.midY - rect.height * 0.09),
                          control: CGPoint(x: x - curlWidth * 0.45, y: rect.midY + rect.height * 0.31))
        curl.addQuadCurve(to: CGPoint(x: x - curlWidth * 0.12, y: lower),
                          control: CGPoint(x: x - curlWidth * 0.85, y: lower + rect.height * 0.21))
        curl.closeSubpath()
        context.saveGState()
        context.addPath(curl)
        context.clip()
        let band = CGRect(x: x - curlWidth, y: lower, width: curlWidth + 0.5, height: rect.height)
        let shadow = mixed(tone, ink, 0.64).withAlphaComponent(0.55 * amount)
        let back = mixed(tone, ivory, 0.74).withAlphaComponent(0.96 * amount)
        gradient(context, in: band, colors: [shadow.withAlphaComponent(0), shadow, back, ivory.withAlphaComponent(0.72 * amount)],
                 horizontal: true)
        context.restoreGState()
    }

    private static func hoop(_ context: CGContext, center: CGPoint, tone: NSColor) {
        context.setFillColor(mixed(tone, ink, 0.72).cgColor)
        context.fillEllipse(in: CGRect(x: center.x - 1.6, y: center.y - 1.65, width: 3.2, height: 3.3))
        let ring = CGRect(x: center.x - 1.2, y: center.y - 0.25, width: 2.4, height: 4.4)
        context.setStrokeColor(mixed(brass, ivory, 0.45).cgColor)
        context.setLineWidth(0.72)
        context.strokeEllipse(in: ring)
    }

    private static func rivet(_ context: CGContext, center: CGPoint, amount: CGFloat) {
        let dot = CGRect(x: center.x - 1.65, y: center.y - 1.65, width: 3.3, height: 3.3)
        context.setFillColor(ink.withAlphaComponent(0.25 * amount).cgColor)
        context.fillEllipse(in: dot.offsetBy(dx: 0, dy: -0.55))
        context.saveGState()
        context.addEllipse(in: dot)
        context.clip()
        gradient(context, in: dot, colors: [color(0x866736).withAlphaComponent(amount),
                                            brass.withAlphaComponent(amount), color(0xFEEDBD).withAlphaComponent(amount)])
        context.restoreGState()
    }

    private static func grain(_ context: CGContext, in rect: CGRect, seed: Seed, fibers: Bool, dark: Bool) {
        var random = seed
        let count = min(770, max(24, Int(rect.width * rect.height / (fibers ? 19 : 15))))
        let threads = CGMutablePath()
        let specks = CGMutablePath()
        for index in 0..<count {
            let origin = CGPoint(x: rect.minX + random.next() * rect.width, y: rect.minY + random.next() * rect.height)
            let size = 0.22 + random.next() * (fibers ? 1.9 : 0.7)
            if fibers && index.isMultiple(of: 3) {
                let destination = CGPoint(x: origin.x + size, y: origin.y + (random.next() - 0.45) * size)
                threads.move(to: origin)
                threads.addLine(to: destination)
            } else {
                specks.addEllipse(in: CGRect(origin: origin, size: CGSize(width: size * 0.7, height: size * 0.56)))
            }
        }
        context.addPath(specks)
        context.setFillColor((dark ? ivory : ink).withAlphaComponent(dark ? 0.11 : 0.092).cgColor)
        context.fillPath()
        stroke(context, path: threads, color: (dark ? ivory : ink).withAlphaComponent(0.11), width: 0.32)
    }

    private static func weave(_ context: CGContext, in rect: CGRect) {
        let vertical = CGMutablePath()
        let horizontal = CGMutablePath()
        for x in stride(from: rect.minX + 0.6, to: rect.maxX, by: 1.3) {
            vertical.move(to: CGPoint(x: x, y: rect.minY))
            vertical.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        for y in stride(from: rect.minY + 0.35, to: rect.maxY, by: 1.35) {
            horizontal.move(to: CGPoint(x: rect.minX, y: y))
            horizontal.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        stroke(context, path: vertical, color: ink.withAlphaComponent(0.12), width: 0.29)
        stroke(context, path: horizontal, color: ivory.withAlphaComponent(0.30), width: 0.38)
    }

    private static func washes(_ context: CGContext, in rect: CGRect, tint: NSColor, seed: Seed, strength: CGFloat) {
        var random = seed
        let outline = CGMutablePath()
        let count = 16
        var points: [CGPoint] = []
        for index in 0..<count {
            let angle = 2 * CGFloat.pi * CGFloat(index) / CGFloat(count)
            let wobble = 0.62 + random.next() * 0.42
            points.append(CGPoint(x: rect.midX + cos(angle) * rect.width * 0.51 * wobble,
                                  y: rect.midY + sin(angle) * rect.height * 0.52 * wobble))
        }
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        outline.move(to: midpoint(points[count - 1], points[0]))
        for index in points.indices {
            outline.addQuadCurve(to: midpoint(points[index], points[(index + 1) % count]), control: points[index])
        }
        outline.closeSubpath()
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.setFillColor(tint.withAlphaComponent(strength * 0.09).cgColor)
        context.fill(rect)
        mist(context, center: CGPoint(x: rect.midX, y: rect.midY),
             radius: CGSize(width: rect.width * 0.44, height: rect.height * 0.48), tint: tint, strength: strength)
        context.restoreGState()
        let lower = CGPoint(x: rect.midX + rect.width * 0.16, y: rect.midY - rect.height * 0.19)
        mist(context, center: lower, radius: CGSize(width: rect.width * 0.47, height: rect.height * 0.39),
             tint: tint, strength: strength * 0.49)
    }

    private static func stroke(_ context: CGContext, path: CGPath, color: NSColor, width: CGFloat) {
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }

    private static func gradient(_ context: CGContext, in rect: CGRect, colors: [NSColor], horizontal: Bool = false) {
        guard let gradient = makeGradient(colors) else { return }
        let start = CGPoint(x: rect.minX, y: rect.minY)
        let end = horizontal ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.maxY)
        context.drawLinearGradient(gradient, start: start, end: end,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func mist(_ context: CGContext, center: CGPoint, radius: CGSize, tint: NSColor, strength: CGFloat) {
        let colors = [tint.withAlphaComponent(strength), tint.withAlphaComponent(strength * 0.45), tint.withAlphaComponent(0)]
        guard let gradient = makeGradient(colors), radius.width > 0, radius.height > 0 else { return }
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: radius.width, y: radius.height)
        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1,
                                   options: [.drawsBeforeStartLocation])
        context.restoreGState()
    }

    private static func makeGradient(_ colors: [NSColor]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray,
                   locations: nil)
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func mixed(_ first: NSColor, _ second: NSColor, _ fraction: CGFloat) -> NSColor {
        guard let a = first.usingColorSpace(.sRGB), let b = second.usingColorSpace(.sRGB) else { return second }
        return NSColor(srgbRed: a.redComponent * (1 - fraction) + b.redComponent * fraction,
                       green: a.greenComponent * (1 - fraction) + b.greenComponent * fraction,
                       blue: a.blueComponent * (1 - fraction) + b.blueComponent * fraction, alpha: 1)
    }

    private static func textColor(over background: NSColor) -> NSColor {
        func luminance(_ color: NSColor) -> CGFloat {
            guard let rgb = color.usingColorSpace(.sRGB) else { return 1 }
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
        }
        let surface = luminance(background)
        let darkContrast = (surface + 0.05) / (luminance(ink) + 0.05)
        let lightContrast = (luminance(ivory) + 0.05) / (surface + 0.05)
        return darkContrast >= lightContrast ? ink : ivory
    }
}
